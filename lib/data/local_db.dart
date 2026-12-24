import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../util/app_brand.dart';
import 'app_storage.dart';

/// Offline-first storage: legacy data remains in its existing SQLite file,
/// while authenticated shop data is stored in a private per-account file.
/// v2 adds the extended schema: customer profiles, garment
/// categories + JSON measurement snapshots, order items, staff and status
/// history. v3 adds the fabric sample catalog (camera photos) and the
/// order -> sample link. v6 adds sync metadata; v7 includes every database
/// record table in sync. Existing data is migrated in place, never deleted.
class LocalDb {
  LocalDb._();
  static final LocalDb instance = LocalDb._();

  Database? _database;
  final Map<String, Database> _accountDatabases = {};
  String? _activeAccountUid;

  Future<Database> get database async {
    final uid = _activeAccountUid;
    if (uid != null) return _accountDatabase(uid);
    if (_database != null) return _database!;
    final dbPath = await AppStorage.databasePath();
    await _migrateLegacyDatabase(dbPath);
    _database = await _openDatabase(dbPath);
    return _database!;
  }

  Future<void> activateAccount(String uid) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(uid)) {
      throw ArgumentError.value(uid, 'uid', 'Invalid Firebase UID.');
    }
    if (_activeAccountUid == uid) {
      await _accountDatabase(uid);
      return;
    }

    // Flush the legacy, unscoped database before it is copied for the first
    // authenticated account on this installation.
    await _database?.close();
    _database = null;
    _activeAccountUid = uid;
    await _accountDatabase(uid);
  }

  Future<Database> _accountDatabase(String uid) async {
    final cached = _accountDatabases[uid];
    if (cached != null) return cached;

    final path = await AppStorage.accountDatabasePath(uid);
    final marker = File(p.join(p.dirname(path), '.legacy-database-owner'));
    var needsBackfill = false;
    if (!await marker.exists()) {
      final accountFile = File(path);
      if (await accountFile.exists()) {
        needsBackfill = true;
      } else {
        final legacyPath = await AppStorage.databasePath();
        await _migrateLegacyDatabase(legacyPath);
        final legacy = File(legacyPath);
        if (await legacy.exists()) {
          await legacy.copy(path);
          needsBackfill = true;
        }
      }
    }

    final db = await _openDatabase(path);
    _accountDatabases[uid] = db;
    if (needsBackfill) await _backfillExistingRecords(db);
    if (!await marker.exists()) {
      await marker.writeAsString(uid, flush: true);
    }
    return db;
  }

  Future<Database> _openDatabase(String dbPath) async {
    return openDatabase(
      dbPath,
      version: 7,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  Future<Database> _databaseFor(String? accountUid) {
    return accountUid == null ? database : _accountDatabase(accountUid);
  }

  Future<void> _backfillExistingRecords(Database db) async {
    await db.transaction((txn) async {
      for (final table in syncTables) {
        final rows = await txn.query(table, columns: ['id']);
        for (final row in rows) {
          final id = row['id'] as String? ?? '';
          if (id.isNotEmpty) {
            await _enqueueTxn(txn, table, id, 'upsert');
          }
        }
      }
    });
  }

  /// On the first run with permanent storage, copies the previous
  /// database file (private app storage or a public folder used by an
  /// earlier release) to the new location so no existing data
  /// (customers, orders, measurements, payments) is lost.
  Future<void> _migrateLegacyDatabase(String newPath) async {
    // Pick the NEWEST database across the permanent folder, the old
    // public folder and private storage, so no data is lost or rolled
    // back by an update.
    final candidates = <File>[
      File(newPath),
      File(await AppStorage.databasePath()),
    ];
    try {
      for (final path in await AppStorage.legacyDatabasePaths()) {
        candidates.add(File(path));
      }
    } catch (_) {}
    File? newest;
    DateTime newestTime = DateTime.fromMillisecondsSinceEpoch(0);
    for (final candidate in candidates) {
      try {
        if (await candidate.exists()) {
          final modified = await candidate.lastModified();
          if (modified.isAfter(newestTime)) {
            newestTime = modified;
            newest = candidate;
          }
        }
      } catch (_) {}
    }
    try {
      final legacyTailor = File(
        p.join(await getDatabasesPath(), 'tailor_shop.db'),
      );
      if (await legacyTailor.exists()) {
        final modified = await legacyTailor.lastModified();
        if (modified.isAfter(newestTime)) {
          newestTime = modified;
          newest = legacyTailor;
        }
      }
    } catch (_) {}
    if (newest != null && newest.path != newPath) {
      try {
        await newest.copy(newPath);
      } catch (_) {
        // openDatabase creates a fresh file if the copy fails.
      }
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE customers(
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        phone TEXT NOT NULL DEFAULT '',
        notes TEXT NOT NULL DEFAULT '',
        gender TEXT NOT NULL DEFAULT '',
        alt_phone TEXT NOT NULL DEFAULT '',
        address TEXT NOT NULL DEFAULT '',
        region TEXT NOT NULL DEFAULT '',
        city TEXT NOT NULL DEFAULT '',
        sub_city TEXT NOT NULL DEFAULT '',
        kebele TEXT NOT NULL DEFAULT '',
        customer_type TEXT NOT NULL DEFAULT '',
        registered_by TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE measurements(
        id TEXT PRIMARY KEY,
        customer_id TEXT NOT NULL,
        date_taken TEXT NOT NULL,
        category TEXT NOT NULL DEFAULT 'general',
        fields_json TEXT NOT NULL DEFAULT '{}',
        neck REAL, chest REAL, waist REAL, hip REAL,
        shoulder REAL, sleeve REAL, bicep REAL, wrist REAL,
        thigh REAL, knee REAL, trouser_length REAL, bottom_width REAL,
        notes TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE orders(
        id TEXT PRIMARY KEY,
        customer_id TEXT NOT NULL,
        style TEXT NOT NULL,
        fabric TEXT NOT NULL DEFAULT '',
        total_price REAL NOT NULL,
        delivery_date TEXT,
        status TEXT NOT NULL DEFAULT 'new_order',
        notes TEXT NOT NULL DEFAULT '',
        order_no TEXT NOT NULL DEFAULT '',
        category TEXT NOT NULL DEFAULT 'general',
        assigned_to TEXT NOT NULL DEFAULT '',
        fabric_sample_id TEXT NOT NULL DEFAULT '',
        fabric_color TEXT NOT NULL DEFAULT '',
        fabric_pattern TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE fabric_samples(
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        fabric_type TEXT NOT NULL DEFAULT '',
        color TEXT NOT NULL DEFAULT '',
        pattern TEXT NOT NULL DEFAULT '',
        photo_path TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE order_design_images(
        id TEXT PRIMARY KEY,
        order_id TEXT NOT NULL,
        group_key TEXT NOT NULL,
        view_type TEXT NOT NULL DEFAULT 'front',
        path TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE order_items(
        id TEXT PRIMARY KEY,
        order_id TEXT NOT NULL,
        garment_key TEXT NOT NULL,
        quantity INTEGER NOT NULL DEFAULT 1,
        measurement_json TEXT NOT NULL DEFAULT '{}',
        style_json TEXT NOT NULL DEFAULT '{}',
        measurement_id TEXT NOT NULL DEFAULT '',
        notes TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE staff(
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        phone TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE order_status_history(
        id TEXT PRIMARY KEY,
        order_id TEXT NOT NULL,
        status TEXT NOT NULL,
        changed_at TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT ''
      )
    ''');
    await db.execute('''
      CREATE TABLE payments(
        id TEXT PRIMARY KEY,
        order_id TEXT NOT NULL,
        amount REAL NOT NULL,
        paid_at TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL
      )
    ''');
    await _createSyncSchema(db);
    await _createIndexes(db);
  }

  /// v6: cloud sync. Every synced table gets an `updated_ms` version
  /// column (last local write, epoch ms — the conflict-resolution clock)
  /// and a `sync_queue` table that records pending pushes. Rows written
  /// by the sync pull carry their remote version so they never echo
  /// back into the queue.
  Future<void> _createSyncSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_queue(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        table_name TEXT NOT NULL,
        record_id TEXT NOT NULL,
        op TEXT NOT NULL,
        created_at TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        last_error TEXT NOT NULL DEFAULT '',
        synced INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_sync_queue_pending '
      'ON sync_queue(synced, id)',
    );
    for (final table in syncTables) {
      final columns = await db.rawQuery('PRAGMA table_info($table)');
      final hasUpdatedMs = columns.any(
        (column) => column['name'] == 'updated_ms',
      );
      if (!hasUpdatedMs) {
        await db.execute(
          'ALTER TABLE $table ADD COLUMN updated_ms INTEGER NOT NULL DEFAULT 0',
        );
      }
      // Existing records are queued when a legacy database is first
      // assigned to an authenticated account.
    }
  }

  /// Database records mirrored to Firestore. Image paths are stripped from
  /// remote payloads because file-system paths are device-specific.
  static const syncTables = [
    'customers',
    'measurements',
    'orders',
    'order_items',
    'fabric_samples',
    'order_design_images',
    'payments',
    'staff',
    'order_status_history',
  ];

  Future<void> _createIndexes(Database db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_measurements_customer ON measurements(customer_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_orders_customer ON orders(customer_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_payments_order ON payments(order_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_order ON order_items(order_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_history_order ON order_status_history(order_id)',
    );
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute(
        "ALTER TABLE customers ADD COLUMN gender TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE customers ADD COLUMN alt_phone TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE customers ADD COLUMN address TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE customers ADD COLUMN region TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE customers ADD COLUMN city TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE customers ADD COLUMN sub_city TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE customers ADD COLUMN kebele TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE customers ADD COLUMN customer_type TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE customers ADD COLUMN registered_by TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE measurements ADD COLUMN category TEXT NOT NULL DEFAULT 'general'",
      );
      await db.execute(
        "ALTER TABLE measurements ADD COLUMN fields_json TEXT NOT NULL DEFAULT '{}'",
      );
      await db.execute(
        "ALTER TABLE orders ADD COLUMN order_no TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE orders ADD COLUMN category TEXT NOT NULL DEFAULT 'general'",
      );
      await db.execute(
        "ALTER TABLE orders ADD COLUMN assigned_to TEXT NOT NULL DEFAULT ''",
      );
      await db.execute('''
        CREATE TABLE IF NOT EXISTS order_items(
          id TEXT PRIMARY KEY,
          order_id TEXT NOT NULL,
          garment_key TEXT NOT NULL,
          quantity INTEGER NOT NULL DEFAULT 1,
          measurement_json TEXT NOT NULL DEFAULT '{}',
          style_json TEXT NOT NULL DEFAULT '{}',
          measurement_id TEXT NOT NULL DEFAULT '',
          notes TEXT NOT NULL DEFAULT '',
          updated_at TEXT NOT NULL,
          created_at TEXT NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS staff(
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          phone TEXT NOT NULL DEFAULT '',
          created_at TEXT NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS order_status_history(
          id TEXT PRIMARY KEY,
          order_id TEXT NOT NULL,
          status TEXT NOT NULL,
          changed_at TEXT NOT NULL,
          note TEXT NOT NULL DEFAULT ''
        )
      ''');
      await _createIndexes(db);
      // Map legacy v1 statuses onto the new pipeline.
      await db.execute('''
        UPDATE orders SET status = CASE status
          WHEN 'pending' THEN 'new_order'
          WHEN 'fitting' THEN 'ready_for_fitting'
          WHEN 'sewing' THEN 'sewing_in_progress'
          WHEN 'finished' THEN 'completed'
          WHEN 'collected' THEN 'delivered'
          ELSE status END
      ''');
      await db.execute(
        "UPDATE orders SET order_no = '${AppBrand.orderNumberPrefix}' || printf('%06d', rowid) "
        "WHERE order_no = ''",
      );
      await db.execute(
        "INSERT INTO staff(id, name, phone, created_at) "
        "SELECT lower(hex(randomblob(16))), 'Staff', '', datetime('now') "
        "WHERE NOT EXISTS (SELECT 1 FROM staff)",
      );
    }
    if (oldVersion < 3) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS fabric_samples(
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          fabric_type TEXT NOT NULL DEFAULT '',
          color TEXT NOT NULL DEFAULT '',
          pattern TEXT NOT NULL DEFAULT '',
          photo_path TEXT NOT NULL,
          created_at TEXT NOT NULL
        )
      ''');
      await db.execute(
        "ALTER TABLE orders ADD COLUMN fabric_sample_id TEXT NOT NULL DEFAULT ''",
      );
    }
    if (oldVersion < 5) {
      await db.execute(
        "ALTER TABLE order_design_images ADD COLUMN view_type TEXT NOT NULL DEFAULT 'front'",
      );
    }
    if (oldVersion < 4) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS order_design_images(
          id TEXT PRIMARY KEY,
          order_id TEXT NOT NULL,
          group_key TEXT NOT NULL,
          path TEXT NOT NULL,
          description TEXT NOT NULL DEFAULT '',
          created_at TEXT NOT NULL
        )
      ''');
      await db.execute(
        "ALTER TABLE orders ADD COLUMN fabric_color TEXT NOT NULL DEFAULT ''",
      );
      await db.execute(
        "ALTER TABLE orders ADD COLUMN fabric_pattern TEXT NOT NULL DEFAULT ''",
      );
    }
    if (oldVersion < 7) {
      await _createSyncSchema(db);
    }
  }

  /// Upserts a row and enqueues it for cloud sync. [updated_ms] is the
  /// local version clock used for conflict resolution; callers never set
  /// it (the sync pull uses [applyRemoteUpsert] instead).
  Future<void> upsert(String table, Map<String, Object?> row) async {
    final db = await database;
    final copy = Map<String, Object?>.from(row);
    final synced = syncTables.contains(table);
    if (synced) {
      copy['updated_ms'] = DateTime.now().microsecondsSinceEpoch;
    }
    await db.transaction((txn) async {
      await txn.insert(
        table,
        copy,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      if (synced) {
        await _enqueueTxn(txn, table, copy['id'] as String? ?? '', 'upsert');
      }
    });
  }

  /// Writes a row pulled from Firestore WITHOUT enqueueing it — the
  /// remote version becomes the local version so the next push sees no
  /// pending change.
  Future<bool> applyRemoteUpsert(
    String table,
    Map<String, Object?> row,
    int version, {
    String? accountUid,
  }) async {
    final db = await _databaseFor(accountUid);
    final copy = Map<String, Object?>.from(row);
    copy['updated_ms'] = version;
    final recordId = copy['id'] as String? ?? '';
    if (recordId.isEmpty || !syncTables.contains(table)) return false;
    return db.transaction((txn) async {
      final existing = await txn.query(
        table,
        columns: ['updated_ms'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      final localVersion = existing.isEmpty
          ? null
          : (existing.first['updated_ms'] as int?) ?? 0;
      final pending = await txn.query(
        'sync_queue',
        columns: ['id'],
        where: 'table_name = ? AND record_id = ? AND synced = 0',
        whereArgs: [table, recordId],
        limit: 1,
      );
      if (localVersion != null &&
          (version < localVersion ||
              (version == localVersion && pending.isEmpty))) {
        return false;
      }
      await txn.insert(
        table,
        copy,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.delete(
        'sync_queue',
        where: 'table_name = ? AND record_id = ? AND synced = 0',
        whereArgs: [table, recordId],
      );
      return true;
    });
  }

  /// Deletes a row pulled from Firestore without enqueueing.
  Future<bool> applyRemoteDelete(
    String table,
    String id, {
    int version = 0,
    String? accountUid,
  }) async {
    if (id.isEmpty || !syncTables.contains(table)) return false;
    final db = await _databaseFor(accountUid);
    return db.transaction((txn) async {
      final existing = await txn.query(
        table,
        columns: ['updated_ms'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      final localVersion = existing.isEmpty
          ? null
          : (existing.first['updated_ms'] as int?) ?? 0;
      final pending = await txn.query(
        'sync_queue',
        columns: ['id'],
        where: 'table_name = ? AND record_id = ? AND synced = 0',
        whereArgs: [table, id],
        limit: 1,
      );
      if (localVersion != null &&
          (version < localVersion ||
              (version == localVersion && pending.isEmpty))) {
        return false;
      }
      await txn.delete(table, where: 'id = ?', whereArgs: [id]);
      await txn.delete(
        'sync_queue',
        where: 'table_name = ? AND record_id = ? AND synced = 0',
        whereArgs: [table, id],
      );
      return existing.isNotEmpty;
    });
  }

  // ------------------------------------------------------- sync queue

  Future<void> _enqueueTxn(
    Transaction txn,
    String table,
    String recordId,
    String op,
  ) async {
    if (recordId.isEmpty || !syncTables.contains(table)) return;
    // Collapse repeated changes to the same record into one pending op:
    // an upsert after a delete resurrects, a delete after an upsert wins.
    await txn.delete(
      'sync_queue',
      where: 'table_name = ? AND record_id = ? AND synced = 0',
      whereArgs: [table, recordId],
    );
    await txn.insert('sync_queue', {
      'table_name': table,
      'record_id': recordId,
      'op': op,
      'created_at': DateTime.now().toIso8601String(),
      'attempts': 0,
      'last_error': '',
      'synced': 0,
    });
  }

  /// Pending queue entries, oldest first.
  Future<List<Map<String, Object?>>> pendingSync({
    int limit = 200,
    String? accountUid,
  }) async {
    final db = await _databaseFor(accountUid);
    return db.query(
      'sync_queue',
      where: 'synced = 0',
      orderBy: 'id ASC',
      limit: limit,
    );
  }

  Future<Map<String, int>> syncStats({String? accountUid}) async {
    final db = await _databaseFor(accountUid);
    final pending = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM sync_queue WHERE synced = 0',
    );
    final failed = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM sync_queue '
      'WHERE synced = 0 AND attempts > 0',
    );
    return {
      'pending': (pending.first['c'] as num?)?.toInt() ?? 0,
      'failed': (failed.first['c'] as num?)?.toInt() ?? 0,
    };
  }

  /// Removes queue entries after a successful push.
  Future<void> markSynced(List<int> queueIds, {String? accountUid}) async {
    if (queueIds.isEmpty) return;
    final db = await _databaseFor(accountUid);
    final marks = List.filled(queueIds.length, '?').join(',');
    await db.delete('sync_queue', where: 'id IN ($marks)', whereArgs: queueIds);
  }

  /// Records a failed push attempt (kept for retry with backoff info).
  Future<void> markSyncFailed(
    int queueId,
    String error, {
    String? accountUid,
  }) async {
    final db = await _databaseFor(accountUid);
    await db.rawUpdate(
      'UPDATE sync_queue SET attempts = attempts + 1, last_error = ? WHERE id = ?',
      [error, queueId],
    );
  }

  /// Local version stamp of a row (0 when unknown).
  Future<int?> localVersion(
    String table,
    String id, {
    String? accountUid,
  }) async {
    final db = await _databaseFor(accountUid);
    final rows = await db.query(
      table,
      columns: ['updated_ms'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return (rows.first['updated_ms'] as int?) ?? 0;
  }

  Future<List<Map<String, Object?>>> all(
    String table, {
    String? orderBy,
    String? where,
    List<Object?>? whereArgs,
    String? accountUid,
  }) async {
    final db = await _databaseFor(accountUid);
    return db.query(
      table,
      orderBy: orderBy,
      where: where,
      whereArgs: whereArgs,
    );
  }

  Future<int> count(String table) async {
    final db = await database;
    final rows = await db.query(table, columns: ['COUNT(*) AS c']);
    return (rows.first['c'] as int?) ?? 0;
  }

  /// Deletes a customer plus every measurement, order, item, payment and
  /// history entry that belongs to them, in one transaction. Every removed
  /// record is queued for cloud deletion.
  Future<void> deleteCustomerCascade(String customerId) async {
    final db = await database;
    await db.transaction((txn) async {
      final orderIds = (await txn.query(
        'orders',
        columns: ['id'],
        where: 'customer_id = ?',
        whereArgs: [customerId],
      )).map((r) => r['id'] as String).toList();
      final tombstones = <(String, String)>[];
      if (orderIds.isNotEmpty) {
        final marks = List.filled(orderIds.length, '?').join(',');
        final args = orderIds.toList();
        for (final table in [
          'payments',
          'order_items',
          'order_status_history',
        ]) {
          final ids = (await txn.query(
            table,
            columns: ['id'],
            where: 'order_id IN ($marks)',
            whereArgs: args,
          )).map((r) => r['id'] as String).toList();
          for (final id in ids) {
            tombstones.add((table, id));
          }
          await txn.delete(
            table,
            where: 'order_id IN ($marks)',
            whereArgs: args,
          );
        }
      }
      final measurementIds = (await txn.query(
        'measurements',
        columns: ['id'],
        where: 'customer_id = ?',
        whereArgs: [customerId],
      )).map((r) => r['id'] as String).toList();
      for (final id in measurementIds) {
        tombstones.add(('measurements', id));
      }
      await txn.delete(
        'measurements',
        where: 'customer_id = ?',
        whereArgs: [customerId],
      );
      for (final id in orderIds) {
        tombstones.add(('orders', id));
      }
      await txn.delete(
        'orders',
        where: 'customer_id = ?',
        whereArgs: [customerId],
      );
      tombstones.add(('customers', customerId));
      await txn.delete('customers', where: 'id = ?', whereArgs: [customerId]);
      for (final (table, id) in tombstones) {
        await _enqueueTxn(txn, table, id, 'delete');
      }
    });
  }

  Future<void> deleteOrderCascade(String orderId) async {
    final db = await database;
    await db.transaction((txn) async {
      final tombstones = <(String, String)>[];
      for (final table in ['payments', 'order_items', 'order_status_history']) {
        final ids = (await txn.query(
          table,
          columns: ['id'],
          where: 'order_id = ?',
          whereArgs: [orderId],
        )).map((r) => r['id'] as String).toList();
        for (final id in ids) {
          tombstones.add((table, id));
        }
        await txn.delete(table, where: 'order_id = ?', whereArgs: [orderId]);
      }
      tombstones.add(('orders', orderId));
      await txn.delete('orders', where: 'id = ?', whereArgs: [orderId]);
      for (final (table, id) in tombstones) {
        await _enqueueTxn(txn, table, id, 'delete');
      }
    });
  }

  Future<void> delete(String table, String id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(table, where: 'id = ?', whereArgs: [id]);
      if (syncTables.contains(table)) {
        await _enqueueTxn(txn, table, id, 'delete');
      }
    });
  }
}
