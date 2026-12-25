package org.oxide.browser

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.graphics.Path
import android.graphics.RectF
import android.graphics.pdf.LoadParams
import android.graphics.pdf.component.HighlightAnnotation
import android.graphics.pdf.component.PdfPagePathObject
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import androidx.annotation.RequiresApi
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

/**
 * Inline PDF viewer (no new dependencies): renders pages with Android's
 * built-in [PdfRenderer] and hands JPEG bytes to Dart over the platform
 * channel (`pdfOpen` / `pdfRenderPage` / `pdfClose` in MainActivity).
 *
 * One document is open at a time. [open] closes any previous document and
 * returns a token; renders and closes carrying a stale token are refused,
 * so a viewer screen that was replaced cannot render from (or close) the
 * document a newer screen opened. PdfRenderer is not thread-safe, so every
 * operation is serialised on [lock]; callers run these on a worker thread.
 *
 * Limits: password-protected PDFs cannot be opened (PdfRenderer has no
 * password API) and report `password`; files over [MAX_FILE_BYTES] report
 * `too_large` instead of risking an out-of-memory kill while rendering.
 */
object PdfViewerBridge {

    private const val MAX_FILE_BYTES = 200L * 1024 * 1024
    private const val MIN_RENDER_WIDTH = 256
    private const val MAX_RENDER_WIDTH = 2048
    /** A rendered page is capped at ~8 megapixels (ARGB_8888 = 32 MB worst case). */
    private const val MAX_RENDER_PIXELS = 8_000_000L
    /** Page sizes are sent for at most this many leading pages (opening
     * every page of a huge document just to measure it would stall open). */
    private const val MAX_SIZES_PAGES = 200
    private const val MAX_SIZES_MS = 500L

    private val lock = Any()
    private var nextToken = 1L
    private var token = 0L
    private var renderer: PdfRenderer? = null
    private var descriptor: ParcelFileDescriptor? = null
    private var tempCopy: File? = null

