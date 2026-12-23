import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/local_db.dart';

/// Local-first ↔ Firestore synchronization.
///
/// Layout: `users/{uid}/data/{table}/records/{recordId}` — one document
/// per record holding `{v, deleted, data, updatedAt}`.
///
/// Push: rows written locally land in `sync_queue` (see [LocalDb]) and are
/// pushed incrementally — writes are batched per record, deduplicated by
/// document id, and only pending records are sent.
///
/// Pull: per-table cursors (`sync.cursor.<table>`, epoch ms of the last
/// applied server `updatedAt`) drive an incremental `where(updatedAt >
/// cursor)` scan, so unchanged records are never re-downloaded. Remote
/// deletes arrive as tombstone docs (`deleted: true`).
///
/// Conflicts resolve last-write-wins on the `updated_ms` version column:
/// a remote row is applied only when its version is newer than the local
/// one, and a pushed row always carries the freshest local version.
///
/// Images (fabric samples, design photos) are device-local files and are
/// intentionally not synced — only their DB rows would be meaningless
/// without the files, so those tables are excluded from [LocalDb.syncTables].
class SyncService extends ChangeNotifier {
  SyncService(this._db, {FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final LocalDb _db;
  final FirebaseFirestore _firestore;

  /// uid of the signed-in account; null disables syncing entirely.
  String? Function()? uidProvider;

  /// Called after a pull that applied remote changes, so the UI reloads.
  void Function()? onRemoteApplied;

  static const _pageSize = 200;
  static const _maxPagesPerTable = 5;

  bool _running = false;
  bool _queued = false;
  Timer? _debounce;
  int _pendingCount = 0;
  int _failedCount = 0;
  DateTime? _lastSuccessAt;
  String _lastError = '';
  bool get isRunning => _running;
  int get pendingCount => _pendingCount;
  int get failedCount => _failedCount;
  DateTime? get lastSuccessAt => _lastSuccessAt;
  String get lastError => _lastError;

  Future<void> refreshDiagnostics() async {
    try {
      final stats = await _db.syncStats();
      _pendingCount = stats['pending'] ?? 0;
      _failedCount = stats['failed'] ?? 0;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  /// Call after any local mutation (ShopProvider.loadAll does this) to
  /// schedule a push. Debounced so a burst of saves = one sync pass.
  void notifyLocalChange() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 3), () => unawaited(syncNow()));
  }

  /// Full sync pass: push pending queue entries, then pull remote
  /// changes. Safe to call concurrently — overlapping calls coalesce.
  Future<void> syncNow() async {
    if (_running) {
      _queued = true;
      return;
    }
    _running = true;
    notifyListeners();
    await refreshDiagnostics();
    try {
      do {
        _queued = false;
        final uid = uidProvider?.call();
        if (uid == null || uid.isEmpty) return;
        await _push(uid);
        final pulled = await _pull(uid);
        if (pulled > 0) onRemoteApplied?.call();
        _lastSuccessAt = DateTime.now();
        _lastError = '';
      } while (_queued);
    } catch (e) {
      _lastError = e.toString();
    } finally {
      await refreshDiagnostics();
      _running = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  CollectionReference<Map<String, dynamic>> _tableRef(
      String uid, String table) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('data')
        .doc(table)
        .collection('records');
  }

  // ------------------------------------------------------------- push

  Future<void> _push(String uid) async {
    final pending = await _db.pendingSync(limit: _pageSize);
    if (pending.isEmpty) return;
    final done = <int>[];
    var consecutiveFailures = 0;

    for (final item in pending) {
      final queueId = item['id'] as int;
      final table = item['table_name'] as String;
      final recordId = item['record_id'] as String;
      final op = item['op'] as String;
      try {
        final ref = _tableRef(uid, table).doc(recordId);
        if (op == 'delete') {
          // Tombstone: the pull side deletes locally; keeps the doc small.
          await ref.set({
            'v': DateTime.now().millisecondsSinceEpoch,
            'deleted': true,
            'data': <String, dynamic>{},
            'updatedAt': FieldValue.serverTimestamp(),
          });
        } else {
          final rows = await _db.all(table,
              where: 'id = ?', whereArgs: [recordId]);
          if (rows.isEmpty) {
            // Row vanished locally without a queued delete — skip.
            done.add(queueId);
            continue;
          }
          final row = Map<String, dynamic>.from(rows.first);
          final version = (row['updated_ms'] as int?) ?? 0;
          row.remove('updated_ms');
          await ref.set({
            'v': version,
            'deleted': false,
            'data': row,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
        done.add(queueId);
        consecutiveFailures = 0;
      } on FirebaseException catch (e) {
        consecutiveFailures++;
        _lastError = '${e.code}: ${e.message}';
        notifyListeners();
        await _db.markSyncFailed(queueId, '${e.code}: ${e.message}');
        if (consecutiveFailures >= 3) return; // likely offline — stop early
      } catch (e) {
        consecutiveFailures++;
        _lastError = e.toString();
        notifyListeners();
        await _db.markSyncFailed(queueId, e.toString());
        if (consecutiveFailures >= 3) return;
      }
    }
    await _db.markSynced(done);
  }

  // ------------------------------------------------------------- pull

  /// Returns the number of remote records applied to the local database.
  Future<int> _pull(String uid) async {
    final prefs = await SharedPreferences.getInstance();
    var totalApplied = 0;

    for (final table in LocalDb.syncTables) {
      final cursorKey = 'sync.cursor.$table';
      var cursor = prefs.getInt(cursorKey) ?? 0;
      var applied = 0;

      for (var page = 0; page < _maxPagesPerTable; page++) {
        QuerySnapshot<Map<String, dynamic>> snap;
        try {
          snap = await _tableRef(uid, table)
              .where('updatedAt',
                  isGreaterThan:
                      Timestamp.fromMillisecondsSinceEpoch(cursor))
              .orderBy('updatedAt')
              .limit(_pageSize)
              .get();
        } on FirebaseException catch (e) {
          _lastError = '${e.code}: ${e.message}';
          notifyListeners();
          break; // offline / permission — try again next pass
        }
        if (snap.docs.isEmpty) break;

        var maxSeen = cursor;
        for (final doc in snap.docs) {
          final data = doc.data();
          final updatedAt = data['updatedAt'];
          final seen = updatedAt is Timestamp
              ? updatedAt.millisecondsSinceEpoch
              : cursor;
          if (seen > maxSeen) maxSeen = seen;

          final version = (data['v'] as num?)?.toInt() ?? 0;
          final deleted = data['deleted'] == true;
          final recordId = doc.id;
          final localVersion = await _db.localVersion(table, recordId);

          // Last-write-wins: remote applies only when strictly newer.
          // Equal versions mean this device already has the data.
          if (version <= localVersion) continue;

          try {
            if (deleted) {
              await _db.applyRemoteDelete(table, recordId);
            } else {
              final rowData = data['data'];
              if (rowData is Map) {
                await _db.applyRemoteUpsert(
                  table,
                  Map<String, Object?>.from(
                      rowData.map((k, v) => MapEntry(k.toString(), v))),
                  version,
                );
              }
            }
            applied++;
          } catch (_) {
            // Schema drift or a bad doc: skip it, keep the cursor moving.
          }
        }
        cursor = maxSeen;
        await prefs.setInt(cursorKey, cursor);
        if (snap.docs.length < _pageSize) break;
      }
      if (applied > 0) {
        debugPrint('sync: pulled $applied $table records');
        totalApplied += applied;
      }
    }
    return totalApplied;
  }
}
