package com.pahebatcher.pahebatcher

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val executor = Executors.newSingleThreadExecutor()
    private var pendingSavePath: String? = null
    private var pendingSaveResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pahebatcher/player")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "open" -> openFile(call.argument<String>("uri"), result)
                    "saveDownload" -> saveDownload(call.argument<String>("path"), result)
                    "deleteDownload" -> deleteDownload(call.argument<String>("uri"), result)
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        executor.shutdown()
        super.onDestroy()
    }

    private fun openFile(location: String?, result: MethodChannel.Result) {
        if (location == null) {
            result.error("bad_args", "Missing file location", null)
            return
        }
        val uri = Uri.parse(location)
        if (uri.scheme == "file") {
            val file = File(uri.path ?: "")
            if (!file.exists()) {
                result.error("missing_file", "File does not exist", null)
                return
            }
        }
        try {
            val view = Intent(Intent.ACTION_VIEW).apply {
                if (uri.scheme == "file") {
                    val shared = FileProvider.getUriForFile(
                        this@MainActivity,
                        "$packageName.fileprovider",
                        File(uri.path ?: ""),
                    )
                    setDataAndType(shared, "video/mp4")
                } else {
                    setDataAndType(uri, "video/mp4")
                }
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(Intent.createChooser(view, "Play with"))
            result.success(true)
        } catch (error: Exception) {
            result.error("open_failed", error.message, null)
        }
    }

    private fun saveDownload(path: String?, result: MethodChannel.Result) {
        if (path == null) {
            result.error("bad_args", "Missing file path", null)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            pendingSavePath = path
            pendingSaveResult = result
            requestPermissions(
                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                STORAGE_REQUEST,
            )
            return
        }
        val source = File(path)
        if (!source.exists()) {
            result.error("missing_file", "File does not exist", null)
            return
        }
        executor.execute {
            try {
                val uri = copyToDownloads(source)
                runOnUiThread { result.success(uri.toString()) }
            } catch (error: Exception) {
                runOnUiThread { result.error("save_failed", error.message, null) }
            }
        }
    }

    private fun copyToDownloads(source: File): Uri {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, source.name)
                put(MediaStore.Downloads.MIME_TYPE, "video/mp4")
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    "${Environment.DIRECTORY_DOWNLOADS}/PaheBatcher",
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val collection = MediaStore.Downloads.getContentUri(
                MediaStore.VOLUME_EXTERNAL_PRIMARY,
            )
            val item = contentResolver.insert(collection, values)
                ?: throw IOException("Could not create Downloads entry")
            contentResolver.openOutputStream(item)?.use { output ->
                source.inputStream().use { input -> input.copyTo(output) }
            } ?: throw IOException("Could not open Downloads entry")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(item, values, null, null)
            return item
        }

        val directory = File(
            Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOWNLOADS,
            ),
            "PaheBatcher",
        )
        if (!directory.exists() && !directory.mkdirs()) {
            throw IOException("Could not create Download/PaheBatcher")
        }
        var target = File(directory, source.name)
        var suffix = 1
        while (target.exists()) {
            val name = source.nameWithoutExtension
            val extension = source.extension
            target = File(
                directory,
                if (extension.isEmpty()) "$name (${suffix++})"
                else "$name (${suffix++}).$extension",
            )
        }
        source.copyTo(target)
        return Uri.fromFile(target)
    }

    private fun deleteDownload(location: String?, result: MethodChannel.Result) {
        if (location == null) {
            result.error("bad_args", "Missing file location", null)
            return
        }
        val uri = Uri.parse(location)
        try {
            val deleted = if (uri.scheme == "content") {
                contentResolver.delete(uri, null, null) > 0
            } else {
                val file = File(uri.path ?: "")
                file.exists() && file.delete()
            }
            result.success(deleted)
        } catch (error: Exception) {
            result.error("delete_failed", error.message, null)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != STORAGE_REQUEST) return
        val path = pendingSavePath
        val result = pendingSaveResult
        pendingSavePath = null
        pendingSaveResult = null
        if (path == null || result == null) return
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            saveDownload(path, result)
        } else {
            result.error("permission_denied", "Storage permission denied", null)
        }
    }

    companion object {
        private const val STORAGE_REQUEST = 41
    }
}
