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
/// Pull: per-account/table cursors with document-ID tie-breaks drive
/// incremental, paginated reads. A short timestamp overlap catches updates
/// sharing a server timestamp. Remote deletes arrive as tombstone docs.
///
/// Conflicts use a Firestore transaction and the local version clock:
/// newer remote versions are applied locally; older queued writes cannot
/// replace them. Equal-version conflicts resolve in favor of the remote.
///
/// Image file paths are excluded from payloads; the associated database
/// records still sync, while each device retains its own local file path.
class SyncService extends ChangeNotifier {
  SyncService(
    this._db, {
    FirebaseFirestore? firestore,
    bool startPeriodic = true,
  }) : _firestoreOverride = firestore {
    // The periodic timer exists only for the in-app UI client. The
    // WorkManager background dispatcher creates a short-lived SyncService
    // and disposes it right away (startPeriodic: false), so it cannot leak
    // a timer in a background isolate.
    if (startPeriodic) {
      _periodicSync = Timer.periodic(const Duration(minutes: 5), (_) {
        if (!_disposed && uidProvider?.call() != null) unawaited(syncNow());
      });
    }
  }

  final LocalDb _db;
  final FirebaseFirestore? _firestoreOverride;

  // Resolved lazily: constructing the service (and unit tests) must work
  // without an initialized Firebase app.
  FirebaseFirestore get _firestore =>
      _firestoreOverride ?? FirebaseFirestore.instance;

  /// uid of the signed-in account; null disables syncing entirely.
  String? Function()? uidProvider;

  /// Called after a pull that applied remote changes, so the UI reloads.
  void Function()? onRemoteApplied;

  /// Schedules durable, network-constrained work on Android.
  Future<void> Function()? onBackgroundSyncRequested;

  static const _pageSize = 200;
  static const _maxPagesPerTable = 5;

  bool _running = false;
  bool _queued = false;
  Timer? _debounce;
  Timer? _periodicSync;
  Timer? _retryTimer;
  int _retryAttempt = 0;
  bool _disposed = false;
  int _pendingCount = 0;
  int _failedCount = 0;
  DateTime? _lastSuccessAt;
  String _lastError = '';
  bool get isRunning => _running;
  int get pendingCount => _pendingCount;
  int get failedCount => _failedCount;
  DateTime? get lastSuccessAt => _lastSuccessAt;
  String get lastError => _lastError;

  Future<void> refreshDiagnostics({String? accountUid}) async {
    try {
      final stats = await _db.syncStats(accountUid: accountUid);
      _pendingCount = stats['pending'] ?? 0;
      _failedCount = stats['failed'] ?? 0;
      if (!_disposed) notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      if (!_disposed) notifyListeners();
    }
  }

