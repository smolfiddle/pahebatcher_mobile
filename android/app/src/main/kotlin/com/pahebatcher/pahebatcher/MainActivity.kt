package com.pahebatcher.pahebatcher

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.app.NotificationCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

private const val MPV_PACKAGE = "is.xyz.mpv"

class MainActivity : FlutterActivity() {
    private val executor = Executors.newSingleThreadExecutor()
    private var pendingSavePath: String? = null
    private var pendingSaveFolder: String? = null
    private var pendingSaveMime: String? = null
    private var pendingSaveOwner: String? = null
    private var pendingSaveResult: MethodChannel.Result? = null
    private var streamChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pahebatcher/player")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "open" -> openFile(call.argument<String>("uri"), result)
                    "openStream" -> openStream(
                        call.argument<String>("uri"),
                        result,
                    )
                    "saveDownload" -> saveDownload(
                        call.argument<String>("path"),
                        call.argument<String>("folder"),
                        call.argument<String>("mimeType"),
                        call.argument<String>("owner"),
                        result,
                    )
                    "findDownload" -> findDownload(
                        call.argument<String>("folder"),
                        call.argument<String>("displayName"),
                        result,
                    )
                    "deleteDownload" -> deleteDownload(
                        call.argument<String>("uri"),
                        call.argument<String>("owner"),
                        result,
                    )
                    "showCompletion" -> showCompletion(
                        call.argument<String>("title"),
                        call.argument<String>("body"),
                        call.argument<String>("taskId"),
                        result,
                    )
                    else -> result.notImplemented()
                }
            }
        streamChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "pahebatcher/stream",
        )
        streamChannel!!.setMethodCallHandler { call, result ->
                when (call.method) {
                    "startStreamService" -> startStreamService(
                        call.argument<String>("title"),
                        result,
                    )
                    "stopStreamService" -> stopStreamService(result)
                    else -> result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleStreamStopIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        handleStreamStopIntent(intent)
    }

    private fun handleStreamStopIntent(intent: Intent?) {
        if (intent?.action != StreamService.ACTION_STOP) return
        // Clear the action so a later resume does not stop a new stream.
        intent.action = null
        streamChannel?.invokeMethod("stopStreamFromNotification", null)
    }

    override fun onDestroy() {
        executor.shutdown()
        super.onDestroy()
    }

    /**
     * Standalone dismissible completion notification (FR-10.3).
     *
     * 2026-12-10: one stable notification ID (re-posts replace the previous
     * completion instead of piling up), a 30 s timeout so it cannot linger
     * in the shade, a content intent that opens the app (the entry is then
     * auto-cancelled), and a v2 LOW-importance channel so completions no
     * longer heads-up over the foreground app. [taskId] is accepted for
     * traceability; identity is intentionally the single slot.
     */
    private fun showCompletion(
        title: String?,
        body: String?,
        taskId: String?,
        result: MethodChannel.Result,
    ) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                result.success(false)
                return
            }
            val manager = getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    "pahebatcher_completions_v2",
                    "Completed downloads",
                    NotificationManager.IMPORTANCE_LOW,
                )
                manager.createNotificationChannel(channel)
            }
            val openApp = PendingIntent.getActivity(
                this,
                COMPLETION_NOTIFICATION_ID,
                Intent(this, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP
                },
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_IMMUTABLE,
            )
            val notification = NotificationCompat.Builder(this, "pahebatcher_completions_v2")
                .setSmallIcon(R.drawable.ic_stat_download)
                .setContentTitle(title ?: "Download complete")
                .setContentText(body ?: "Episode saved")
                .setAutoCancel(true)
                .setContentIntent(openApp)
                .setTimeoutAfter(COMPLETION_TIMEOUT_MS)
                .build()
            manager.notify(COMPLETION_NOTIFICATION_ID, notification)
            result.success(true)
        } catch (error: Exception) {
            result.error("notification_failed", error.message, null)
        }
    }

    private fun startStreamService(title: String?, result: MethodChannel.Result) {
        try {
            val intent = Intent(this, StreamService::class.java)
                .putExtra(StreamService.EXTRA_TITLE, title)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
            result.success(true)
        } catch (error: Exception) {
            result.error("stream_service_failed", error.message, null)
        }
    }

    private fun stopStreamService(result: MethodChannel.Result) {
        stopService(Intent(this, StreamService::class.java))
        result.success(true)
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

    private fun openStream(location: String?, result: MethodChannel.Result) {
        val uri = location?.let { Uri.parse(it) }
        if (uri == null || (uri.scheme != "http" && uri.scheme != "https")) {
            result.error("bad_args", "Missing stream URL", null)
            return
        }
        fun viewIntent(packageName: String?): Intent =
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "video/*")
                if (packageName != null) setPackage(packageName)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        try {
            // mpv stays the first choice: it is the tested player for the
            // loopback HLS proxy (spec 8.4). Only when mpv is not installed
            // do we fall back to the Android chooser so VLC / Next Player /
            // Kee Player users are not stranded (user report, 2026-12-07).
            // The fallback cannot steal the mpv path: it runs exclusively
            // on ActivityNotFoundException from the pinned intent.
            startActivity(viewIntent(MPV_PACKAGE))
            result.success(true)
        } catch (error: ActivityNotFoundException) {
            try {
                val chooser = Intent.createChooser(
                    viewIntent(null),
                    "Play with",
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(chooser)
                result.success(true)
            } catch (fallbackError: ActivityNotFoundException) {
                result.error(
                    "player_missing",
                    "Install mpv or another video player to stream",
                    null,
                )
            } catch (fallbackError: Exception) {
                result.error("open_failed", fallbackError.message, null)
            }
        } catch (error: Exception) {
            result.error("open_failed", error.message, null)
        }
    }

    private fun saveDownload(
        path: String?,
        folder: String?,
        mimeType: String?,
        owner: String?,
        result: MethodChannel.Result,
    ) {
        if (path == null) {
            result.error("bad_args", "Missing file path", null)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            pendingSavePath = path
            pendingSaveFolder = folder
            pendingSaveMime = mimeType
            pendingSaveOwner = owner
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
        val safeFolder = sanitizeFolder(folder)
        val safeMime = when (mimeType) {
            "image/jpeg" -> "image/jpeg"
            else -> "video/mp4"
        }
        executor.execute {
            try {
                val uri = copyToDownloads(source, safeFolder, safeMime, owner)
                runOnUiThread { result.success(uri.toString()) }
            } catch (error: Exception) {
                runOnUiThread { result.error("save_failed", error.message, null) }
            }
        }
    }

    private fun deleteMediaEntries(
        collection: Uri,
        selector: String,
        args: Array<String>,
    ) {
        val ids = mutableListOf<Long>()
        contentResolver.query(
            collection,
            arrayOf(MediaStore.Downloads._ID),
            selector,
            args,
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) ids.add(cursor.getLong(0))
        }
        for (id in ids) {
            contentResolver.delete(
                ContentUris.withAppendedId(collection, id),
                null,
                null,
            )
        }
    }

    private data class ExistingMedia(val id: Long, val owner: String?)

    private fun relativeDownloadPath(folder: String): String = buildString {
        append(Environment.DIRECTORY_DOWNLOADS)
        append("/PaheBatcher")
        if (folder.isNotEmpty()) {
            append("/")
            append(folder)
        }
    }

    private fun downloadDirectory(folder: String): File = File(
        Environment.getExternalStoragePublicDirectory(
            Environment.DIRECTORY_DOWNLOADS,
        ),
        if (folder.isEmpty()) "PaheBatcher" else "PaheBatcher/$folder",
    )

    /** Finds an existing episode, including "name (1).mp4" legacy copies. */
    private fun findExistingMedia(
        collection: Uri,
        relativePath: String,
        displayName: String,
    ): ExistingMedia? {
        val projection = arrayOf(
            MediaStore.Downloads._ID,
            MediaStore.Downloads.TITLE,
        )
        // Never adopt a still-pending or zero-byte row as a completed
        // episode (swarm C1-11): filter IS_PENDING=0 and SIZE>0.
        val selector =
            "${MediaStore.Downloads.RELATIVE_PATH}=? AND " +
                "${MediaStore.Downloads.DISPLAY_NAME} LIKE ? AND " +
                "${MediaStore.Downloads.IS_PENDING}=0 AND " +
                "${MediaStore.Downloads.SIZE}>0"
        contentResolver.query(
            collection,
            projection,
            selector,
            arrayOf("$relativePath/", "$displayName%"),
            "${MediaStore.Downloads._ID} ASC",
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                return ExistingMedia(cursor.getLong(0), cursor.getString(1))
            }
        }
        return null
    }

    private fun findDownload(
        folder: String?,
        displayName: String?,
        result: MethodChannel.Result,
    ) {
        val safeFolder = sanitizeFolder(folder)
        val name = displayName?.trim()
        if (name.isNullOrEmpty()) {
            result.error("bad_args", "Missing download name", null)
            return
        }
        executor.execute {
            try {
                val uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val collection = MediaStore.Downloads.getContentUri(
                        MediaStore.VOLUME_EXTERNAL_PRIMARY,
                    )
                    val existing = findExistingMedia(
                        collection,
                        relativeDownloadPath(safeFolder),
                        name,
                    )
                    existing?.let { ContentUris.withAppendedId(collection, it.id) }
                } else {
                    val directory = downloadDirectory(safeFolder)
                    val exact = File(directory, name)
                    val legacy = if (exact.exists()) {
                        exact
                    } else {
                        val stem = name.substringBeforeLast('.')
                        directory.listFiles()?.firstOrNull { candidate ->
                            candidate.name == name || candidate.name.startsWith("$stem (")
                        }
                    }
                    legacy?.let { Uri.fromFile(it) }
                }
                runOnUiThread { result.success(uri?.toString()) }
            } catch (error: Exception) {
                runOnUiThread { result.error("find_failed", error.message, null) }
            }
        }
    }

    private fun copyToDownloads(
        source: File,
        folder: String,
        mimeType: String,
        owner: String?,
    ): Uri {
        val relativePath = relativeDownloadPath(folder)
        val isImage = mimeType.startsWith("image/")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collection = MediaStore.Downloads.getContentUri(
                MediaStore.VOLUME_EXTERNAL_PRIMARY,
            )
            val storedPath = "$relativePath/"
            if (isImage && source.name.startsWith("poster")) {
                // A poster is series-level; keep one current poster and drop
                // the poster (n).jpg duplicates older builds left behind.
                deleteMediaEntries(
                    collection,
                    "${MediaStore.Downloads.RELATIVE_PATH} LIKE ? AND " +
                        "${MediaStore.Downloads.DISPLAY_NAME} LIKE ?",
                    arrayOf("$relativePath/%", "poster%"),
                )
            } else if (!isImage) {
                val existing = findExistingMedia(collection, relativePath, source.name)
                if (existing != null) {
                    val owned = owner != null && existing.owner == owner
                    if (!owned) {
                        // Do not replace another task's file. A re-download
                        // with a fresh session must reuse the existing episode.
                        return ContentUris.withAppendedId(collection, existing.id)
                    }
                    // Same task retrying: replace only the entry this task
                    // owns. A "(1)" copy owned by another task must survive.
                    deleteMediaEntries(
                        collection,
                        "${MediaStore.Downloads.RELATIVE_PATH}=? AND " +
                            "${MediaStore.Downloads.DISPLAY_NAME}=? AND " +
                            "${MediaStore.Downloads.TITLE}=?",
                        arrayOf(storedPath, source.name, owner),
                    )
                }
            }
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, source.name)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(MediaStore.Downloads.RELATIVE_PATH, storedPath)
                put(MediaStore.Downloads.IS_PENDING, 1)
                if (!isImage && owner != null) {
                    put(MediaStore.Downloads.TITLE, owner)
                }
            }
            val item = contentResolver.insert(collection, values)
                ?: throw IOException("Could not create Downloads entry")
            try {
                contentResolver.openOutputStream(item)?.use { output ->
                    source.inputStream().use { input -> input.copyTo(output) }
                } ?: throw IOException("Could not open Downloads entry")
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                contentResolver.update(item, values, null, null)
            } catch (error: Exception) {
                // Remove the pending row so a failed copy cannot be adopted
                // later as a completed episode (swarm C1-11).
                try {
                    contentResolver.delete(item, null, null)
                } catch (_: Exception) {
                    // Best-effort cleanup.
                }
                throw error
            }
            return item
        }

        val directory = downloadDirectory(folder)
        if (!directory.exists() && !directory.mkdirs()) {
            throw IOException("Could not create Download/PaheBatcher folder")
        }
        val target = File(directory, source.name)
        if (!isImage && target.exists()) {
            // Legacy storage has no owner column; never overwrite an episode.
            return Uri.fromFile(target)
        }
        source.copyTo(target, overwrite = isImage)
        return Uri.fromFile(target)
    }

    private fun sanitizeFolder(folder: String?): String {
        if (folder.isNullOrBlank()) return ""
        return folder
            .replace(Regex("[\\\\/:*?\"<>|]"), "_")
            .replace(Regex("[\\x00-\\x1F]"), "_")
            .trim()
            .trim('.')
            .take(120)
    }

    private fun deleteDownload(
        location: String?,
        owner: String?,
        result: MethodChannel.Result,
    ) {
        if (location == null) {
            result.error("bad_args", "Missing file location", null)
            return
        }
        val uri = Uri.parse(location)
        try {
            val deleted = if (uri.scheme == "content" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                // A borrowed reference points at a file owned by another task.
                // Never delete it, even if the caller asks (2026-12-01 fix).
                if (owner == null) {
                    false
                } else {
                    val projection = arrayOf(MediaStore.Downloads.TITLE)
                    val actualOwner = contentResolver.query(uri, projection, null, null, null)
                        ?.use { cursor ->
                            if (cursor.moveToFirst()) cursor.getString(0) else null
                        }
                    if (actualOwner == null || actualOwner != owner) {
                        false
                    } else {
                        contentResolver.delete(uri, null, null) > 0
                    }
                }
            } else if (uri.scheme == "content") {
                // Pre-Q MediaStore still supports TITLE; honour ownership.
                if (owner == null) {
                    false
                } else {
                    val actualOwner = contentResolver.query(
                        uri,
                        arrayOf(MediaStore.MediaColumns.TITLE),
                        null,
                        null,
                        null,
                    )?.use { cursor ->
                        if (cursor.moveToFirst()) cursor.getString(0) else null
                    }
                    if (actualOwner == null || actualOwner != owner) {
                        false
                    } else {
                        contentResolver.delete(uri, null, null) > 0
                    }
                }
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
        val folder = pendingSaveFolder
        val mimeType = pendingSaveMime
        val owner = pendingSaveOwner
        val result = pendingSaveResult
        pendingSavePath = null
        pendingSaveFolder = null
        pendingSaveMime = null
        pendingSaveOwner = null
        pendingSaveResult = null
        if (path == null || result == null) return
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            saveDownload(path, folder, mimeType, owner, result)
        } else {
            result.error("permission_denied", "Storage permission denied", null)
        }
    }

    companion object {
        private const val STORAGE_REQUEST = 41
        private const val COMPLETION_NOTIFICATION_ID = 88001
        private const val COMPLETION_TIMEOUT_MS = 30_000L
    }
}
