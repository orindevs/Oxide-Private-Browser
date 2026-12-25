package org.oxide.browser

import android.content.Context
import android.os.Bundle
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintManager
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.util.UUID

/**
 * Printing for a GeckoView page. The page is first saved to a PDF, then the print service copies that file.
 *
 * Each job writes its own file under cacheDir/print. The file is deleted when the print adapter
 * finishes (or fails), and any left-over files are removed at startup.
 */
object GeckoPrint {
    private const val MAX_PDF_BYTES = 100L * 1024 * 1024
    private const val DIR = "print"
    private const val LEGACY_NAME = "oxide_print.pdf"

    private fun printDir(context: Context): File = File(context.cacheDir, DIR)

    /** Writes the PDF stream to a new, unique file in the cache. Call on a background thread. Returns the file. */
    fun saveToCache(context: Context, pdf: InputStream): File {
        val dir = printDir(context).apply { mkdirs() }
        val file = File(dir, "oxide_print_${UUID.randomUUID()}.pdf")
        try {
            pdf.use { input ->
                FileOutputStream(file).use { out ->
                    val buf = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        total += n
                        if (total > MAX_PDF_BYTES) throw java.io.IOException("pdf_too_large")
                        out.write(buf, 0, n)
                    }
                }
            }
        } catch (t: Throwable) {
            file.delete()
            throw t
        }
        return file
    }

    /** Removes every print file left from an earlier run (called at startup). Safe to call any time. */
    fun cleanStale(context: Context) {
        runCatching { printDir(context).deleteRecursively() }
        runCatching { File(context.cacheDir, LEGACY_NAME).delete() }
    }

    /**
     * Hands a saved PDF to the print service. Call on the main thread. [context] must be an Activity: PrintManager
     * needs one to show its dialog. The file is deleted when the job ends, and at once when the job cannot start.
     * Returns null when the print dialog was shown, else a short failure reason:
     * "pdf_empty", "no_print_service" or "print_failed".
     */
    fun printFile(context: Context, file: File, jobName: String): String? {
        if (!file.exists() || file.length() == 0L) {
            file.delete()
            return "pdf_empty"
        }
        val manager = context.getSystemService(Context.PRINT_SERVICE) as? PrintManager
        if (manager == null) {
            file.delete()
            return "no_print_service"
        }
        // The print UI is a separate screen. ExternalLaunch keeps burn-on-exit from wiping while it is open.
        ExternalLaunch.begin()
        try {
            manager.print(jobName, object : PrintDocumentAdapter() {
                override fun onLayout(
                    oldAttributes: PrintAttributes?,
                    newAttributes: PrintAttributes?,
                    cancellationSignal: CancellationSignal?,
                    callback: LayoutResultCallback,
                    extras: Bundle?,
                ) {
                    if (cancellationSignal?.isCanceled == true) {
                        callback.onLayoutCancelled()
                        return
                    }
                    val info = PrintDocumentInfo.Builder(jobName)
                        .setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT)
                        .build()
                    callback.onLayoutFinished(info, true)
                }

                override fun onWrite(
                    pages: Array<out PageRange>?,
                    destination: ParcelFileDescriptor,
                    cancellationSignal: CancellationSignal?,
                    callback: WriteResultCallback,
                ) {
                    // The copy runs on a worker thread: onWrite is called on the main thread and the
                    // PDF can be large. Cancellation is checked between chunks. The whole document is
                    // written (there is no PDF page extractor in the app), and the written range is
                    // reported as ALL_PAGES so the print service is told the truth about the output.
                    Thread {
                        try {
                            file.inputStream().use { input ->
                                FileOutputStream(destination.fileDescriptor).use { out ->
                                    val buffer = ByteArray(64 * 1024)
                                    while (true) {
                                        if (cancellationSignal?.isCanceled == true) {
                                            callback.onWriteCancelled()
                                            return@Thread
                                        }
                                        val read = input.read(buffer)
                                        if (read < 0) break
                                        out.write(buffer, 0, read)
                                    }
                                }
                            }
                            if (cancellationSignal?.isCanceled == true) callback.onWriteCancelled()
                            else callback.onWriteFinished(arrayOf(PageRange.ALL_PAGES))
                        } catch (e: Exception) {
                            callback.onWriteFailed(e.message)
                        }
                    }.start()
                }

                override fun onFinish() {
                    file.delete()
                    ExternalLaunch.cancelOne()
                }
            }, null)
            return null
        } catch (t: Throwable) {
            file.delete()
            ExternalLaunch.cancelOne()
            DebugLog.add("print", "print start failed ${t.javaClass.simpleName}", persist = false)
            return "print_failed"
        }
    }
}
