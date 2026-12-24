import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import '../data/local_db.dart';
import '../firebase_options.dart';
import 'sync_service.dart';

const _syncTaskName = 'sfet-shop-data-sync';
const _periodicSyncName = 'sfet-shop-data-sync-periodic';
const _oneOffSyncName = 'sfet-shop-data-sync-now';

class BackgroundSync {
  static Future<void> initialize() async {
    if (!Platform.isAndroid) return;
    await Workmanager().initialize(backgroundSyncDispatcher);
    await Workmanager().registerPeriodicTask(
      _periodicSyncName,
      _syncTaskName,
      frequency: const Duration(minutes: 15),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.connected),
    );
  }

  static Future<void> enqueue() {
    return Workmanager().registerOneOffTask(
      _oneOffSyncName,
      _syncTaskName,
      existingWorkPolicy: ExistingWorkPolicy.replace,
      constraints: Constraints(networkType: NetworkType.connected),
    );
  }
}

@pragma('vm:entry-point')
void backgroundSyncDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    if (taskName != _syncTaskName) return true;
    try {
      WidgetsFlutterBinding.ensureInitialized();
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
      final auth = FirebaseAuth.instance;
      if (auth.currentUser == null) return true;

      await LocalDb.instance.activateAccount(auth.currentUser!.uid);
      final sync = SyncService(LocalDb.instance, startPeriodic: false)
        ..uidProvider = () => auth.currentUser?.uid;
      try {
        await sync.syncNow().timeout(const Duration(minutes: 8));
        await sync.refreshDiagnostics();
        return sync.pendingCount == 0 && sync.lastError.isEmpty;
      } finally {
        // Release the debounce/retry timers so the background isolate can exit.
        sync.dispose();
      }
    } catch (error, stack) {
      debugPrint('Background shop sync failed: $error\n$stack');
      return false;
    }
  });
}
