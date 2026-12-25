package org.oxide.browser

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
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
    fun open(context: Context, uriOrPath: String): Map<String, Any?> = synchronized(lock) {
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
            PdfRenderer(effectiveFd)
        } catch (e: SecurityException) {
            // PdfRenderer throws SecurityException("password required") for
            // encrypted documents; there is no API to supply a password.
            runCatching { effectiveFd.close() }; tempCopy?.delete(); tempCopy = null
            return mapOf(
                "ok" to false,
                "reason" to if (e.message?.contains("password", true) == true) "password" else "permission",
            )
        } catch (e: IOException) {
            runCatching { effectiveFd.close() }; tempCopy?.delete(); tempCopy = null
            return mapOf(
                "ok" to false,
                "reason" to if (e.message?.contains("password", true) == true) "password" else "invalid",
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
