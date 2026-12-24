import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sfet_lehulum/l10n/app_localizations.dart';

import '../services/account_provider.dart';
import '../util/brand_colors.dart';

/// Shown when a signed-in user may not use the app: expired trial,
/// blocked, revoked, device pending approval or device in use. Each state
/// tells the user exactly what to do (contact the admin).
class LockedScreen extends StatelessWidget {
  const LockedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final account = context.watch<AccountProvider>();
    final reason = account.lockReason ?? LockReason.unknown;

    final (icon, color, title, body) = switch (reason) {
      LockReason.trialExpired => (
        Icons.hourglass_bottom,
        BrandColors.warning,
        l10n.trialExpiredTitle,
        l10n.trialExpiredBody,
      ),
      LockReason.blocked => (
        Icons.block,
        BrandColors.error,
        l10n.blockedTitle,
        l10n.blockedMsg,
      ),
      LockReason.revoked => (
        Icons.remove_circle_outline,
        BrandColors.error,
        l10n.blockedTitle,
        l10n.revokedBody,
      ),
      LockReason.devicePending => (
        Icons.devices_other,
        BrandColors.warning,
        l10n.devicePendingTitle,
        l10n.devicePendingBody,
      ),
      LockReason.deviceInUse => (
        Icons.phonelink_lock,
        BrandColors.error,
        l10n.deviceInUseTitle,
        l10n.deviceInUseMsg,
      ),
      LockReason.biometricRequired => (
        Icons.fingerprint,
        BrandColors.purple,
        l10n.biometricLogin,
        l10n.biometricDesc,
      ),
      LockReason.unknown => (
        Icons.error_outline,
        BrandColors.error,
        l10n.lockedTitle,
        l10n.contactAdmin,
      ),
    };

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 36,
                  backgroundColor: color.withOpacity(0.12),
                  child: Icon(icon, size: 40, color: color),
                ),
                const SizedBox(height: 20),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 12),
                Text(
                  body,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                if (account.fullName != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    account.fullName!,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 28),
                if (reason == LockReason.biometricRequired)
                  FilledButton.icon(
                    onPressed: account.busy
                        ? null
                        : () async {
                            try {
                              await context
                                  .read<AccountProvider>()
                                  .signInWithBiometrics();
                            } on AccountException catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(e.message)),
                                );
                              }
                            }
                          },
                    icon: const Icon(Icons.fingerprint),
                    label: Text(l10n.biometricLogin),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: account.busy
                        ? null
                        : () async {
                            await context
                                .read<AccountProvider>()
                                .refreshAccess();
                          },
                    icon: const Icon(Icons.refresh),
                    label: Text(l10n.refreshAccess),
                  ),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: () async {
                    await context.read<AccountProvider>().signOut();
                  },
                  icon: const Icon(Icons.logout),
                  label: Text(l10n.signOut),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Banner shown at the top of the app when running on a cached grant while
/// offline. Never used to deny access.
class OfflineBanner extends StatelessWidget {
  const OfflineBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Material(
      color: BrandColors.warning.withOpacity(0.15),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            const Icon(Icons.cloud_off, size: 16, color: BrandColors.warning),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.offlineBanner,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
