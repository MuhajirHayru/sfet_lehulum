import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sfet_lehulum/l10n/app_localizations.dart';

import '../services/account_provider.dart';
import '../util/brand_colors.dart';
import 'common.dart';

/// Phone + password authentication: sign in, sign up, and (when the device
/// supports it) biometric unlock. All error paths surface clear messages.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  bool _signUpMode = false;
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _address = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    for (final c in [_name, _phone, _address, _password, _confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context)!;
    if (!_formKey.currentState!.validate()) return;
    final account = context.read<AccountProvider>();
    try {
      if (_signUpMode) {
        await account.signUp(
          fullName: _name.text.trim(),
          phoneRaw: _phone.text,
          address: _address.text.trim(),
          password: _password.text,
        );
      } else {
        await account.signIn(phoneRaw: _phone.text, password: _password.text);
      }
      // Offer biometric unlock after the first successful login, including
      // immediately after account registration.
      if (mounted && account.phase == AccountPhase.allowed) {
        _maybeOfferBiometric(_password.text);
      }
    } on AccountException catch (e) {
      if (mounted) showSnack(context, _messageFor(l10n, e.code, e.message));
    } catch (_) {
      if (mounted) showSnack(context, l10n.genericError);
    }
  }

  void _maybeOfferBiometric(String password) {
    final l10n = AppLocalizations.of(context)!;
    final account = context.read<AccountProvider>();
    if (!account.biometricAvailable || account.biometricEnabled) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.enableBiometricTitle),
        content: Text(l10n.enableBiometricBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.notNow),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              try {
                await account.enableBiometric(password: password);
                if (mounted) showSnack(context, l10n.biometricEnabled);
              } on AccountException {
                if (mounted) showSnack(context, l10n.biometricFailed);
              }
            },
            child: Text(l10n.enable),
          ),
        ],
      ),
    );
  }

  Future<void> _biometricLogin() async {
    final l10n = AppLocalizations.of(context)!;
    try {
      await context.read<AccountProvider>().signInWithBiometrics();
    } on AccountException catch (e) {
      if (mounted) showSnack(context, _messageFor(l10n, e.code, e.message));
    } catch (_) {
      if (mounted) showSnack(context, l10n.biometricFailed);
    }
  }

  String _messageFor(AppLocalizations l10n, String code, String fallback) {
    return switch (code) {
      'bad-credentials' => l10n.wrongCredentials,
      'invalid-phone' => l10n.enterValidPhone,
      'weak-password' => l10n.weakPassword,
      'phone-in-use' => l10n.phoneInUse,
      'too-many-attempts' => l10n.tooManyAttempts,
      'offline' || 'unavailable' => l10n.noInternet,
      'account-blocked' => l10n.blockedMsg,
      'device-already-registered' => l10n.deviceInUseMsg,
      'device-mismatch' => l10n.devicePendingMsg,
      'not-registered' => l10n.genericError,
      'biometric-failed' || 'no-biometric-credentials' => l10n.biometricFailed,
      _ => fallback.isNotEmpty ? fallback : l10n.genericError,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final account = context.watch<AccountProvider>();
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.primary,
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
                      const Icon(
                        Icons.content_cut,
                        size: 44,
                        color: BrandColors.purple,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.appTitle,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _signUpMode ? l10n.createAccount : l10n.loginTitle,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 20),
                      if (_signUpMode) ...[
                        TextFormField(
                          controller: _name,
                          textInputAction: TextInputAction.next,
                          validator: (v) => (v == null || v.trim().length < 2)
                              ? l10n.nameRequired
                              : null,
                          decoration: InputDecoration(
                            labelText: l10n.fieldName,
                            prefixIcon: const Icon(Icons.person_outline),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      TextFormField(
                        controller: _phone,
                        keyboardType: TextInputType.phone,
                        textInputAction: TextInputAction.next,
                        validator: (v) => (v == null || v.trim().isEmpty)
                            ? l10n.enterValidPhone
                            : null,
                        decoration: InputDecoration(
                          labelText: l10n.fieldPhone,
                          prefixIcon: const Icon(Icons.phone_outlined),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (_signUpMode) ...[
                        TextFormField(
                          controller: _address,
                          textInputAction: TextInputAction.next,
                          validator: (v) => (v == null || v.trim().length < 3)
                              ? l10n.addressRequired
                              : null,
                          decoration: InputDecoration(
                            labelText: l10n.fieldAddress,
                            prefixIcon: const Icon(Icons.location_on_outlined),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      TextFormField(
                        controller: _password,
                        obscureText: _obscure,
                        textInputAction: _signUpMode
                            ? TextInputAction.next
                            : TextInputAction.done,
                        onFieldSubmitted: (_) => _signUpMode ? null : _submit(),
                        validator: (v) {
                          if (v == null || v.isEmpty) {
                            return l10n.passwordTooShort;
                          }
                          if (_signUpMode && v.length < 8) {
                            return l10n.passwordTooShort;
                          }
                          return null;
                        },
                        decoration: InputDecoration(
                          labelText: l10n.fieldPassword,
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscure
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                            ),
                            onPressed: () =>
                                setState(() => _obscure = !_obscure),
                          ),
                        ),
                      ),
                      if (_signUpMode) ...[
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _confirm,
                          obscureText: _obscure,
                          onFieldSubmitted: (_) => _submit(),
                          validator: (v) => v != _password.text
                              ? l10n.passwordsDoNotMatch
                              : null,
                          decoration: InputDecoration(
                            labelText: l10n.fieldConfirmPassword,
                            prefixIcon: const Icon(Icons.lock_outline),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          l10n.trialNote,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: account.busy ? null : _submit,
                        icon: account.busy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                _signUpMode ? Icons.person_add : Icons.login,
                              ),
                        label: Text(_signUpMode ? l10n.signUp : l10n.login),
                      ),
                      if (!_signUpMode &&
                          account.biometricAvailable &&
                          account.biometricEnabled)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: OutlinedButton.icon(
                            onPressed: account.busy ? null : _biometricLogin,
                            icon: const Icon(Icons.fingerprint),
                            label: Text(l10n.biometricLogin),
                          ),
                        ),
                      const SizedBox(height: 12),
                      TextButton(
                        onPressed: account.busy
                            ? null
                            : () => setState(() => _signUpMode = !_signUpMode),
                        child: Text(
                          _signUpMode
                              ? l10n.haveAccountSignIn
                              : l10n.noAccountSignUp,
                        ),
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
