import 'package:sqflite/sqflite.dart';
import 'package:synchronized/synchronized.dart';
import 'package:path/path.dart' as p;

import '../models/local_media.dart';
import 'local_media_db.dart';

class BackupCounts {
  const BackupCounts({
    required this.totalDiscovered,
    required this.completed,
    required this.pending,
  });

  final int totalDiscovered;
  final int completed;
  final int pending;
}

class LocalMediaDao {
  LocalMediaDao(this._db);

  final LocalMediaDb _db;
  final Lock _writeLock = Lock();

  Future<void> upsertMedia(LocalMedia media) async {
    await _writeLock.synchronized(() async {
      final db = await _db.database;
      await _upsertPreserveTransmitStatus(db, media);
    });
  }

  Future<void> upsertMediaBatch(List<LocalMedia> items) async {
    if (items.isEmpty) return;
    await _writeLock.synchronized(() async {
      final db = await _db.database;
      await db.transaction((txn) async {
        for (final item in items) {
          await _upsertPreserveTransmitStatus(txn, item);
        }
      });
    });
  }

  Future<void> _upsertPreserveTransmitStatus(DatabaseExecutor db, LocalMedia media) async {
    await db.rawInsert(
      '''
      INSERT INTO ${LocalMediaDb.tableName}
      (path, upload_name, mime_type, file_size, last_modified, checksum, transmit_status, is_new)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(path) DO UPDATE SET
        upload_name=excluded.upload_name,
        mime_type=excluded.mime_type,
        file_size=excluded.file_size,
        last_modified=excluded.last_modified,
        is_new=excluded.is_new
      ''',
      [
        media.path,
        media.uploadName,
        media.mimeType,
        media.fileSize,
        media.lastModified,
        media.checksum,
        media.transmitStatus.name,
        media.isNew ? 1 : 0,
      ],
    );
  }

  Future<List<LocalMedia>> fetchUndoneBatch({int limit = 20}) async {
    final db = await _db.database;
    final rows = await db.query(
      LocalMediaDb.tableName,
      where: "transmit_status != ?",
      whereArgs: ['done'],
      limit: limit,
    );
    return rows.map(LocalMedia.fromDbMap).toList(growable: false);
  }

  Future<void> markDone(int id) async {
    await _updateStatus(id, TransmitStatus.done);
  }

  Future<void> markError(int id) async {
    await _updateStatus(id, TransmitStatus.error);
  }

  Future<void> markPartial(int id) async {
    await _updateStatus(id, TransmitStatus.partial);
  }

  /// Batch-update multiple rows to 'done' in a single transaction.
  /// Significantly reduces Lock contention and WAL growth during upload.
  Future<void> markDoneBatch(List<int> ids) async {
    if (ids.isEmpty) return;
    await _writeLock.synchronized(() async {
      final db = await _db.database;
      await db.transaction((txn) async {
        for (final id in ids) {
          await txn.update(
            LocalMediaDb.tableName,
            {'transmit_status': TransmitStatus.done.name},
            where: 'id = ?',
            whereArgs: [id],
          );
        }
      });
    });
  }

  Future<void> _updateStatus(int id, TransmitStatus status) async {
    await _writeLock.synchronized(() async {
      final db = await _db.database;
      await db.update(
        LocalMediaDb.tableName,
        {'transmit_status': status.name},
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  Future<void> updateFromServerInit({
    required Set<String> completedPaths,
    required Map<String, int> partialOffsets,
  }) async {
    await _writeLock.synchronized(() async {
      final db = await _db.database;
      final batch = db.batch();

      // Treat server init response as authoritative for current remote state.
      // Rows not present in completed/partial sets are considered pending.
      batch.rawUpdate(
        "UPDATE ${LocalMediaDb.tableName} "
        "SET transmit_status = ? "
        "WHERE transmit_status != ?",
        [TransmitStatus.pending.name, TransmitStatus.error.name],
      );

      for (final path in completedPaths) {
        final filename = p.basename(path);
        batch.update(
          LocalMediaDb.tableName,
          {'transmit_status': TransmitStatus.done.name},
          where: 'path = ? OR upload_name = ?',
          whereArgs: [path, filename],
        );
      }

      for (final path in partialOffsets.keys) {
        final filename = p.basename(path);
        batch.update(
          LocalMediaDb.tableName,
          {'transmit_status': TransmitStatus.partial.name},
          where: 'path = ? OR upload_name = ?',
          whereArgs: [path, filename],
        );
      }

      await batch.commit(noResult: true);
    });
  }

  Future<BackupCounts> getCounts() async {
    final db = await _db.database;

    final total = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM ${LocalMediaDb.tableName}'),
        ) ??
        0;

    final done = Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM ${LocalMediaDb.tableName} WHERE transmit_status = ?",
            ['done'],
          ),
        ) ??
        0;

    final pending = Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM ${LocalMediaDb.tableName} WHERE transmit_status != ?",
            ['done'],
          ),
        ) ??
        0;

    return BackupCounts(totalDiscovered: total, completed: done, pending: pending);
  }

  Future<int> countPending() async {
    final db = await _db.database;
    return Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM ${LocalMediaDb.tableName} WHERE transmit_status != ?",
            ['done'],
          ),
        ) ??
        0;
  }

  Future<void> pruneRowsNotInPaths(Set<String> paths) async {
    await _writeLock.synchronized(() async {
      final db = await _db.database;
      if (paths.isEmpty) {
        await db.delete(LocalMediaDb.tableName);
        return;
      }

      final placeholders = List.filled(paths.length, '?').join(',');
      await db.delete(
        LocalMediaDb.tableName,
        where: 'path NOT IN ($placeholders)',
        whereArgs: paths.toList(growable: false),
      );
    });
  }
}
