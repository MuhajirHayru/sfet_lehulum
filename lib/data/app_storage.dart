import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../util/app_brand.dart';

/// sfet_lehulum permanent storage.
///
/// On Android the shop data lives in the public folder
/// `/storage/emulated/0/SFET_LEHULUM` — visible in any file manager and
/// **not** deleted when the app is uninstalled or its data is cleared.
/// It is granted through Android's "All files access" special permission
/// (requested on first launch). If the user declines, the app falls back
/// to its private documents folder so nothing ever blocks startup.
class AppStorage {
  AppStorage._();
  static Directory? _base;
  static bool usingPublicStorage = false;

  /// Root of the public storage area, shared by every brand variant so
  /// data written by an earlier version of the app is found again.
  static const String publicRoot = '/storage/emulated/0';

  /// Called once at startup before anything touches the disk.
  static Future<void> ensurePermissions() async {
    if (!Platform.isAndroid) return;
    try {
      await [Permission.storage, Permission.manageExternalStorage].request();
    } catch (_) {
      // Permission UI unavailable — fall back to private storage below.
    }
  }

  static Future<Directory> base() async {
    if (_base != null) return _base!;
    if (Platform.isAndroid) {
      final manage = await Permission.manageExternalStorage.isGranted;
      final legacy = await Permission.storage.isGranted;
      if (manage || legacy) {
        try {
          final dir = Directory(p.join(publicRoot, AppBrand.storageFolder));
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
          usingPublicStorage = true;
          _base = dir;
          return dir;
        } catch (_) {
          // Public folder not writable (rare) — fall through to private.
        }
      }
    }
    final docs = await getApplicationDocumentsDirectory();
    _base = docs;
    return docs;
  }

  static Future<Directory> fabricsDir() async {
    final root = await base();
    final dir = Directory(p.join(root.path, 'fabrics'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static Future<Directory> designsDir() async {
    final root = await base();
    final dir = Directory(p.join(root.path, 'designs'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static Future<String> databasePath() async {
    final root = await base();
    return p.join(root.path, AppBrand.databaseFile);
  }

  /// Account data stays in app-private storage and is separated by Firebase
  /// UID so signing into another account cannot expose this account's rows.
  static Future<String> accountDatabasePath(String uid) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(uid)) {
      throw ArgumentError.value(uid, 'uid', 'Invalid Firebase UID.');
    }
    final docs = await getApplicationDocumentsDirectory();
    final directory = Directory(p.join(docs.path, 'accounts'));
    if (!await directory.exists()) await directory.create(recursive: true);
    final name = p.basenameWithoutExtension(AppBrand.databaseFile);
    return p.join(directory.path, '${name}_$uid.db');
  }

  /// Databases written by earlier releases, newest first in priority once
  /// timestamps are compared. The public `ZIZU_FASHION` folder is where the
  /// previous version of this app kept its data; it is carried over on the
  /// first launch of sfet_lehulum so no shop loses its records.
  static Future<List<String>> legacyDatabasePaths() async {
    return [
      p.join(publicRoot, 'ZIZU_FASHION', 'zizi_fashion.db'),
      p.join(publicRoot, 'ZIZI_FASHION', 'zizi_fashion.db'),
      p.join(
        (await getApplicationDocumentsDirectory()).path,
        'zizi_fashion.db',
      ),
    ];
  }
}