    /**
     * Opens [uriOrPath] (a `content://` or `file://` URI, or a plain file
     * path). Returns `{ok, token, pageCount, sizes}` where sizes is a list
     * of `[widthPt, heightPt]` per page (capped at the first
     * [MAX_SIZES_PAGES] pages of very long documents),
     * or `{ok:false, reason}` with reason one of `not_found`, `permission`,
     * `password`, `too_large`, `invalid`.
     */
    fun open(context: Context, uriOrPath: String, password: String? = null): Map<String, Any?> = synchronized(lock) {
        closeLocked()
        val fd = try {
            openDescriptor(context, uriOrPath)
        } catch (e: SecurityException) {
            return mapOf("ok" to false, "reason" to "permission")
        } catch (e: FileNotFoundException) {
            return mapOf("ok" to false, "reason" to "not_found")
        } catch (e: Exception) {
            return mapOf("ok" to false, "reason" to "invalid")
        }
        if (fd == null) return mapOf("ok" to false, "reason" to "not_found")
        val size = runCatching { fd.statSize }.getOrDefault(-1L)
        if (size > MAX_FILE_BYTES) {
            runCatching { fd.close() }
            return mapOf("ok" to false, "reason" to "too_large")
        }
        // Unknown size: copy through a capped temp file first, so the
        // size cap cannot be skipped by a provider that reports no size.
        var effectiveFd = fd
        if (size < 0L) {
            val copy = try {
                val tmp = File.createTempFile("oxide-pdf-", ".pdf", context.cacheDir)
                var total = 0L
                ParcelFileDescriptor.AutoCloseInputStream(fd).use { input ->
                    tmp.outputStream().use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            total += n
                            if (total > MAX_FILE_BYTES) throw IOException("too_large")
                            out.write(buf, 0, n)
                        }
                    }
                }
                tmp
            } catch (e: IOException) {
                return mapOf(
                    "ok" to false,
                    "reason" to if (e.message == "too_large") "too_large" else "invalid",
                )
            } catch (e: Exception) {
                return mapOf("ok" to false, "reason" to "invalid")
            }
            tempCopy = copy
            effectiveFd = try {
                ParcelFileDescriptor.open(copy, ParcelFileDescriptor.MODE_READ_ONLY)
            } catch (e: Exception) {
                closeLocked()
                return mapOf("ok" to false, "reason" to "invalid")
            }
        }
        val opened = try {
            if (Build.VERSION.SDK_INT >= 35) {
                PdfApi35.openWithPassword(effectiveFd, password)
            } else {
                PdfRenderer(effectiveFd)
            }
        } catch (e: SecurityException) {
            // PdfRenderer throws SecurityException("password required") for
            // encrypted documents; there is no API to supply a password.
            runCatching { effectiveFd.close() }; tempCopy?.delete(); tempCopy = null
            return mapOf(
                "ok" to false,
                "reason" to if (e.message?.contains("password", true) == true) "password" else "permission",
                "canPassword" to (Build.VERSION.SDK_INT >= 35),
            )
        } catch (e: IOException) {
            runCatching { effectiveFd.close() }; tempCopy?.delete(); tempCopy = null
            return mapOf(
                "ok" to false,
                "reason" to if (e.message?.contains("password", true) == true) "password" else "invalid",
                "canPassword" to (Build.VERSION.SDK_INT >= 35),
            )
        } catch (e: Exception) {
            runCatching { effectiveFd.close() }; tempCopy?.delete(); tempCopy = null
            return mapOf("ok" to false, "reason" to "invalid")
        }
        descriptor = effectiveFd
        renderer = opened
        token = nextToken++
        val pageCount = opened.pageCount
        val sizes: List<List<Int>> = if (pageCount >= 1) {
            // Bounded page-size scan: at most MAX_SIZES_PAGES pages and
            // MAX_SIZES_MS total, under the lock. Dart uses defaults for
            // pages past the returned list (as it already did past the cap).
            val deadline = System.currentTimeMillis() + MAX_SIZES_MS
            val out = ArrayList<List<Int>>()
            for (i in 0 until minOf(pageCount, MAX_SIZES_PAGES)) {
                if (i > 0 && System.currentTimeMillis() > deadline) break
                out.add(
                    runCatching {
                        opened.openPage(i).use { page -> listOf(page.width, page.height) }
                    }.getOrDefault(listOf(612, 792))
                )
            }
            out
        } else {
            emptyList()
        }
        mapOf(
            "ok" to true,
            "token" to token,
            "pageCount" to pageCount,
            "sizes" to sizes,
            // Android 15+ depth features (search/text/links/annotate).
            "features" to (Build.VERSION.SDK_INT >= 35),
        )
    }

    /**
     * Renders [page] (0-based) at [widthPx] wide (clamped) as JPEG bytes.
     * Returns `{ok, bytes, width, height, page}` or `{ok:false, reason}`
     * with reason `stale` (a newer document replaced this one), `bad_page`,
     * or `render_failed`.
     */
    fun renderPage(callToken: Long, page: Int, widthPx: Int): Map<String, Any?> = synchronized(lock) {
        val current = renderer
        if (current == null || callToken != token) {
            return mapOf("ok" to false, "reason" to "stale")
        }
        if (page < 0 || page >= current.pageCount) {
            return mapOf("ok" to false, "reason" to "bad_page")
        }
        try {
            current.openPage(page).use { pdfPage ->
                var width = widthPx.coerceIn(MIN_RENDER_WIDTH, MAX_RENDER_WIDTH)
                var height = (width.toLong() * pdfPage.height / pdfPage.width.coerceAtLeast(1))
                    .coerceAtLeast(1)
                if (width.toLong() * height > MAX_RENDER_PIXELS) {
                    val scale = kotlin.math.sqrt(
                        MAX_RENDER_PIXELS.toDouble() / (width.toDouble() * height.toDouble())
                    )
                    width = (width * scale).toInt().coerceAtLeast(1)
                    height = (height * scale).toLong().coerceAtLeast(1)
                }
                val bitmap = Bitmap.createBitmap(width, height.toInt(), Bitmap.Config.ARGB_8888)
                try {
                    bitmap.eraseColor(Color.WHITE)
                    pdfPage.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    val out = ByteArrayOutputStream()
                    bitmap.compress(Bitmap.CompressFormat.JPEG, 90, out)
                    mapOf(
                        "ok" to true,
                        "bytes" to out.toByteArray(),
                        "width" to width,
                        "height" to height.toInt(),
                        "page" to page,
                    )
                } finally {
                    bitmap.recycle()
                }
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "reason" to "render_failed")
        }
    }

    private fun currentRenderer(callToken: Long): PdfRenderer? {
        val current = renderer
        return if (current == null || callToken != token) null else current
    }

    /**
     * Searches every page for [query] (API 35+). Returns
     * `{ok, matches: [{page, bounds: [[l,t,r,b], ...]}], truncated}`
     * with bounds in page points, or `{ok:false, reason}` with reason
     * `stale` / `unsupported` (older Android) / `search_failed`.
     */
    fun search(callToken: Long, query: String): Map<String, Any?> = synchronized(lock) {
        val current = currentRenderer(callToken)
            ?: return mapOf("ok" to false, "reason" to "stale")
        if (Build.VERSION.SDK_INT < 35) {
            return mapOf("ok" to false, "reason" to "unsupported")
        }
        if (query.isBlank()) return mapOf("ok" to true, "matches" to emptyList<Any>(), "truncated" to false)
        try {
            PdfApi35.search(current, query)
        } catch (e: Exception) {
            mapOf("ok" to false, "reason" to "search_failed")
        }
    }

    /** Plain text of one page for selection/copy (API 35+). */
    fun pageText(callToken: Long, page: Int): Map<String, Any?> = synchronized(lock) {
        val current = currentRenderer(callToken)
            ?: return mapOf("ok" to false, "reason" to "stale")
        if (Build.VERSION.SDK_INT < 35) {
            return mapOf("ok" to false, "reason" to "unsupported")
        }
        if (page < 0 || page >= current.pageCount) {
            return mapOf("ok" to false, "reason" to "bad_page")
        }
        try {
            PdfApi35.pageText(current, page)
        } catch (e: Exception) {
            mapOf("ok" to false, "reason" to "text_failed")
        }
    }

    /** Web links and internal goto links of one page (API 35+). */
    fun pageLinks(callToken: Long, page: Int): Map<String, Any?> = synchronized(lock) {
        val current = currentRenderer(callToken)
            ?: return mapOf("ok" to false, "reason" to "stale")
        if (Build.VERSION.SDK_INT < 35) {
            return mapOf("ok" to false, "reason" to "unsupported")
        }
        if (page < 0 || page >= current.pageCount) {
            return mapOf("ok" to false, "reason" to "bad_page")
        }
        try {
            PdfApi35.pageLinks(current, page)
        } catch (e: Exception) {
            mapOf("ok" to false, "reason" to "links_failed")
        }
    }

    /**
     * Applies highlight/draw annotations (normalised 0..1 coordinates
     * from Dart) and writes the whole document to [destUri] as a copy.
     * The original file is never touched. A password-protected
     * document keeps its password on the copy.
     */
    fun saveAnnotated(
        context: Context,
        callToken: Long,
        destUri: String,
        strokes: List<Map<String, Any?>>,
        highlights: List<Map<String, Any?>>,
    ): Map<String, Any?> = synchronized(lock) {
        val current = currentRenderer(callToken)
            ?: return mapOf("ok" to false, "reason" to "stale")
        if (Build.VERSION.SDK_INT < 35) {
            return mapOf("ok" to false, "reason" to "unsupported")
        }
        try {
            PdfApi35.saveAnnotated(context, current, destUri, strokes, highlights)
        } catch (e: SecurityException) {
            mapOf("ok" to false, "reason" to "permission")
        } catch (e: Exception) {
            mapOf("ok" to false, "reason" to "save_failed")
        }
    }

    /** Closes the open document, but only when [callToken] is still current. */
    fun close(callToken: Long): Map<String, Any?> = synchronized(lock) {
        if (callToken == token) closeLocked()
        mapOf("ok" to true)
    }

    private fun closeLocked() {
        runCatching { renderer?.close() }
        runCatching { descriptor?.close() }
        tempCopy?.delete()
        tempCopy = null
        renderer = null
        descriptor = null
        token = 0L
    }

    private fun openDescriptor(context: Context, uriOrPath: String): ParcelFileDescriptor? {
        val uri = Uri.parse(uriOrPath)
        return when (uri.scheme?.lowercase()) {
            "content", "file", "android.resource" ->
                context.contentResolver.openFileDescriptor(uri, "r")
            // No scheme: a plain filesystem path.
            null, "" -> ParcelFileDescriptor.open(
                File(uriOrPath),
                ParcelFileDescriptor.MODE_READ_ONLY,
            )
            else -> null
        }
    }
}

