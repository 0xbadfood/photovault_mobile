package com.photovault.photovault_flutter_new

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.SystemClock
import android.provider.MediaStore
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugins.GeneratedPluginRegistrant
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import java.util.concurrent.Executors
import android.os.Handler
import android.os.Looper

class ForegroundUploadService : Service() {
    private var shouldRestart = true
    private var engine: FlutterEngine? = null

    // Background thread for readMediaChunk I/O to avoid blocking the main looper.
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate() {
        super.onCreate()
        NativeLogger.log(
            context = this,
            area = "FG_SERVICE",
            message = "onCreate",
        )
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        NativeLogger.log(
            context = this,
            area = "FG_SERVICE",
            message = "onStartCommand action=${intent?.action ?: "null"} flags=$flags startId=$startId",
        )
        when (intent?.action) {
            ACTION_STOP -> {
                shouldRestart = false
                stopHeadlessEngine()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_START, null -> {
                shouldRestart = true
                ensureNotificationChannel()
                startForeground(NOTIFICATION_ID, buildNotification())
                startHeadlessEngineIfNeeded()
                return START_STICKY
            }
            else -> return START_STICKY
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        NativeLogger.log(
            context = this,
            area = "FG_SERVICE",
            message = "onTaskRemoved shouldRestart=$shouldRestart",
        )
        if (shouldRestart) {
            stopHeadlessEngine()
            scheduleSelfRestart()
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        stopHeadlessEngine()
        NativeLogger.log(
            context = this,
            area = "FG_SERVICE",
            message = "onDestroy shouldRestart=$shouldRestart",
        )
        if (shouldRestart) {
            scheduleSelfRestart()
        }
    }

    private fun startHeadlessEngineIfNeeded() {
        if (engine != null) {
            NativeLogger.log(
                context = this,
                area = "FG_SERVICE",
                message = "Headless engine already running",
            )
            return
        }

        try {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(this)
            loader.ensureInitializationComplete(this, null)

            val flutterEngine = FlutterEngine(this)
            GeneratedPluginRegistrant.registerWith(flutterEngine)

            // Register native_trace channel
            MethodChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                "photovault/native_trace",
            ).setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                when (call.method) {
                    "log" -> {
                        val message = call.argument<String>("message") ?: "-"
                        NativeLogger.log(
                            context = this,
                            area = "DART_BG",
                            message = message,
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

            // Register media_store channel — required for scanning and uploading
            MethodChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                "photovault/media_store",
            ).setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                when (call.method) {
                    "queryMediaPage" -> queryMediaPage(call, result)
                    "readMediaChunk" -> readMediaChunk(call, result)
                    else -> result.notImplemented()
                }
            }

            val appBundlePath = loader.findAppBundlePath()
            val entrypoint = DartExecutor.DartEntrypoint(
                appBundlePath,
                "foregroundServiceEntrypoint",
            )
            flutterEngine.dartExecutor.executeDartEntrypoint(entrypoint)
            engine = flutterEngine

            NativeLogger.log(
                context = this,
                area = "FG_SERVICE",
                message = "Headless engine started entrypoint=foregroundServiceEntrypoint",
            )
        } catch (t: Throwable) {
            NativeLogger.log(
                context = this,
                area = "FG_SERVICE",
                message = "Failed to start headless engine",
                error = t,
            )
        }
    }

    // ── MediaStore helpers (same logic as MainActivity) ──────────────

    private fun queryMediaPage(call: MethodCall, result: MethodChannel.Result) {
        val limit = call.argument<Int>("limit") ?: 200
        val offset = call.argument<Int>("offset") ?: 0
        val modifiedAfter = call.argument<Int>("modifiedAfter") ?: 0

        NativeLogger.log(
            context = this,
            area = "FG_SERVICE",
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
            val cursor: Cursor? = contentResolver.query(uri, projection, selection, selectionArgs, sortOrder)
            if (cursor == null) {
                NativeLogger.log(this, "FG_SERVICE", "queryMediaPage cursor is null")
                result.success(items)
                return
            }
            cursor.use {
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
                    if (skipped < offset) { skipped += 1; continue }
                    if (collected >= limit) break

                    val id = it.getLong(idIdx)
                    val mime = it.getString(mimeIdx) ?: "application/octet-stream"
                    val size = it.getLong(sizeIdx)
                    val modified = it.getLong(modIdx)
                    val displayName = if (nameIdx >= 0) it.getString(nameIdx) else null
                    val dataPath = if (dataIdx >= 0) it.getString(dataIdx) else null
                    val relativePath = if (relIdx >= 0) it.getString(relIdx) else null
                    val contentPath = ContentUris.withAppendedId(uri, id).toString()

                    val uploadName = buildUploadName(displayName, id)
                    val path = resolveReadablePath(dataPath, relativePath, displayName, contentPath)

                    items.add(mapOf(
                        "path" to path,
                        "upload_name" to uploadName,
                        "mime_type" to mime,
                        "file_size" to size,
                        "last_modified" to modified,
                    ))
                    collected += 1
                }
                NativeLogger.log(this, "FG_SERVICE", "queryMediaPage collected=$collected")
            }
        } catch (e: Exception) {
            NativeLogger.log(this, "FG_SERVICE", "queryMediaPage error: ${e.message}")
        }
        result.success(items)
    }

    private fun readMediaChunk(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val offset = (call.argument<Number>("offset") ?: 0).toLong()
        val length = (call.argument<Number>("length") ?: 0).toInt()
        if (path.isNullOrEmpty() || length <= 0) {
            result.success(ByteArray(0))
            return
        }

        val resolver = contentResolver
        ioExecutor.execute {
            try {
                val data: ByteArray = if (path.startsWith("content://")) {
                    val uri = Uri.parse(path)
                    val pfd = resolver.openFileDescriptor(uri, "r")
                    if (pfd == null) {
                        ByteArray(0)
                    } else {
                        pfd.use { fd ->
                            FileInputStream(fd.fileDescriptor).use { fis ->
                                fis.channel.position(offset)
                                val buffer = ByteArray(length)
                                val read = fis.read(buffer, 0, length)
                                if (read <= 0) ByteArray(0) else buffer.copyOf(read)
                            }
                        }
                    }
                } else {
                    val raf = java.io.RandomAccessFile(path, "r")
                    raf.use {
                        it.seek(offset)
                        val buffer = ByteArray(length)
                        val read = it.read(buffer, 0, length)
                        if (read <= 0) ByteArray(0) else buffer.copyOf(read)
                    }
                }
                mainHandler.post { result.success(data) }
            } catch (e: Exception) {
                mainHandler.post { result.error("READ_MEDIA_CHUNK_ERROR", e.message, null) }
            }
        }
    }

    private fun buildUploadName(displayName: String?, fallbackId: Long): String {
        val name = (displayName ?: fallbackId.toString()).trim()
        val safe = name.replace("\\\\", "_").replace("/", "_").replace("..", "_")
        return if (safe.isEmpty()) fallbackId.toString() else safe
    }

    private fun resolveReadablePath(
        dataPath: String?, relativePath: String?, displayName: String?, fallbackContentUri: String,
    ): String {
        val direct = dataPath?.trim()
        if (!direct.isNullOrEmpty()) return direct
        val rel = relativePath?.trim().orEmpty()
        val name = displayName?.trim().orEmpty()
        if (rel.isNotEmpty() && name.isNotEmpty()) return "/storage/emulated/0/$rel$name"
        return fallbackContentUri
    }

    private fun stopHeadlessEngine() {
        val flutterEngine = engine ?: return
        try {
            flutterEngine.destroy()
            NativeLogger.log(
                context = this,
                area = "FG_SERVICE",
                message = "Headless engine stopped",
            )
        } catch (t: Throwable) {
            NativeLogger.log(
                context = this,
                area = "FG_SERVICE",
                message = "Failed stopping headless engine",
                error = t,
            )
        } finally {
            engine = null
        }
    }

    private fun scheduleSelfRestart() {
        try {
            NativeLogger.log(
                context = this,
                area = "FG_SERVICE",
                message = "Scheduling self restart delayMs=$RESTART_DELAY_MS",
            )
            val restartIntent = Intent(this, ForegroundUploadService::class.java).apply {
                action = ACTION_START
            }
            val pendingIntent = PendingIntent.getService(
                this,
                RESTART_REQUEST_CODE,
                restartIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val alarmManager = getSystemService(Context.ALARM_SERVICE) as AlarmManager
            alarmManager.setAndAllowWhileIdle(
                AlarmManager.ELAPSED_REALTIME_WAKEUP,
                SystemClock.elapsedRealtime() + RESTART_DELAY_MS,
                pendingIntent,
            )
        } catch (t: Throwable) {
            Log.w(TAG, "Failed to schedule foreground service restart", t)
            NativeLogger.log(
                context = this,
                area = "FG_SERVICE",
                message = "Failed scheduling self restart",
                error = t,
            )
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            CHANNEL_ID,
            "PhotoVault Background Upload",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Keeps media upload active while app is not in focus"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(): Notification {
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("PhotoVault")
            .setContentText("Background upload is active")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }

    companion object {
        private const val TAG = "PVForegroundService"
        private const val CHANNEL_ID = "photovault_foreground_upload"
        private const val NOTIFICATION_ID = 41011
        private const val RESTART_DELAY_MS = 2_000L
        private const val RESTART_REQUEST_CODE = 9091
        private const val ACTION_START = "photovault.action.FG_UPLOAD_START"
        private const val ACTION_STOP = "photovault.action.FG_UPLOAD_STOP"

        fun start(context: Context) {
            NativeLogger.log(
                context = context,
                area = "FG_SERVICE",
                message = "start() requested",
            )
            val intent = Intent(context, ForegroundUploadService::class.java).apply {
                action = ACTION_START
            }
            ContextCompat.startForegroundService(context, intent)
        }

        fun stop(context: Context) {
            NativeLogger.log(
                context = context,
                area = "FG_SERVICE",
                message = "stop() requested",
            )
            val intent = Intent(context, ForegroundUploadService::class.java).apply {
                action = ACTION_STOP
            }
            context.startService(intent)
        }
    }
}
