import 'dart:io';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'data/app_storage.dart';
import 'data/local_db.dart';
import 'firebase_options.dart';
import 'services/account_provider.dart';
import 'services/background_sync.dart';
import 'services/sync_service.dart';
import 'state/settings_provider.dart';
import 'state/shop_provider.dart';
import 'util/app_brand.dart';
import 'util/brand_colors.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Log uncaught errors to the permanent storage folder so crashes can be
  // diagnosed from the file manager.
  FlutterError.onError = (details) {
    _logCrash(details.exceptionAsString(), details.stack?.toString() ?? '');
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    _logCrash(error.toString(), stack.toString());
    return true;
  };

  final settings = SettingsProvider();
  final localDb = LocalDb.instance;
  final shop = ShopProvider(localDb);
  final account = AccountProvider();
  final sync = SyncService(localDb);
  account.onAuthenticated = (uid) async {
    await localDb.activateAccount(uid);
    await shop.loadAll(notifySync: false);
  };
  sync.uidProvider = () =>
      account.phase == AccountPhase.allowed ? account.firebaseUid : null;
  sync.onBackgroundSyncRequested = BackgroundSync.enqueue;
  sync.onRemoteApplied = () => shop.loadAll(notifySync: false);
  shop.syncService = sync;
  // Kick a sync whenever the account becomes usable (login, unlock,
  // renewal) — push drains the queue, pull fetches remote changes.
  account.addListener(() {
    if (account.phase == AccountPhase.allowed) {
      unawaited(sync.syncNow());
      unawaited(BackgroundSync.enqueue());
    }
  });

  // Render the branded splash IMMEDIATELY - never a black screen - then
  // run startup (Firebase, permissions, database, data load) in the
  // background.
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: shop),
        ChangeNotifierProvider.value(value: account),
        ChangeNotifierProvider.value(value: sync),
      ],
      child: AppRoot(settings: settings, account: account, shop: shop),
    ),
  );
}

Future<void> _startup(
  SettingsProvider settings,
  ShopProvider shop,
  AccountProvider account,
) async {
  // Firebase first: everything account-related depends on it.
  try {
    // USE_FIREBASE_EMULATORS=true is passed only by the local test flow;
    // release builds talk to the real project.
    const useEmulators = bool.fromEnvironment('USE_FIREBASE_EMULATORS');
    const emulatorHost = String.fromEnvironment(
      'FIREBASE_EMULATOR_HOST',
      defaultValue: '127.0.0.1',
    );
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    if (useEmulators && !kIsWeb) {
      FirebaseAuth.instance.useAuthEmulator(emulatorHost, 9099);
      FirebaseFirestore.instance.useFirestoreEmulator(emulatorHost, 8080);
    }
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(
        BackgroundSync.initialize().catchError((Object error) {
          _logCrash('background sync init: $error', '');
        }),
      );
    }
  } catch (e) {
    _logCrash('firebase init: $e', '');
    // Without Firebase the app cannot sign in; the login screen will show
    // the error when the user tries.
  }

  // Permissions must NEVER block startup: request in the background with
  // a timeout; if the user grants later, data migrates on next launch.
  unawaited(
    AppStorage.ensurePermissions().timeout(
      const Duration(seconds: 10),
      onTimeout: () {},
    ),
  );

  try {
    await settings.load().timeout(const Duration(seconds: 15));
    await account.load().timeout(const Duration(seconds: 20));
    await shop.loadAll(notifySync: false).timeout(const Duration(seconds: 30));
  } catch (e) {
    _logCrash('startup: $e', '');
    // Force the app open even if a step failed or timed out - the
    // providers notify and the UI shows whatever loaded.
    settings.markLoaded();
    account.markStartupFailed();
    shop.markLoaded();
  }
}

Future<void> _logCrash(String message, String stack) async {
  try {
    final dir = await AppStorage.base();
    final file = File('${dir.path}${Platform.pathSeparator}crash_log.txt');
    await file.writeAsString(
      '${DateTime.now().toIso8601String()}\n$message\n$stack\n\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {
    // Never crash while logging.
  }
}

/// Shows the brand splash until startup finished, then the real app.
class AppRoot extends StatelessWidget {
  const AppRoot({
    super.key,
    required this.settings,
    required this.account,
    required this.shop,
  });

  final SettingsProvider settings;
  final AccountProvider account;
  final ShopProvider shop;

  @override
  Widget build(BuildContext context) {
    // Watch (not just read) so this widget rebuilds when loading finishes.
    final ready =
        context.watch<SettingsProvider>().loaded &&
        context.watch<ShopProvider>().loaded &&
        context.watch<AccountProvider>().phase != AccountPhase.loading;
    if (!ready) {
      return const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: _SplashScreen(),
      );
    }
    return const SfetLehulumApp();
  }
}

class _SplashScreen extends StatefulWidget {
  const _SplashScreen();

  @override
  State<_SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<_SplashScreen> {
  bool _started = false;

  @override
  void initState() {
    super.initState();
    // Kick off startup after the first frame is on screen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_started) return;
      _started = true;
      _runStartup();
    });
  }

  Future<void> _runStartup() async {
    final settings = context.read<SettingsProvider>();
    final account = context.read<AccountProvider>();
    final shop = context.read<ShopProvider>();
    await _startup(settings, shop, account);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: BrandColors.purpleDark,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.content_cut, color: BrandColors.gold, size: 44),
            const SizedBox(height: 8),
            const Text(
              AppBrand.name,
              style: TextStyle(
                color: BrandColors.gold,
                fontSize: 26,
                fontWeight: FontWeight.w800,
                letterSpacing: 2,
              ),
            ),
            const SizedBox(height: 24),
            const CircularProgressIndicator(color: BrandColors.gold),
          ],
        ),
      ),
    );
  }
}
