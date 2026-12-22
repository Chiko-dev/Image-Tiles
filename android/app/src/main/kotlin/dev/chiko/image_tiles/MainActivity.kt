package dev.chiko.image_tiles

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.UUID
import kotlin.concurrent.thread
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null

    /** An image another app shared with us that Dart has not collected yet. */
    private var openedImage: Uri? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // After a restart the old intent is still attached; do not open it twice.
        if (savedInstanceState == null) receive(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receive(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "image_tiles/native").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeOpenedImage" -> takeOpenedImage(result)
                    "print" -> print(call, result)
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun receive(intent: Intent?) {
        val uri = when (intent?.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND ->
                if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
            else -> null
        }
        // Only content the sender explicitly shared, never a raw file path.
        if (uri?.scheme != "content") return
        openedImage = uri
        channel?.invokeMethod("imageOpened", null)
    }

    /** Copies the original bytes, because access to a shared image is temporary. */
    private fun takeOpenedImage(result: MethodChannel.Result) {
        val uri = openedImage ?: return result.success(null)
        openedImage = null
        thread {
            val copy = File(filesDir, "art/${UUID.randomUUID()}")
            try {
                copy.parentFile?.mkdirs()
                val input = contentResolver.openInputStream(uri) ?: throw IOException("No data")
                input.use { from -> copy.outputStream().use { from.copyTo(it) } }
                runOnUiThread { result.success(copy.path) }
            } catch (e: Exception) {
                copy.delete()
                runOnUiThread { result.error("open_failed", "The shared image could not be read.", null) }
            }
        }
    }

    private fun print(call: MethodCall, result: MethodChannel.Result) {
        val name = call.argument<String>("name")!!
        val pageW = call.argument<Double>("pageWmm")!!
        val pageH = call.argument<Double>("pageHmm")!!
        val adapter = PdfAdapter(File(call.argument<String>("path")!!), name, call.argument<Int>("pages")!!)
        val attributes = PrintAttributes.Builder()
            .setMediaSize(mediaSize(pageW, pageH))
            .setMinMargins(PrintAttributes.Margins.NO_MARGINS)
            .build()
        try {
            (getSystemService(PRINT_SERVICE) as PrintManager).print(name, adapter, attributes)
            result.success(null)
        } catch (e: Exception) {
            result.error("print_failed", "Printing is not available on this device. Use Share instead.", null)
        }
    }

    private fun mediaSize(widthMm: Double, heightMm: Double): PrintAttributes.MediaSize {
        fun mils(mm: Double) = (mm / 25.4 * 1000).roundToInt()
        val w = mils(widthMm)
        val h = mils(heightMm)
        val known = listOf(
            PrintAttributes.MediaSize.ISO_A0, PrintAttributes.MediaSize.ISO_A1,
            PrintAttributes.MediaSize.ISO_A2, PrintAttributes.MediaSize.ISO_A3,
            PrintAttributes.MediaSize.ISO_A4, PrintAttributes.MediaSize.ISO_A5,
            PrintAttributes.MediaSize.ISO_A6, PrintAttributes.MediaSize.ISO_B4,
            PrintAttributes.MediaSize.ISO_B5, PrintAttributes.MediaSize.NA_LETTER,
            PrintAttributes.MediaSize.NA_LEGAL, PrintAttributes.MediaSize.NA_TABLOID,
        ).firstOrNull {
            kotlin.math.abs(it.widthMils - minOf(w, h)) < 40 && kotlin.math.abs(it.heightMils - maxOf(w, h)) < 40
        }
        val size = known ?: PrintAttributes.MediaSize("custom", "Custom", minOf(w, h), maxOf(w, h))
        return if (w > h) size.asLandscape() else size.asPortrait()
    }
}

/** Hands the finished PDF to the print system unchanged. */
private class PdfAdapter(
    private val file: File,
    private val name: String,
    private val pages: Int,
) : PrintDocumentAdapter() {
    override fun onLayout(
        old: PrintAttributes?, new: PrintAttributes?, cancel: CancellationSignal,
        callback: LayoutResultCallback, extras: Bundle?,
    ) {
        if (cancel.isCanceled) return callback.onLayoutCancelled()
        val info = PrintDocumentInfo.Builder(name)
            .setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT)
            .setPageCount(pages)
            .build()
        callback.onLayoutFinished(info, false)
    }

    override fun onWrite(
        ranges: Array<out PageRange>, target: ParcelFileDescriptor,
        cancel: CancellationSignal, callback: WriteResultCallback,
    ) {
        thread {
            try {
                file.inputStream().use { from -> FileOutputStream(target.fileDescriptor).use { from.copyTo(it) } }
                callback.onWriteFinished(arrayOf(PageRange.ALL_PAGES))
            } catch (e: IOException) {
                if (cancel.isCanceled) callback.onWriteCancelled() else callback.onWriteFailed(null)
            }
        }
    }
}
