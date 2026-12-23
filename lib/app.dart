import 'package:flutter/material.dart';
import 'package:sfet_lehulum/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

import 'screens/change_password_screen.dart';
import 'screens/locked_screen.dart';
import 'screens/login_screen.dart';
import 'screens/root_shell.dart';
import 'services/account_provider.dart';
import 'state/settings_provider.dart';
import 'util/brand_colors.dart';

class SfetLehulumApp extends StatelessWidget {
  const SfetLehulumApp({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final account = context.watch<AccountProvider>();
    return MaterialApp(
      title: 'sfet_lehulum',
      onGenerateTitle: (context) => AppLocalizations.of(context)!.appTitle,
      debugShowCheckedModeBanner: false,
      // Purple + gold fashion palette.
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: BrandColors.purple,
          primary: BrandColors.purple,
          secondary: BrandColors.gold,
          surface: Colors.white,
        ),
        scaffoldBackgroundColor: BrandColors.background,
        appBarTheme: const AppBarTheme(
          backgroundColor: BrandColors.purple,
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          surfaceTintColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: BrandColors.cardBorder),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: BrandColors.cardBorder),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: BrandColors.cardBorder),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: BrandColors.purple,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        floatingActionButtonTheme: const FloatingActionButtonThemeData(
          backgroundColor: BrandColors.purple,
          foregroundColor: Colors.white,
        ),
        navigationBarTheme: const NavigationBarThemeData(
          backgroundColor: Colors.white,
          indicatorColor: Color(0xFFE7DBF5),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: Colors.white,
          selectedColor: BrandColors.purple,
          checkmarkColor: Colors.white,
          labelStyle: const TextStyle(color: BrandColors.ink),
          secondaryLabelStyle: const TextStyle(color: Colors.white),
          side: const BorderSide(color: BrandColors.cardBorder),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      locale: settings.locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      // The account gate decides what the user sees.
      home: switch (account.phase) {
        AccountPhase.signedOut => const LoginScreen(),
        AccountPhase.locked => const LockedScreen(),
        // Admin reset the password: force a new one before the app opens.
        _ when account.mustChangePassword =>
          const ChangePasswordScreen(forced: true),
        _ => const RootShell(),
      },
    );
  }
}
