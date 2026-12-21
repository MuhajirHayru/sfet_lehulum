import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sfet_lehulum/data/local_db.dart';
import 'package:sfet_lehulum/main.dart';
import 'package:sfet_lehulum/services/account_provider.dart';
import 'package:sfet_lehulum/state/settings_provider.dart';
import 'package:sfet_lehulum/state/shop_provider.dart';

/// The exact startup bug from v4.0.1: the splash gate read the provider
/// flags WITHOUT listening, so the app never left the splash screen
/// ("rotating without opening"). This test fails on that code and passes
/// once the gate watches the providers.
void main() {
  testWidgets('splash gives way to the real app when loading finishes',
      (tester) async {
    final settings = SettingsProvider();
    final account = AccountProvider();
    final shop = ShopProvider(LocalDb.instance);

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: account),
        ChangeNotifierProvider.value(value: shop),
      ],
      child: AppRoot(settings: settings, account: account, shop: shop),
    ));
    await tester.pump();

    // Splash phase: brand visible, real app (with tagline) not yet.
    expect(find.text('Tailor Management System'), findsNothing);

    // Startup finishes -> providers notify -> the gate must rebuild.
    settings.loaded = true;
    settings.notifyListeners();
    shop.loaded = true;
    shop.notifyListeners();
    // Signed out: the login screen appears (not the splash).
    account.debugSetPhase(AccountPhase.signedOut);
    // Advance the fake clock past the startup timeout timers, then settle.
    await tester.pump(const Duration(seconds: 31));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    // The login screen is now visible (brand title inside the card).
    expect(find.text('sfet_lehulum'), findsOneWidget);
  });
}
