package com.photovault.photovault_flutter_new

import android.content.ContentUris
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.os.Build
import android.provider.MediaStore
import android.util.Log
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.io.File

class BootSyncKickWorker(
    appContext: Context,
    params: WorkerParameters,
) : Worker(appContext, params) {

    override fun doWork(): androidx.work.ListenableWorker.Result {
        NativeLogger.log(
            context = applicationContext,
            area = "WORKER",
            message = "BootSyncKickWorker start id=$id runAttemptCount=$runAttemptCount",
        )
        return try {
            val scanned = scanAndUpsertMediaStoreRows()
            Log.i(TAG, "Background media scan complete. rows=$scanned")
            NativeLogger.log(
                context = applicationContext,
                area = "WORKER",
                message = "BootSyncKickWorker success rows=$scanned",
            )
            androidx.work.ListenableWorker.Result.success()
        } catch (t: Throwable) {
            Log.e(TAG, "Background media scan failed", t)
            NativeLogger.log(
                context = applicationContext,
                area = "WORKER",
                message = "BootSyncKickWorker retrying runAttemptCount=$runAttemptCount",
                error = t,
            )
            androidx.work.ListenableWorker.Result.retry()
        }
    }

    private fun scanAndUpsertMediaStoreRows(): Int {
        val dbFile = applicationContext.getDatabasePath("localmedia.db")
        NativeLogger.log(
            context = applicationContext,
            area = "WORKER",
            message = "Opening local db path=${dbFile.absolutePath}",
        )
        dbFile.parentFile?.mkdirs()
        val db = SQLiteDatabase.openOrCreateDatabase(dbFile, null)
        try {
            db.rawQuery("PRAGMA journal_mode=WAL;", null).use { }
            db.execSQL(
                """
                CREATE TABLE IF NOT EXISTS localmedia (
                  id INTEGER PRIMARY KEY,
                  path TEXT UNIQUE,
                  upload_name TEXT,
                  mime_type TEXT,
                  file_size INTEGER,
                  last_modified INTEGER,
                  checksum TEXT NULL,
                  transmit_status TEXT,
                  is_new INTEGER
                )
                """.trimIndent(),
            )
            // CRITICAL: Set version to match Flutter's expected version (2)
            // forcing it to avoid unnecessary migrations that might fail
            db.version = 2

            val pageSize = 200
            var offset = 0
            var total = 0

            while (true) {
                val page = queryMediaPage(limit = pageSize, offset = offset)
                NativeLogger.log(
                    context = applicationContext,
                    area = "WORKER",
                    message = "Scanned page offset=$offset rows=${page.size}",
                )
                if (page.isEmpty()) {
                    break
                }
                upsertBatch(db, page)
                total += page.size
                if (page.size < pageSize) {
                    break
                }
                offset += page.size
            }

            return total
        } finally {
            db.close()
        }
    }

    private data class MediaRow(
        val path: String,
        val uploadName: String,
        val mimeType: String,
        val fileSize: Long,
        val lastModified: Long,
    )

    private fun queryMediaPage(limit: Int, offset: Int): List<MediaRow> {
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
        val selection =
            "(${MediaStore.Files.FileColumns.MEDIA_TYPE}=? OR ${MediaStore.Files.FileColumns.MEDIA_TYPE}=?)"
        val selectionArgs = arrayOf(
            MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE.toString(),
            MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO.toString(),
        )
        val sortOrder = "${MediaStore.MediaColumns.DATE_MODIFIED} DESC"

        val rows = ArrayList<MediaRow>(limit)
        val cursor = applicationContext.contentResolver.query(
            uri,
            projection,
            selection,
            selectionArgs,
            sortOrder,
        ) ?: return rows

        cursor.use { c ->
            val idIdx = c.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
            val mimeIdx = c.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE)
            val sizeIdx = c.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
            val modIdx = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_MODIFIED)
            val dataIdx = c.getColumnIndex(MediaStore.MediaColumns.DATA)
            val relIdx = c.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
            val nameIdx = c.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)

            var skipped = 0
            var collected = 0
            while (c.moveToNext()) {
                if (skipped < offset) {
                    skipped += 1
                    continue
                }
                if (collected >= limit) {
                    break
                }

                val id = c.getLong(idIdx)
                val mime = c.getString(mimeIdx) ?: "application/octet-stream"
                val size = c.getLong(sizeIdx)
                val modified = c.getLong(modIdx)
                val displayName = if (nameIdx >= 0) c.getString(nameIdx) else null
                val uploadName = buildUploadName(displayName = displayName, fallbackId = id)
                val contentPath = ContentUris.withAppendedId(uri, id).toString()
                val dataPath = if (dataIdx >= 0) c.getString(dataIdx) else null
                val relativePath = if (relIdx >= 0) c.getString(relIdx) else null
                val path = resolveReadablePath(
                    dataPath = dataPath,
                    relativePath = relativePath,
                    displayName = displayName,
                    fallbackContentUri = contentPath,
                )

                rows.add(
                    MediaRow(
                        path = path,
                        uploadName = uploadName,
                        mimeType = mime,
                        fileSize = size,
                        lastModified = modified,
                    ),
                )
                collected += 1
            }
        }

        return rows
    }

    private fun upsertBatch(db: SQLiteDatabase, rows: List<MediaRow>) {
        db.beginTransaction()
        try {
            for (row in rows) {
                db.execSQL(
                    """
                    INSERT INTO localmedia
                    (path, upload_name, mime_type, file_size, last_modified, checksum, transmit_status, is_new)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(path) DO UPDATE SET
                      upload_name=excluded.upload_name,
                      mime_type=excluded.mime_type,
                      file_size=excluded.file_size,
                      last_modified=excluded.last_modified,
                      is_new=excluded.is_new
                    """.trimIndent(),
                    arrayOf(
                        row.path,
                        row.uploadName,
                        row.mimeType,
                        row.fileSize,
                        row.lastModified,
                        null,
                        "pending",
                        1,
                    ),
                )
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    private fun buildUploadName(displayName: String?, fallbackId: Long): String {
        val name = (displayName ?: fallbackId.toString()).trim()
        val safe = name
            .replace("\\", "_")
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

    companion object {
        private const val TAG = "PVBootSyncWorker"
    }
}
