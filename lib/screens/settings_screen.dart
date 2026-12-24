import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:sfet_lehulum/l10n/app_localizations.dart';

import '../core/phone.dart';
import '../screens/change_password_screen.dart';
import '../screens/subscription_screen.dart';
import '../services/account_provider.dart';
import '../state/settings_provider.dart';
import '../state/shop_provider.dart';
import '../util/brand_colors.dart';
import 'common.dart';
import 'diagnostic_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  Future<String?> _biometricPasswordDialog(
    BuildContext context,
    AppLocalizations l10n,
  ) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.biometricConfirmTitle),
        content: TextField(
          controller: controller,
          obscureText: true,
          autofocus: true,
          decoration: InputDecoration(labelText: l10n.fieldPassword),
          onSubmitted: (value) => Navigator.pop(dialogContext, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: Text(l10n.enable),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  void _addStaffDialog(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final nameController = TextEditingController();
    final phoneController = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.addStaff),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l10n.staffName,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: phoneController,
              keyboardType: TextInputType.phone,
              decoration: InputDecoration(
                labelText: l10n.fieldPhone,
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () {
              final name = nameController.text.trim();
              if (name.isEmpty) {
                showSnack(context, l10n.nameRequired);
                return;
              }
              context.read<ShopProvider>().addStaff(
                name,
                phoneController.text.trim(),
              );
              Navigator.pop(dialogContext);
            },
            child: Text(l10n.save),
          ),
        ],
      ),
    );
  }

  void _editProfileDialog(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final account = context.read<AccountProvider>();
    final nameController = TextEditingController(text: account.fullName ?? '');
    final addressController = TextEditingController(
      text: account.address ?? '',
    );
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.editProfile),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: InputDecoration(
                labelText: l10n.fieldName,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: addressController,
              decoration: InputDecoration(
                labelText: l10n.fieldAddress,
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () async {
              final name = nameController.text.trim();
              final address = addressController.text.trim();
              if (name.length < 2 || address.length < 3) {
                showSnack(context, l10n.nameRequired);
                return;
              }
              Navigator.pop(dialogContext);
              try {
                await context.read<AccountProvider>().updateProfile(
                  fullName: name,
                  address: address,
                );
                if (context.mounted) showSnack(context, l10n.saved);
              } on AccountException {
                if (context.mounted) showSnack(context, l10n.genericError);
              }
            },
            child: Text(l10n.save),
          ),
        ],
      ),
    );
  }

  String _statusLine(AppLocalizations l10n, AccountProvider account) {
    switch (account.accessSource) {
      case 'trial':
        final days = account.daysRemaining ?? 0;
        return l10n.trialStatus(days);
      case 'subscription':
        final days = account.daysRemaining;
        return days == null ? l10n.planUnlimited : l10n.planStatus(days);
      case 'approved':
        return account.daysRemaining == null
            ? l10n.approvedUnlimited
            : l10n.planStatus(account.daysRemaining!);
      default:
        return l10n.genericError;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = context.watch<SettingsProvider>();
    final account = context.watch<AccountProvider>();
    final shop = context.watch<ShopProvider>();

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tabSettings)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ---------------------------------------------------- account
          Text(
            l10n.accountSection,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.person),
                  title: Text(account.fullName ?? l10n.unknownCustomer),
                  subtitle: account.phone != null
                      ? Text(formatPhone(account.phone!))
                      : null,
                ),
                ListTile(
                  leading: const Icon(Icons.location_on_outlined),
                  title: Text(account.address ?? ''),
                  onTap: () => _editProfileDialog(context),
                  trailing: const Icon(Icons.edit_outlined, size: 18),
                ),
                ListTile(
                  leading: Icon(
                    Icons.verified_outlined,
                    color: BrandColors.success,
                  ),
                  title: Text(_statusLine(l10n, account)),
                  subtitle: Text(l10n.contactAdminRenew),
                ),
                ListTile(
                  leading: const Icon(Icons.card_membership),
                  title: Text(l10n.subscriptionTitle),
                  subtitle: Text(l10n.subscriptionSubtitle),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const SubscriptionScreen(),
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.support_agent),
                  title: Text(l10n.contactSupport),
                  onTap: () => launchUrl(
                    Uri.parse('https://t.me/ASISS_HCI_Assignment'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.lock_reset),
                  title: Text(l10n.changePassword),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const ChangePasswordScreen(),
                    ),
                  ),
                ),
                if (account.biometricAvailable)
                  SwitchListTile(
                    secondary: const Icon(Icons.fingerprint),
                    title: Text(l10n.biometricLogin),
                    subtitle: Text(l10n.biometricDesc),
                    value: account.biometricEnabled,
                    onChanged: (value) async {
                      try {
                        final accountProvider = context.read<AccountProvider>();
                        if (value) {
                          final password = await _biometricPasswordDialog(
                            context,
                            l10n,
                          );
                          if (password == null || password.isEmpty) return;
                          await accountProvider.enableBiometric(
                            password: password,
                          );
                          if (context.mounted) {
                            showSnack(context, l10n.biometricEnabled);
                          }
                        } else {
                          await accountProvider.disableBiometric();
                        }
                      } on AccountException {
                        if (context.mounted) {
                          showSnack(context, l10n.biometricFailed);
                        }
                      }
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.logout),
                  title: Text(l10n.signOut),
                  onTap: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: Text(l10n.areYouSure),
                        content: Text(l10n.signOutConfirm),
                        actions: [
                          TextButton(
                            onPressed: () =>
                                Navigator.pop(dialogContext, false),
                            child: Text(l10n.cancel),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(dialogContext, true),
                            child: Text(l10n.signOut),
                          ),
                        ],
                      ),
                    );
                    if (ok == true && context.mounted) {
                      await context.read<AccountProvider>().signOut();
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // ---------------------------------------------------- language
          Text(l10n.language, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                RadioListTile<String>(
                  value: 'en',
                  groupValue: settings.locale.languageCode,
                  title: const Text('English'),
                  onChanged: (value) => settings.setLocale(const Locale('en')),
                ),
                RadioListTile<String>(
                  value: 'am',
                  groupValue: settings.locale.languageCode,
                  title: const Text('አማርኛ'),
                  onChanged: (value) => settings.setLocale(const Locale('am')),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // ------------------------------------------------------- staff
          Text(l10n.staff, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                for (final member in shop.staff)
                  ListTile(
                    leading: Icon(
                      member.id == shop.activeStaffId
                          ? Icons.check_circle
                          : Icons.person_outline,
                      color: member.id == shop.activeStaffId
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    title: Text(member.name),
                    subtitle: member.phone.isEmpty ? null : Text(member.phone),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        final shopProvider = context.read<ShopProvider>();
                        if (await confirmDelete(context, l10n.areYouSure)) {
                          await shopProvider.deleteStaff(member);
                        }
                      },
                    ),
                    onTap: () =>
                        context.read<ShopProvider>().setActiveStaff(member.id),
                  ),
                ListTile(
                  leading: const Icon(Icons.person_add),
                  title: Text(l10n.addStaff),
                  onTap: () => _addStaffDialog(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(l10n.activeStaff, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 24),
          Card(
            child: ListTile(
              leading: Icon(
                Icons.storage,
                color: Theme.of(context).colorScheme.primary,
              ),
              title: Text(l10n.dataStoredLocally),
              subtitle: Text(l10n.dataStoredLocallyDesc),
            ),
          ),
          if (kDebugMode) ...[
            const SizedBox(height: 8),
            Card(
              child: ListTile(
                leading: const Icon(Icons.developer_mode),
                title: const Text('Development Diagnostics'),
                subtitle: const Text(
                  'Connection, database, device and sync status',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const DiagnosticScreen()),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.tonalIcon(
            onPressed: () async {
              try {
                final path = await shop.exportBackup();
                if (context.mounted) {
                  showDialog<void>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      title: Text(l10n.exportData),
                      content: SelectableText(l10n.exportDone(path)),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          child: Text(l10n.save),
                        ),
                      ],
                    ),
                  );
                }
              } catch (_) {
                if (context.mounted) showSnack(context, l10n.exportFailed);
              }
            },
            icon: const Icon(Icons.ios_share),
            label: Text(l10n.exportData),
          ),
          const SizedBox(height: 24),
          Text(l10n.developers, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.person),
                  title: const Text('Muhajir Hayru'),
                ),
                ListTile(
                  leading: const Icon(Icons.email),
                  title: const Text('muhajirhayru18@gmail.com'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
