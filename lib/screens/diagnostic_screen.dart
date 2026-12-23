import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/device_id.dart';
import '../data/local_db.dart';
import '../services/account_provider.dart';
import '../services/sync_service.dart';

class DiagnosticScreen extends StatefulWidget {
  const DiagnosticScreen({super.key});

  @override
  State<DiagnosticScreen> createState() => _DiagnosticScreenState();
}

class _DiagnosticScreenState extends State<DiagnosticScreen> {
  bool _checking = false;
  String _firebaseStatus = 'Checking';
  String _firestoreStatus = 'Checking';
  String _databaseStatus = 'Checking';
  String _deviceId = 'Checking';
  bool _databaseReachable = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() => _checking = true);

    final initialized = Firebase.apps.isNotEmpty;
    final emulator = const bool.fromEnvironment('USE_FIREBASE_EMULATORS');
    final host = const String.fromEnvironment(
      'FIREBASE_EMULATOR_HOST',
      defaultValue: '127.0.0.1',
    );
    _firebaseStatus = initialized
        ? 'Initialized${emulator ? ' (emulator: $host)' : ' (configured project)'}'
        : 'Not initialized';

    try {
      await FirebaseFirestore.instance
          .collection('plans')
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 8));
      _firestoreStatus = 'Connected';
    } catch (_) {
      _firestoreStatus = 'Unavailable';
    }

    try {
      await LocalDb.instance.database;
      final stats = await LocalDb.instance.syncStats();
      _databaseReachable = true;
      _databaseStatus =
          'Ready - ${stats['pending']} pending, ${stats['failed']} failed';
    } catch (_) {
      _databaseReachable = false;
      _databaseStatus = 'Unavailable';
    }

    try {
      _deviceId = await DeviceIdentity.id();
    } catch (_) {
      _deviceId = 'Unavailable';
    }

    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    final account = context.watch<AccountProvider>();
    final sync = context.watch<SyncService>();
    final user = FirebaseAuth.instance.currentUser;
    final authStatus = user == null
        ? 'Signed out'
        : 'Signed in (${account.phase.name}${account.offline ? ', offline cache' : ''})';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Development Diagnostics'),
        actions: [
          IconButton(
            onPressed: _checking ? null : _refresh,
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _statusTile('Firebase', _firebaseStatus, true),
          _statusTile('Firestore / backend', _firestoreStatus,
              _firestoreStatus == 'Connected'),
          _statusTile('Authentication', authStatus, user != null),
          _statusTile('Local database', _databaseStatus, _databaseReachable),
          _statusTile('Registered device', _deviceId, _deviceId != 'Unavailable'),
          _statusTile(
            'Sync state',
            sync.isRunning
                ? 'Running'
                : '${sync.pendingCount} pending, ${sync.failedCount} failed',
            !sync.isRunning,
          ),
          _statusTile(
            'Last successful sync',
            sync.lastSuccessAt?.toIso8601String() ?? 'Never',
            sync.lastSuccessAt != null,
          ),
          _statusTile(
            'Last sync error',
            sync.lastError.isEmpty ? 'None' : sync.lastError,
            sync.lastError.isEmpty,
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: sync.isRunning
                ? null
                : () async {
                    await sync.syncNow();
                    await _refresh();
                  },
            icon: sync.isRunning
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
            label: const Text('Synchronize now'),
          ),
        ],
      ),
    );
  }

  Widget _statusTile(String title, String value, bool healthy) {
    return Card(
      child: ListTile(
        leading: Icon(
          healthy ? Icons.check_circle : Icons.error_outline,
          color: healthy ? Colors.green : Colors.red,
        ),
        title: Text(title),
        subtitle: Text(value),
      ),
    );
  }
}
