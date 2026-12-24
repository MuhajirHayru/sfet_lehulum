import 'package:flutter_test/flutter_test.dart';
import 'package:sfet_lehulum/data/local_db.dart';
import 'package:sfet_lehulum/services/sync_service.dart';

/// Lightweight tests for the sync service lifecycle changes (Phase 4):
/// no Firebase, no SQLite — only the timer state machine.
void main() {
  group('SyncService lifecycle', () {
    test('startPeriodic: false creates no periodic timer', () {
      final sync = SyncService(LocalDb.instance, startPeriodic: false);
      // A periodic timer would keep the test process from exiting with a
      // pending timer.
      expect(sync.pendingCount, 0);
      expect(sync.isRunning, isFalse);
      sync.dispose();
    });

    test('syncNow is a no-op after dispose', () async {
      final sync = SyncService(LocalDb.instance, startPeriodic: false);
      sync.uidProvider = () => 'uid-1';
      sync.dispose();
      await sync.syncNow();
      // Nothing ran: no error, no running state left behind.
      expect(sync.isRunning, isFalse);
      expect(sync.lastError, isEmpty);
    });

    test(
      'background-style service: startPeriodic false + dispose ends cleanly',
      () {
        final sync = SyncService(LocalDb.instance, startPeriodic: false)
          ..uidProvider = () => null;
        sync.dispose();
        expect(sync.pendingCount, 0);
      },
    );
  });
}
