import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sfet_lehulum/l10n/app_localizations.dart';

import '../services/account_provider.dart';
import '../util/brand_colors.dart';
import 'common.dart';

/// Self-service password change. When [forced] is true (admin reset)
/// the screen cannot be dismissed — the user must pick a new password.
class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key, this.forced = false});

  final bool forced;

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _formKey = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  final bool _obscure = true;
  bool _saving = false;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context)!;
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      await context.read<AccountProvider>().changePassword(
            currentPassword: _current.text,
            newPassword: _next.text,
          );
      if (mounted) {
        showSnack(context, l10n.passwordChangedOk);
        if (!widget.forced && Navigator.canPop(context)) {
          Navigator.pop(context);
        }
      }
    } on AccountException catch (e) {
      if (mounted) {
        showSnack(context, _messageFor(l10n, e.code, e.message));
      }
    } catch (_) {
      if (mounted) showSnack(context, l10n.genericError);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _messageFor(AppLocalizations l10n, String code, String fallback) {
    return switch (code) {
      'bad-credentials' || 'invalid-credential' || 'wrong-password' =>
        l10n.wrongCredentials,
      'weak-password' => l10n.weakPassword,
      'too-many-attempts' => l10n.tooManyAttempts,
      'offline' || 'unavailable' => l10n.noInternet,
      _ => fallback.isNotEmpty ? fallback : l10n.genericError,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.changePassword),
        automaticallyImplyLeading: !widget.forced,
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Icon(Icons.lock_reset,
                          size: 44, color: BrandColors.purple),
                      const SizedBox(height: 12),
                      if (widget.forced) ...[
                        Text(
                          l10n.mustChangePassword,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 16),
                      ],
                      TextFormField(
                        controller: _current,
                        obscureText: _obscure,
                        textInputAction: TextInputAction.next,
                        validator: (v) => (v == null || v.isEmpty)
                            ? l10n.passwordRequired
                            : null,
                        decoration: InputDecoration(
                          labelText: l10n.currentPassword,
                          prefixIcon: const Icon(Icons.lock_outline),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _next,
                        obscureText: _obscure,
                        textInputAction: TextInputAction.next,
                        validator: (v) {
                          if (v == null || v.length < 8) {
                            return l10n.passwordTooShort;
                          }
                          return null;
                        },
                        decoration: InputDecoration(
                          labelText: l10n.newPassword,
                          prefixIcon: const Icon(Icons.lock_outline),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _confirm,
                        obscureText: _obscure,
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => _submit(),
                        validator: (v) =>
                            v != _next.text ? l10n.passwordsDoNotMatch : null,
                        decoration: InputDecoration(
                          labelText: l10n.fieldConfirmPassword,
                          prefixIcon: const Icon(Icons.lock_outline),
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: _saving ? null : _submit,
                        icon: _saving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2),
                              )
                            : const Icon(Icons.check),
                        label: Text(l10n.changePassword),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
