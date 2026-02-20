package com.photovault.photovault_flutter_new

import android.content.ContentUris
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.provider.MediaStore
import java.io.FileInputStream
import java.util.concurrent.Executors
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val mediaStoreChannelName = "photovault/media_store"
    private val deviceIdentityChannelName = "photovault/device_identity"
    private val foregroundUploadChannelName = "photovault/foreground_upload"

    // Background thread for heavy I/O (readMediaChunk) to avoid blocking the UI main thread.
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        NativeLogger.log(
            context = this,
            area = "MAIN",
            message = "configureFlutterEngine",
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, mediaStoreChannelName)
            .setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                when (call.method) {
                    "queryMediaPage" -> queryMediaPage(call, result)
                    "readMediaChunk" -> readMediaChunk(call, result)
                    "startMediaObserver" -> {
                        // TODO: Register ContentObserver and stream callbacks to Dart.
                        result.success(null)
                    }
                    "stopMediaObserver" -> {
                        // TODO: Unregister ContentObserver.
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, deviceIdentityChannelName)
            .setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                when (call.method) {
                    "getAndroidId" -> {
                        val androidId = Settings.Secure.getString(
                            contentResolver,
                            Settings.Secure.ANDROID_ID,
                        )
                        result.success(androidId)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, foregroundUploadChannelName)
            .setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                when (call.method) {
                    "startForegroundUploadService" -> {
                        NativeLogger.log(
                            context = this,
                            area = "MAIN",
                            message = "MethodChannel startForegroundUploadService",
                        )
                        ForegroundUploadService.start(this)
                        result.success(null)
                    }
                    "stopForegroundUploadService" -> {
                        NativeLogger.log(
                            context = this,
                            area = "MAIN",
                            message = "MethodChannel stopForegroundUploadService",
                        )
                        ForegroundUploadService.stop(this)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun queryMediaPage(call: MethodCall, result: MethodChannel.Result) {
        val limit = call.argument<Int>("limit") ?: 200
        val offset = call.argument<Int>("offset") ?: 0
        val modifiedAfter = call.argument<Int>("modifiedAfter") ?: 0

        NativeLogger.log(
            context = this,
            area = "MAIN",
            message = "queryMediaPage limit=$limit offset=$offset modAfter=$modifiedAfter",
        )

        val projection = arrayOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.MIME_TYPE,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.MediaColumns.DATA,
            MediaStore.MediaColumns.RELATIVE_PATH,
            MediaStore.MediaColumns.DISPLAY_NAME,
        )

        val uri = MediaStore.Files.getContentUri("external")
        val selection = "(${MediaStore.Files.FileColumns.MEDIA_TYPE}=? OR ${MediaStore.Files.FileColumns.MEDIA_TYPE}=?) AND ${MediaStore.MediaColumns.DATE_MODIFIED}>=?"
        val selectionArgs = arrayOf(
            MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE.toString(),
            MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO.toString(),
            modifiedAfter.toString(),
        )

        val sortOrder = "${MediaStore.MediaColumns.DATE_MODIFIED} DESC"

        val items = mutableListOf<Map<String, Any?>>()
        try {
            val cursor: Cursor? = contentResolver.query(
                uri,
                projection,
                selection,
                selectionArgs,
                sortOrder,
            )

            if (cursor == null) {
                NativeLogger.log(this, "MAIN", "queryMediaPage cursor is null")
                result.success(items)
                return
            }

            cursor.use {
                val count = it.count
                NativeLogger.log(this, "MAIN", "queryMediaPage cursor count=$count")

                val idIdx = it.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                val mimeIdx = it.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE)
                val sizeIdx = it.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
                val modIdx = it.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_MODIFIED)
                val dataIdx = it.getColumnIndex(MediaStore.MediaColumns.DATA)
                val relIdx = it.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                val nameIdx = it.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)

                var skipped = 0
                var collected = 0
                while (it.moveToNext()) {
                    if (skipped < offset) {
                        skipped += 1
                        continue
                    }
                    if (collected >= limit) {
                        break
                    }

                    val id = it.getLong(idIdx)
                    val mime = it.getString(mimeIdx) ?: "application/octet-stream"
                    val size = it.getLong(sizeIdx)
                    val modified = it.getLong(modIdx)
                    val uploadName = buildUploadName(
                        displayName = if (nameIdx >= 0) it.getString(nameIdx) else null,
                        fallbackId = id,
                    )
                    val contentPath = ContentUris.withAppendedId(uri, id).toString()
                    val dataPath = if (dataIdx >= 0) it.getString(dataIdx) else null
                    val relativePath = if (relIdx >= 0) it.getString(relIdx) else null
                    val displayName = if (nameIdx >= 0) it.getString(nameIdx) else null
                    val path = resolveReadablePath(
                        dataPath = dataPath,
                        relativePath = relativePath,
                        displayName = displayName,
                        fallbackContentUri = contentPath,
                    )

                    items.add(
                        mapOf(
                            "path" to path,
                            "upload_name" to uploadName,
                            "mime_type" to mime,
                            "file_size" to size,
                            "last_modified" to modified,
                        )
                    )
                    collected += 1
                }
                NativeLogger.log(this, "MAIN", "queryMediaPage collected=$collected")
            }
        } catch (e: Exception) {
            NativeLogger.log(this, "MAIN", "queryMediaPage error: ${e.message}")
            e.printStackTrace()
        }

        result.success(items)
    }

    private fun readMediaChunk(call: MethodCall, result: MethodChannel.Result) {
        // Extract arguments on main thread (safe, cheap)
        val path = call.argument<String>("path")
        val offset = (call.argument<Number>("offset") ?: 0).toLong()
        val length = (call.argument<Number>("length") ?: 0).toInt()
        if (path.isNullOrEmpty() || length <= 0) {
            result.success(ByteArray(0))
            return
        }

        // File I/O runs on a background thread to avoid blocking the Android main thread.
        // This prevents UI lag in Engine A when Engine B reads large chunks (up to 8 MB).
        val resolver = contentResolver  // capture for background thread
        ioExecutor.execute {
            try {
                val data: ByteArray = if (path.startsWith("content://")) {
                    readContentUri(resolver, path, offset, length)
                } else {
                    readFilePath(path, offset, length)
                }
                mainHandler.post { result.success(data) }
            } catch (e: Exception) {
                mainHandler.post { result.error("READ_MEDIA_CHUNK_ERROR", e.message, null) }
            }
        }
    }

    private fun readContentUri(
        resolver: android.content.ContentResolver,
        path: String,
        offset: Long,
        length: Int,
    ): ByteArray {
        val uri = Uri.parse(path)
        val pfd = resolver.openFileDescriptor(uri, "r")
            ?: return ByteArray(0)
        pfd.use { fd ->
            FileInputStream(fd.fileDescriptor).use { fis ->
                fis.channel.position(offset)
                val buffer = ByteArray(length)
                val read = fis.read(buffer, 0, length)
                return if (read <= 0) ByteArray(0) else buffer.copyOf(read)
            }
        }
    }

    private fun readFilePath(
        path: String,
        offset: Long,
        length: Int,
    ): ByteArray {
        val raf = java.io.RandomAccessFile(path, "r")
        raf.use {
            it.seek(offset)
            val buffer = ByteArray(length)
            val read = it.read(buffer, 0, length)
            return if (read <= 0) ByteArray(0) else buffer.copyOf(read)
        }
    }

    private fun buildUploadName(
        displayName: String?,
        fallbackId: Long,
    ): String {
        val name = (displayName ?: fallbackId.toString()).trim()
        val safe = name
            .replace("\\\\", "_")
            .replace("/", "_")
            .replace("..", "_")
        return if (safe.isEmpty()) fallbackId.toString() else safe
    }

    private fun resolveReadablePath(
        dataPath: String?,
        relativePath: String?,
        displayName: String?,
        fallbackContentUri: String,
    ): String {
        val direct = dataPath?.trim()
        if (!direct.isNullOrEmpty()) {
            return direct
        }

        val rel = relativePath?.trim().orEmpty()
        val name = displayName?.trim().orEmpty()
        if (rel.isNotEmpty() && name.isNotEmpty()) {
            val candidate = "/storage/emulated/0/$rel$name"
            return candidate
        }

        return fallbackContentUri
    }
}
