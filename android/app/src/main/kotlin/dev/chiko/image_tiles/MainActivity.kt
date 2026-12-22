package dev.chiko.image_tiles

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.pdf.PdfRenderer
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
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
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
    private companion object {
        const val CHOOSE_FOLDER = 4201
    }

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
                    "folderName" -> inBackground(result) { exportFolder()?.let { nameOf(rootOf(it)) } }
                    "chooseFolder" -> chooseFolder(result)
                    "saveExport" -> inBackground(result) { saveExport(call) }
                    "listExports" -> inBackground(result) { listExports() }
                    "readExport" -> inBackground(result) { readExport(Uri.parse(call.argument("id")!!)) }
                    "openFolder" -> openFolder(result)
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

    // Export folder ---------------------------------------------------------

    private var folderAnswer: MethodChannel.Result? = null

    private fun chooseFolder(result: MethodChannel.Result) {
        if (folderAnswer != null) return result.success(null)
        folderAnswer = result
        val access = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(access), CHOOSE_FOLDER)
        } catch (e: ActivityNotFoundException) {
            folderAnswer = null
            result.error("no_picker", "This device has no folder picker. Use Share instead.", null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != CHOOSE_FOLDER) {
            @Suppress("DEPRECATION")
            return super.onActivityResult(requestCode, resultCode, data)
        }
        val answer = folderAnswer ?: return
        folderAnswer = null
        val tree = data?.data
        if (resultCode != Activity.RESULT_OK || tree == null) return answer.success(null)
        inBackground(answer) {
            contentResolver.takePersistableUriPermission(
                tree, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
            settings.edit().putString("folder", tree.toString()).apply()
            nameOf(rootOf(tree))
        }
    }

    private val settings get() = getSharedPreferences("exports", MODE_PRIVATE)

    /** The chosen folder, or null if there is none or access was taken away. */
    private fun exportFolder(): Uri? {
        val tree = Uri.parse(settings.getString("folder", null) ?: return null)
        val allowed = contentResolver.persistedUriPermissions.any { it.uri == tree && it.isWritePermission }
        return if (allowed && runCatching { nameOf(rootOf(tree)) }.isSuccess) tree else null
    }

    private fun rootOf(tree: Uri): Uri =
        DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))

    private fun nameOf(document: Uri): String =
        contentResolver.query(document, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: throw IOException("The folder is gone")

    private class Child(val uri: Uri, val name: String, val type: String, val modified: Long)

    private fun childrenOf(tree: Uri, folder: Uri): List<Child> {
        val columns = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE, Document.COLUMN_LAST_MODIFIED,
        )
        val list = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getDocumentId(folder))
        return contentResolver.query(list, columns, null, null, null)?.use {
            buildList {
                while (it.moveToNext()) {
                    val uri = DocumentsContract.buildDocumentUriUsingTree(tree, it.getString(0))
                    add(Child(uri, it.getString(1) ?: "", it.getString(2) ?: "", it.getLong(3)))
                }
            }
        } ?: emptyList()
    }

    private fun saveExport(call: MethodCall): String {
        val tree = exportFolder() ?: throw IOException("Choose the export folder again")
        val root = rootOf(tree)
        val wanted = call.argument<String>("folder")!!
        val taken = childrenOf(tree, root).map { it.name.lowercase() }.toSet()
        var name = wanted
        var n = 2
        while (name.lowercase() in taken) name = "$wanted (${n++})"
        val folder = DocumentsContract.createDocument(contentResolver, root, Document.MIME_TYPE_DIR, name)
            ?: throw IOException("No folder made")
        for (item in call.argument<List<Map<String, String>>>("files")!!) {
            val file = DocumentsContract.createDocument(
                contentResolver, folder, item.getValue("type"), item.getValue("name"),
            ) ?: throw IOException("No file made")
            val output = contentResolver.openOutputStream(file) ?: throw IOException("No access")
            output.use { to -> File(item.getValue("path")).inputStream().use { it.copyTo(to) } }
        }
        return nameOf(folder)
    }

    private fun listExports(): List<Map<String, Any>> {
        val tree = exportFolder() ?: return emptyList()
        return childrenOf(tree, rootOf(tree)).filter { it.type == Document.MIME_TYPE_DIR }.flatMap { folder ->
            childrenOf(tree, folder.uri).filter { it.type == "application/pdf" || it.type == "image/png" }.map {
                mapOf(
                    "folder" to folder.name, "file" to it.name,
                    "id" to it.uri.toString(), "saved" to it.modified,
                )
            }
        }
    }

    private fun readExport(uri: Uri): String {
        val copy = File(cacheDir, UUID.randomUUID().toString())
        val input = contentResolver.openInputStream(uri) ?: throw IOException("No data")
        input.use { from -> copy.outputStream().use { from.copyTo(it) } }
        return copy.path
    }

    private fun openFolder(result: MethodChannel.Result) {
        val tree = exportFolder() ?: return result.error("no_folder", "Choose an export folder first.", null)
        val view = Intent(Intent.ACTION_VIEW)
            .setDataAndType(rootOf(tree), Document.MIME_TYPE_DIR)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        try {
            startActivity(view)
            result.success(null)
        } catch (e: Exception) {
            result.error("no_files_app", "No file manager on this device can open the folder.", null)
        }
    }

    private fun inBackground(result: MethodChannel.Result, work: () -> Any?) {
        thread {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                runOnUiThread {
                    result.error("folder_failed", "The export folder could not be used. Choose it again in the options next to Export.", null)
                }
            }
        }
    }

    private fun print(call: MethodCall, result: MethodChannel.Result) {
        val name = call.argument<String>("name")!!
        val file = File(call.argument<String>("path")!!)
        try {
            var pages: Int
            var size: PrintAttributes.MediaSize
            PdfRenderer(ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)).use { pdf ->
                pages = pdf.pageCount
                size = pdf.openPage(0).use { mediaSize(it.width, it.height) }
            }
            val adapter = PdfAdapter(file, name, pages)
            val attributes = PrintAttributes.Builder()
                .setMediaSize(size)
                .setMinMargins(PrintAttributes.Margins.NO_MARGINS)
                .build()
            (getSystemService(PRINT_SERVICE) as PrintManager).print(name, adapter, attributes)
            result.success(null)
        } catch (e: Exception) {
            result.error("print_failed", "Printing is not available on this device. Use Share instead.", null)
        }
    }

    private fun mediaSize(widthPt: Int, heightPt: Int): PrintAttributes.MediaSize {
        fun mils(pt: Int) = (pt / 72.0 * 1000).roundToInt()
        val w = mils(widthPt)
        val h = mils(heightPt)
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
