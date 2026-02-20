import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class LocalMediaDb {
  LocalMediaDb._();

  static final LocalMediaDb instance = LocalMediaDb._();
  static const String tableName = 'localmedia';

  Database? _db;

  Future<Database> get database async {
    final existing = _db;
    if (existing != null) return existing;

    final dbPath = await getDatabasesPath();
    final path = p.join(dbPath, 'localmedia.db');
    _db = await openDatabase(
      path,
      version: 2,
      onConfigure: (db) async {
        await db.rawQuery('PRAGMA journal_mode=WAL;');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS $tableName (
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
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            "ALTER TABLE $tableName ADD COLUMN upload_name TEXT DEFAULT ''",
          );
        }
      },
    );
    return _db!;
  }

  Future<void> close() async {
    final db = _db;
    if (db != null && db.isOpen) {
      await db.close();
    }
    _db = null;
  }
}
