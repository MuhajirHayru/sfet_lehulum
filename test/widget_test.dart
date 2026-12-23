import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sfet_lehulum/l10n/app_localizations.dart';
import 'package:sfet_lehulum/screens/settings_screen.dart';
import 'package:sfet_lehulum/services/account_provider.dart';
import 'package:sfet_lehulum/state/settings_provider.dart';
import 'package:sfet_lehulum/state/shop_provider.dart';
import 'package:sfet_lehulum/data/local_db.dart';

void main() {
  testWidgets('settings screen renders account and language sections',
      (tester) async {
    final account = AccountProvider()
      ..debugSetPhase(AccountPhase.allowed)
      ..debugSetProfile(
        fullName: 'Test User',
        phone: '251911234567',
        address: 'Addis Ababa',
      );
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ChangeNotifierProvider.value(value: account),
        // The DB is only opened when loading data, never while building.
        ChangeNotifierProvider(create: (_) => ShopProvider(LocalDb.instance)),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SettingsScreen(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Account'), findsOneWidget);
    expect(find.text('Test User'), findsOneWidget);
    expect(find.text('+251 91 123 4567'), findsOneWidget);

    // The list is long; scroll the language options into view.
    await tester.scrollUntilVisible(
      find.text('አማርኛ'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Language'), findsOneWidget);
    expect(find.text('አማርኛ'), findsOneWidget);
  });
}