/**
 * Android 15 (API 35) PdfRenderer depth APIs, isolated so older
 * Android never has to resolve these classes. Only called behind a
 * `SDK_INT >= 35` check in [PdfViewerBridge].
 */
@RequiresApi(35)
private object PdfApi35 {

    private const val MAX_MATCHES = 200
    private const val MAX_SEARCH_PAGES = 1000
    private const val MAX_TEXT_CHARS = 200_000

    fun openWithPassword(fd: ParcelFileDescriptor, password: String?): PdfRenderer {
        val params = LoadParams.Builder().setPassword(password).build()
        return PdfRenderer(fd, params)
    }

    private fun bounds(rects: List<RectF>): List<List<Double>> =
        rects.map { listOf(it.left.toDouble(), it.top.toDouble(), it.right.toDouble(), it.bottom.toDouble()) }

    fun search(renderer: PdfRenderer, query: String): Map<String, Any?> {
        val matches = ArrayList<Map<String, Any?>>()
        var truncated = false
        val pages = minOf(renderer.pageCount, MAX_SEARCH_PAGES)
        if (renderer.pageCount > MAX_SEARCH_PAGES) truncated = true
        for (page in 0 until pages) {
            if (matches.size >= MAX_MATCHES) {
                truncated = true
                break
            }
            renderer.openPage(page).use { pdfPage ->
                for (match in pdfPage.searchText(query)) {
                    if (matches.size >= MAX_MATCHES) {
                        truncated = true
                        break
                    }
                    matches.add(mapOf("page" to page, "bounds" to bounds(match.bounds)))
                }
            }
        }
        return mapOf("ok" to true, "matches" to matches, "truncated" to truncated)
    }

