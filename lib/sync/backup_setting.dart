import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class BackupSetting {
  static const String _fileName = 'backup_stopped.txt';

  static Future<File> _getFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File(p.join(dir.path, _fileName));
  }

  /// Returns true if backup is stopped. Defaults to false.
  static Future<bool> isStopped() async {
    try {
      final file = await _getFile();
      if (!await file.exists()) {
        return false;
      }
      final contents = await file.readAsString();
      return contents.trim() == '1';
    } catch (e) {
      // On error, default to false (don't stop backup)
      return false;
    }
  }

  /// Sets the backup stopped state.
  static Future<void> setStopped(bool stopped) async {
    try {
      final file = await _getFile();
      final content = stopped ? '1' : '0';
      await file.writeAsString(content, flush: true);
    } catch (e) {
      // Ignore errors silently as this is called from UI async
    }
  }
}
