import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sfet_lehulum/l10n/app_localizations.dart';
import 'package:sfet_lehulum/screens/locked_screen.dart';
import 'package:sfet_lehulum/screens/login_screen.dart';
import 'package:sfet_lehulum/services/account_provider.dart';

MaterialApp _app(Widget home) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    );

void main() {
  testWidgets('login screen shows sign-in and switches to sign-up',
      (tester) async {
    final account = AccountProvider()
      ..debugSetPhase(AccountPhase.signedOut)
      ..debugSetProfile(biometricAvailable: false);
    await tester.pumpWidget(ChangeNotifierProvider<AccountProvider>.value(
      value: account,
      child: _app(const LoginScreen()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Login to continue'), findsOneWidget);
    expect(find.byType(TextFormField), findsNWidgets(2)); // phone + password

    await tester.tap(find.text('No account yet? Sign up'));
    await tester.pumpAndSettle();

    // Sign-up mode: name, phone, address, password, confirm.
    expect(find.byType(TextFormField), findsNWidgets(5));
    expect(find.textContaining('14-day free trial'), findsOneWidget);
  });

  testWidgets('sign-up validation blocks empty fields', (tester) async {
    final account = AccountProvider()
      ..debugSetPhase(AccountPhase.signedOut)
      ..debugSetProfile(biometricAvailable: false);
    await tester.pumpWidget(ChangeNotifierProvider<AccountProvider>.value(
      value: account,
      child: _app(const LoginScreen()),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No account yet? Sign up'));
    await tester.pumpAndSettle();

    await tester.enterText(
        find.widgetWithText(TextFormField, 'Full name').first, '');
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone').first, '');
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Sign up'));
    await tester.tap(find.widgetWithText(FilledButton, 'Sign up'));
    await tester.pumpAndSettle();

    // Validation messages (any) must be visible; no navigation happened.
    expect(find.text('Please enter a name'), findsOneWidget);
    expect(find.text('Create account'), findsOneWidget);
  });

  testWidgets('locked screen shows the trial-expired guidance',
      (tester) async {
    final account = AccountProvider()
      ..debugSetPhase(AccountPhase.locked, reason: LockReason.trialExpired)
      ..debugSetProfile(fullName: 'Test User');
    await tester.pumpWidget(ChangeNotifierProvider<AccountProvider>.value(
      value: account,
      child: _app(const LockedScreen()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Trial finished'), findsOneWidget);
    expect(
      find.textContaining('14-day free trial has ended'),
      findsOneWidget,
    );
    expect(find.text('Check again'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
  });

  testWidgets('locked screen shows the blocked state', (tester) async {
    final account = AccountProvider()
      ..debugSetPhase(AccountPhase.locked, reason: LockReason.blocked);
    await tester.pumpWidget(ChangeNotifierProvider<AccountProvider>.value(
      value: account,
      child: _app(const LockedScreen()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Account blocked'), findsOneWidget);
    expect(find.textContaining('blocked. Contact the admin'), findsOneWidget);
  });

  testWidgets('locked screen shows device-pending guidance', (tester) async {
    final account = AccountProvider()
      ..debugSetPhase(AccountPhase.locked, reason: LockReason.devicePending);
    await tester.pumpWidget(ChangeNotifierProvider<AccountProvider>.value(
      value: account,
      child: _app(const LockedScreen()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Device change pending'), findsOneWidget);
    expect(find.textContaining('approve this device'), findsOneWidget);
  });
}
