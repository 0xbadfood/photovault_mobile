package com.photovault.photovault_flutter_new

import android.content.Context
import android.os.Process
import android.util.Log
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

object NativeLogger {
    private const val TAG = "PVNativeLogger"
    private const val MAX_SIZE_BYTES = 2 * 1024 * 1024L
    private val lock = Any()
    private val tsFormat = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", Locale.US)

    fun log(context: Context, area: String, message: String, error: Throwable? = null) {
        val line = buildString {
            append("[")
            append(tsFormat.format(Date()))
            append("][")
            append(area)
            append("] ")
            append("pid=")
            append(Process.myPid())
            append(" ")
            append(message)
            if (error != null) {
                append(" error=")
                append(error.javaClass.simpleName)
                append(": ")
                append(error.message ?: "-")
            }
        }

        Log.i(TAG, line)
        error?.let { Log.e(TAG, "native error", it) }

        try {
            synchronized(lock) {
                val logsDir = File(context.filesDir, "logs")
                if (!logsDir.exists()) {
                    logsDir.mkdirs()
                }
                val logFile = File(logsDir, "native.log")
                rotateIfNeeded(logFile)
                logFile.appendText("$line\n")
            }
        } catch (t: Throwable) {
            Log.e(TAG, "Failed writing native log file", t)
        }
    }

    private fun rotateIfNeeded(file: File) {
        if (!file.exists()) {
            file.createNewFile()
            return
        }
        if (file.length() < MAX_SIZE_BYTES) {
            return
        }
        val backup = File("${file.absolutePath}.1")
        if (backup.exists()) {
            backup.delete()
        }
        file.renameTo(backup)
        file.createNewFile()
    }
}