    fun pageText(renderer: PdfRenderer, page: Int): Map<String, Any?> {
        val text = renderer.openPage(page).use { pdfPage ->
            pdfPage.textContents.joinToString("\n") { it.text }
        }
        val clipped = text.length > MAX_TEXT_CHARS
        return mapOf(
            "ok" to true,
            "text" to if (clipped) text.substring(0, MAX_TEXT_CHARS) else text,
            "truncated" to clipped,
        )
    }

    fun pageLinks(renderer: PdfRenderer, page: Int): Map<String, Any?> {
        return renderer.openPage(page).use { pdfPage ->
            val links = pdfPage.linkContents.map {
                mapOf("uri" to it.uri.toString(), "bounds" to bounds(it.bounds))
            }
            val gotos = pdfPage.gotoLinks.map {
                mapOf("page" to it.destination.pageNumber, "bounds" to bounds(it.bounds))
            }
            mapOf("ok" to true, "links" to links, "gotos" to gotos)
        }
    }

    fun saveAnnotated(
        context: Context,
        renderer: PdfRenderer,
        destUri: String,
        strokes: List<Map<String, Any?>>,
        highlights: List<Map<String, Any?>>,
    ): Map<String, Any?> {
        var applied = 0
        val byPage = sortedSetOf<Int>()
        for (s in strokes) (s["page"] as? Number)?.toInt()?.let { byPage.add(it) }
        for (h in highlights) (h["page"] as? Number)?.toInt()?.let { byPage.add(it) }
        for (page in byPage) {
            if (page < 0 || page >= renderer.pageCount) continue
            renderer.openPage(page).use { pdfPage ->
                val w = pdfPage.width.toFloat()
                val h = pdfPage.height.toFloat()
                for (hl in highlights) {
                    if ((hl["page"] as? Number)?.toInt() != page) continue
                    val rect = (hl["rect"] as? List<*>) ?: continue
                    if (rect.size < 4) continue
                    val v = rect.take(4).map { (it as? Number)?.toFloat() ?: 0f }
                    val annotation = HighlightAnnotation(
                        listOf(RectF(v[0] * w, v[1] * h, v[2] * w, v[3] * h))
                    )
                    // Translucent amber, matching the app accent family.
                    annotation.color = Color.argb(90, 245, 165, 36)
                    runCatching { pdfPage.addPageAnnotation(annotation) }
                        .onSuccess { applied++ }
                }
                for (stroke in strokes) {
                    if ((stroke["page"] as? Number)?.toInt() != page) continue
                    val points = (stroke["points"] as? List<*>) ?: continue
                    val path = Path()
                    var started = false
                    for (point in points) {
                        val pair = point as? List<*> ?: continue
                        if (pair.size < 2) continue
                        val x = ((pair[0] as? Number)?.toFloat() ?: continue) * w
                        val y = ((pair[1] as? Number)?.toFloat() ?: continue) * h
                        if (!started) {
                            path.moveTo(x, y)
                            started = true
                        } else {
                            path.lineTo(x, y)
                        }
                    }
                    if (!started) continue
                    val obj = PdfPagePathObject(path)
                    obj.strokeColor = Color.rgb(217, 119, 6)
                    obj.strokeWidth = 2f
                    obj.renderMode = PdfPagePathObject.RENDER_MODE_STROKE
                    runCatching { pdfPage.addPageObject(obj) }
                        .onSuccess { applied++ }
                }
            }
        }
        val fd = context.contentResolver.openFileDescriptor(Uri.parse(destUri), "w")
            ?: return mapOf("ok" to false, "reason" to "save_failed")
        fd.use { renderer.write(it, false) }
        return mapOf("ok" to true, "applied" to applied)
    }
}