  /// Call after any local mutation (ShopProvider.loadAll does this) to
  /// schedule a push. Debounced so a burst of saves = one sync pass.
  void notifyLocalChange() {
    final request = onBackgroundSyncRequested;
    if (request != null) {
      unawaited(
        request().catchError((Object error) {
          _lastError = error.toString();
          notifyListeners();
        }),
      );
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 3), () => unawaited(syncNow()));
  }

  /// Full sync pass: push pending queue entries, then pull remote
  /// changes. Safe to call concurrently — overlapping calls coalesce.
  ///
  /// Firestore's own offline persistence already queues writes made while
  /// offline and flushes them as soon as connectivity returns, so a failed
  /// pass (likely offline) schedules a short retry and then a slower
  /// backoff so the queue drains on its own as soon as the network is back.
  Future<void> syncNow() async {
    if (_disposed) return;
    if (_running) {
      _queued = true;
      return;
    }
    _running = true;
    notifyListeners();
    await refreshDiagnostics(accountUid: uidProvider?.call());
    try {
      do {
        _queued = false;
        _lastError = '';
        final uid = uidProvider?.call();
        if (uid == null || uid.isEmpty) return;
        final pushedRemote = await _push(uid);
        final pulled = await _pull(uid);
        if (pushedRemote + pulled > 0) onRemoteApplied?.call();
        if (_lastError.isEmpty) {
          _lastSuccessAt = DateTime.now();
          _retryAttempt = 0;
        }
      } while (_queued);
    } catch (e) {
      _lastError = e.toString();
    } finally {
      await refreshDiagnostics(accountUid: uidProvider?.call());
      _running = false;
      if (!_disposed) {
        notifyListeners();
        _scheduleRetryIfNeeded();
      }
    }
  }

  /// Backoff after a pass that left errors or pending records: 30s, 60s,
  /// 120s, 240s, then every 5 minutes. A successful pass resets it.
  /// WorkManager's network-constrained task covers the app-closed case.
  void _scheduleRetryIfNeeded() {
    if (_disposed) return;
    if (_lastError.isEmpty && _pendingCount == 0) return;
    final uid = uidProvider?.call();
    if (uid == null || uid.isEmpty) return;
    _retryTimer?.cancel();
    const delays = [30, 60, 120, 240, 300];
    final seconds = delays[_retryAttempt.clamp(0, delays.length - 1)];
    _retryAttempt++;
    _retryTimer = Timer(Duration(seconds: seconds), () {
      if (!_disposed) unawaited(syncNow());
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _periodicSync?.cancel();
    _retryTimer?.cancel();
    super.dispose();
  }

  CollectionReference<Map<String, dynamic>> _tableRef(
    String uid,
    String table,
  ) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('data')
        .doc(table)
        .collection('records');
  }

  // ------------------------------------------------------------- push

  Future<int> _push(String uid) async {
    var remotelyApplied = 0;

    for (var batchPage = 0; batchPage < _maxPagesPerTable; batchPage++) {
      final pending = await _db.pendingSync(limit: _pageSize, accountUid: uid);
      if (pending.isEmpty) break;
      final done = <int>[];
      var consecutiveFailures = 0;

      for (final item in pending) {
        final queueId = item['id'] as int;
        final table = item['table_name'] as String;
        final recordId = item['record_id'] as String;
        final op = item['op'] as String;
        try {
          final ref = _tableRef(uid, table).doc(recordId);
          final Map<String, dynamic> payload;
          if (op == 'delete') {
            final createdAt = DateTime.tryParse(
              item['created_at'] as String? ?? '',
            );
            payload = {
              'v':
                  createdAt?.microsecondsSinceEpoch ??
                  DateTime.now().microsecondsSinceEpoch,
              'deleted': true,
              'data': <String, dynamic>{},
              'updatedAt': FieldValue.serverTimestamp(),
            };
          } else {
            final rows = await _db.all(
              table,
              where: 'id = ?',
              whereArgs: [recordId],
              accountUid: uid,
            );
            if (rows.isEmpty) {
              // Row vanished locally without a queued delete — skip.
              done.add(queueId);
              continue;
            }
            final row = Map<String, dynamic>.from(rows.first);
            final version = (row['updated_ms'] as int?) ?? 0;
            row.remove('updated_ms');
            if (table == 'fabric_samples') row.remove('photo_path');
            if (table == 'order_design_images') row.remove('path');
            payload = {
              'v': version,
              'deleted': false,
              'data': row,
              'updatedAt': FieldValue.serverTimestamp(),
            };
          }

          Map<String, dynamic>? remoteWinner;
          await _firestore.runTransaction((transaction) async {
            final remote = await transaction.get(ref);
            final remoteVersion = (remote.data()?['v'] as num?)?.toInt() ?? 0;
            final localVersion = (payload['v'] as num).toInt();
            if (remote.exists && remoteVersion >= localVersion) {
              remoteWinner = remote.data();
              return;
            }
            transaction.set(ref, payload);
          });
          if (remoteWinner != null) {
            if (await _applyRemoteRecord(table, recordId, remoteWinner!, uid)) {
              remotelyApplied++;
            }
          }
          done.add(queueId);
          consecutiveFailures = 0;
        } on FirebaseException catch (e) {
          consecutiveFailures++;
          _lastError = '${e.code}: ${e.message}';
          notifyListeners();
          await _db.markSyncFailed(
            queueId,
            '${e.code}: ${e.message}',
            accountUid: uid,
          );
          if (consecutiveFailures >= 3) break; // likely offline — stop early
        } catch (e) {
          consecutiveFailures++;
          _lastError = e.toString();
          notifyListeners();
          await _db.markSyncFailed(queueId, e.toString(), accountUid: uid);
          if (consecutiveFailures >= 3) break;
        }
      }
      await _db.markSynced(done, accountUid: uid);
      if (pending.length < _pageSize || done.length < pending.length) break;
    }
    return remotelyApplied;
  }

  Future<bool> _applyRemoteRecord(
    String table,
    String recordId,
    Map<String, dynamic> data,
    String uid,
  ) async {
    final version = (data['v'] as num?)?.toInt() ?? 0;
    if (data['deleted'] == true) {
      return _db.applyRemoteDelete(
        table,
        recordId,
        version: version,
        accountUid: uid,
      );
    }

    final rowData = data['data'];
    if (rowData is! Map) {
      throw FormatException('Remote $table/$recordId has invalid record data.');
    }
    final row = Map<String, Object?>.from(
      rowData.map((key, value) => MapEntry(key.toString(), value)),
    );
    if (row['id'] != recordId) {
      throw FormatException('Remote $table/$recordId has a mismatched ID.');
    }
    if (table == 'fabric_samples') row.putIfAbsent('photo_path', () => '');
    if (table == 'order_design_images') row.putIfAbsent('path', () => '');
    final localRows = await _db.all(
      table,
      where: 'id = ?',
      whereArgs: [recordId],
      accountUid: uid,
    );
    if (localRows.isNotEmpty && table == 'fabric_samples') {
      row['photo_path'] = localRows.first['photo_path'];
    }
    if (localRows.isNotEmpty && table == 'order_design_images') {
      row['path'] = localRows.first['path'];
    }
    return _db.applyRemoteUpsert(table, row, version, accountUid: uid);
  }

  // ------------------------------------------------------------- pull

  /// Returns the number of remote records applied to the local database.
  Future<int> _pull(String uid) async {
    final prefs = await SharedPreferences.getInstance();
    var totalApplied = 0;

    for (final table in LocalDb.syncTables) {
      final cursorKey = 'sync.cursor.micros.$uid.$table';
      final documentKey = 'sync.cursor.document.$uid.$table';
      final exhaustedKey = 'sync.cursor.exhausted.$uid.$table';
      var cursor = prefs.getInt(cursorKey) ?? 0;
      var cursorDocument = prefs.getString(documentKey);
      var exhausted = prefs.getBool(exhaustedKey) ?? true;
      var applied = 0;

      for (var page = 0; page < _maxPagesPerTable; page++) {
        QuerySnapshot<Map<String, dynamic>> snap;
        try {
          final query = _tableRef(uid, table)
              .where(
                'updatedAt',
                isGreaterThanOrEqualTo: Timestamp.fromDate(
                  DateTime.fromMicrosecondsSinceEpoch(
                    exhausted && cursor > 1000000 ? cursor - 1000000 : cursor,
                    isUtc: true,
                  ),
                ),
              )
              .orderBy('updatedAt')
              .orderBy(FieldPath.documentId)
              .limit(_pageSize);
          final pageStartAfter = !exhausted && cursorDocument != null
              ? [
                  Timestamp.fromDate(
                    DateTime.fromMicrosecondsSinceEpoch(cursor, isUtc: true),
                  ),
                  cursorDocument,
                ]
              : null;
          snap =
              await (pageStartAfter == null
                      ? query
                      : query.startAfter(pageStartAfter))
                  .get();
        } on FirebaseException catch (e) {
          _lastError = '${e.code}: ${e.message}';
          notifyListeners();
          break; // offline / permission — try again next pass
        }
        if (snap.docs.isEmpty) {
          exhausted = true;
          break;
        }

        for (final doc in snap.docs) {
          final data = doc.data();
          final version = (data['v'] as num?)?.toInt() ?? 0;
          final recordId = doc.id;
          final updatedAt = data['updatedAt'];
          if (updatedAt is! Timestamp) {
            throw FormatException(
              'Remote $table/$recordId is missing its updatedAt timestamp.',
            );
          }
          final seen = updatedAt.toDate().microsecondsSinceEpoch;
          final localVersion = await _db.localVersion(
            table,
            recordId,
            accountUid: uid,
          );
          if (localVersion != null && version < localVersion) continue;
          if (await _applyRemoteRecord(table, recordId, data, uid)) {
            applied++;
          }

          // Persist the greatest (updatedAt, document ID) pair seen. A
          // one-second overlap on the next pass catches same-timestamp
          // updates while the document ID tie-breaker paginates large sets.
          if (seen > cursor ||
              (seen == cursor &&
                  (cursorDocument == null ||
                      doc.id.compareTo(cursorDocument) > 0))) {
            cursor = seen;
            cursorDocument = doc.id;
          }
        }
        await prefs.setInt(cursorKey, cursor);
        if (cursorDocument != null) {
          await prefs.setString(documentKey, cursorDocument);
        }
        final last = snap.docs.last;
        final lastTimestamp = last.data()['updatedAt'] as Timestamp;
        exhausted = snap.docs.length < _pageSize;
        if (exhausted) break;

        // Continue after this page even if the durable high-water mark was
        // already further ahead due to an overlapping reread.
        cursor = lastTimestamp.toDate().microsecondsSinceEpoch;
        cursorDocument = last.id;
      }
      await prefs.setBool(exhaustedKey, exhausted);
      if (applied > 0) {
        debugPrint('sync: pulled $applied $table records');
        totalApplied += applied;
      }
    }
    return totalApplied;
  }
}
