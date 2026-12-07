package dev.local.pdf_reader

import android.content.ContentUris
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

/**
 * Receives PDFs opened from other apps ("Open with"). Android usually hands
 * over a content:// URI; we try hard to find the real file path so the
 * library can link to the original instead of storing a copy.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pending: Map<String, Any?>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        if (savedInstanceState == null) pending = describe(intent)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pdf_reader/open").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitial" -> {
                        result.success(pending)
                        pending = null
                    }
                    "resolve" -> {
                        val uri = Uri.parse(call.arguments as String)
                        result.success(resolvePath(uri))
                    }
                    "copyTo" -> {
                        val uri = Uri.parse(call.argument<String>("uri"))
                        val dest = call.argument<String>("dest")!!
                        try {
                            File(dest).parentFile?.mkdirs()
                            contentResolver.openInputStream(uri)!!.use { input ->
                                FileOutputStream(dest).use { input.copyTo(it) }
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val d = describe(intent) ?: return
        channel?.invokeMethod("open", d)
    }

    private fun describe(intent: Intent?): Map<String, Any?>? {
        if (intent == null || intent.action != Intent.ACTION_VIEW) return null
        val uri = intent.data ?: return null
        var name: String? = null
        var size: Long? = null
        try {
            contentResolver.query(uri, null, null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val si = c.getColumnIndex(OpenableColumns.SIZE)
                    if (ni >= 0) name = c.getString(ni)
                    if (si >= 0 && !c.isNull(si)) size = c.getLong(si)
                }
            }
        } catch (_: Exception) {
        }
        val path = resolvePath(uri)
        if (name == null) name = path?.let { File(it).name } ?: uri.lastPathSegment
        if (size == null && path != null) size = File(path).length()
        return mapOf("uri" to uri.toString(), "path" to path, "name" to name, "size" to size)
    }

    private fun resolvePath(uri: Uri): String? {
        try {
            if (uri.scheme == "file") return uri.path?.let { existing(it) }
            if (uri.scheme != "content") return null
            val ext = Environment.getExternalStorageDirectory().path

            if (DocumentsContract.isDocumentUri(this, uri)) {
                val id = DocumentsContract.getDocumentId(uri)
                when (uri.authority) {
                    "com.android.externalstorage.documents" -> {
                        val parts = id.split(":", limit = 2)
                        val root = if (parts[0].equals("primary", true)) ext else "/storage/${parts[0]}"
                        existing("$root/${parts.getOrElse(1) { "" }}")?.let { return it }
                    }
                    "com.android.providers.downloads.documents" -> {
                        if (id.startsWith("raw:")) existing(id.removePrefix("raw:"))?.let { return it }
                        id.substringAfter(":").toLongOrNull()?.let { n ->
                            queryData(ContentUris.withAppendedId(MediaStore.Files.getContentUri("external"), n))
                                ?.let { return it }
                            queryData(ContentUris.withAppendedId(Uri.parse("content://downloads/public_downloads"), n))
                                ?.let { return it }
                        }
                    }
                    "com.android.providers.media.documents" -> {
                        id.substringAfter(":").toLongOrNull()?.let { n ->
                            queryData(ContentUris.withAppendedId(MediaStore.Files.getContentUri("external"), n))
                                ?.let { return it }
                        }
                    }
                }
            }
            queryData(uri)?.let { return it }

            // Many file managers use FileProvider URIs that embed the real path.
            val p = Uri.decode(uri.path ?: "")
            p.indexOf("/storage/").takeIf { it >= 0 }?.let { existing(p.substring(it))?.let { r -> return r } }
            p.indexOf("/sdcard/").takeIf { it >= 0 }?.let { existing(ext + p.substring(it + 7))?.let { r -> return r } }
            for (prefix in listOf("/external_files/", "/external/", "/root/", "/primary/")) {
                val k = p.indexOf(prefix)
                if (k >= 0) {
                    val rest = p.substring(k + prefix.length)
                    existing("$ext/$rest")?.let { return it }
                    existing("/$rest")?.let { return it }
                }
            }
        } catch (_: Exception) {
        }
        return null
    }

    @Suppress("DEPRECATION")
    private fun queryData(uri: Uri): String? = try {
        contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) existing(c.getString(0)) else null
        }
    } catch (_: Exception) {
        null
    }

    private fun existing(path: String): String? = if (File(path).isFile) path else null
}
