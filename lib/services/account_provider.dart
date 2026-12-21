import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/device_id.dart';
import '../core/grant.dart';
import '../core/phone.dart';

/// Where the app stands in the access lifecycle.
enum AccountPhase {
  /// Startup work (Firebase init, cached grant check) is running.
  loading,

  /// No signed-in user: show login / sign-up.
  signedOut,

  /// Access granted — app usable.
  allowed,

  /// Signed in but locked; [lockReason] says why.
  locked,
}

enum LockReason {
  trialExpired, // no subscription, no approval, trial over
  blocked, // admin blocked the account
  revoked, // admin revoked approval
  devicePending, // new device awaiting admin approval
  deviceInUse, // device belongs to another account (sign-up blocked)
  unknown, // deny reason not recognized
}

/// Errors surfaced to the UI as user-friendly keys + optional detail.
class AccountException implements Exception {
  AccountException(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => 'AccountException($code)';
}

/// Central account state: authentication, device binding, biometric
/// unlock and access enforcement.
///
/// Access is never decided by this class — it asks the getAccessGrant
/// callable and (offline only) verifies the server-signed cached grant.
class AccountProvider extends ChangeNotifier {
  AccountProvider({
    FirebaseAuth? auth,
    FirebaseFunctions? functions,
    FlutterSecureStorage? secureStorage,
    SharedPreferences? prefs,
  })  : _authOverride = auth,
        _functionsOverride = functions,
        _secure = secureStorage ?? const FlutterSecureStorage(),
        _prefsOverride = prefs;

  static const functionsRegion = 'africa-south1';
  static const _kGrantTokenKey = 'sfet.grant.token';
  static const _kBiometricPhoneKey = 'sfet.biometric.phone';
  static const _kBiometricPasswordKey = 'sfet.biometric.password';
  static const _kBiometricEnabledKey = 'sfet.biometric.enabled';
  static const _kLastServerTimeKey = 'sfet.grant.last_server_time';
  static const _kFailureCountKey = 'sfet.login.failures';
  static const _kLastFailureKey = 'sfet.login.last_failure_at';

  // Firebase singletons resolve lazily: constructing the provider must work
  // without an initialized Firebase app (widget tests, splash phase).
  final FirebaseAuth? _authOverride;
  final FirebaseFunctions? _functionsOverride;
  final FlutterSecureStorage _secure;
  final SharedPreferences? _prefsOverride;
  SharedPreferences? _lazyPrefs;

  FirebaseAuth get _auth => _authOverride ?? FirebaseAuth.instance;
  FirebaseFunctions get _functions =>
      _functionsOverride ??
      FirebaseFunctions.instanceFor(region: functionsRegion);
  SharedPreferences? get _prefs => _lazyPrefs;

  AccountPhase _phase = AccountPhase.loading;
  LockReason? _lockReason;
  VerifiedGrant? _grant;
  String? _fullName;
  String? _phone;
  String? _address;
  bool _biometricAvailable = false;
  bool _biometricEnabled = false;
  bool _offline = false;
  bool _busy = false;
  final LocalAuthentication _localAuth = LocalAuthentication();

  AccountPhase get phase => _phase;
  LockReason? get lockReason => _lockReason;
  String? get fullName => _fullName;
  String? get phone => _phone;
  String? get address => _address;
  bool get busy => _busy;
  bool get offline => _offline;
  bool get biometricAvailable => _biometricAvailable;
  bool get biometricEnabled => _biometricEnabled;
  bool get signedIn => _auth.currentUser != null;

  /// Days of access remaining (from the server grant), null when unlimited.
  int? get daysRemaining {
    final end = _grant?.payload.accessEndAt;
    if (end == null) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    return end > now ? ((end - now) / 86400000).ceil() : 0;
  }

  /// Source of the current access: trial | subscription | approved.
  String? get accessSource => _grant?.payload.source;

  // ------------------------------------------------------------------
  // lifecycle
  // ------------------------------------------------------------------

  /// Startup fallback: Firebase unavailable or load timed out. The user
  /// sees the login screen; any action will surface the network error.
  void markStartupFailed() {
    _phase = AccountPhase.signedOut;
    notifyListeners();
  }

  /// Called once at startup. Resolves the signed-in state: online → fresh
  /// grant; offline → verify the cached grant with the embedded key.
  Future<void> load() async {
    try {
      _lazyPrefs =
          _prefsOverride ?? _lazyPrefs ?? await SharedPreferences.getInstance();
      final lastServerTime = _lazyPrefs!.getInt(_kLastServerTimeKey) ?? 0;
      _biometricEnabled = _lazyPrefs!.getBool(_kBiometricEnabledKey) ?? false;
      try {
        _biometricAvailable = await _localAuth.isDeviceSupported();
      } catch (_) {
        _biometricAvailable = false;
      }

      final user = _auth.currentUser;
      if (user == null) {
        _phase = AccountPhase.signedOut;
        return;
      }

      final device = await DeviceIdentity.id();
      // Try the online path first.
      try {
        await _refreshGrant(device, allowCacheFallback: false);
        _offline = false;
      } on AccountException {
        rethrow;
      } on FirebaseAuthException catch (e) {
        // Token expired etc.: require a fresh sign-in.
        await _signOutInternal();
        _phase = AccountPhase.signedOut;
        _rememberAuthFailure(e.code);
        return;
      } catch (_) {
        // Network (or server) unavailable → fall back to the cached grant.
        final ok = await _tryCachedGrant(user.uid, device, lastServerTime);
        _offline = !ok;
        _phase = ok ? AccountPhase.allowed : _phase;
        if (!ok) {
          _phase = AccountPhase.locked;
          _lockReason = LockReason.unknown;
        }
        return;
      }
      _phase = _grant!.payload.allowed ? AccountPhase.allowed : AccountPhase.locked;
      _lockReason = _grant!.payload.allowed ? null : _reasonFrom(_grant!.payload.reason);
    } finally {
      notifyListeners();
    }
  }

  // ------------------------------------------------------------------
  // sign up
  // ------------------------------------------------------------------

  /// Creates the Auth account, then asks the backend to finish registration
  /// (device lock + 14-day trial). Throws [AccountException] on failure.
  Future<void> signUp({
    required String fullName,
    required String phoneRaw,
    required String address,
    required String password,
  }) async {
    await _guard(() async {
      final phone = normalizePhone(phoneRaw);
      if (phone == null) {
        throw AccountException('invalid-phone', 'Enter a valid phone number.');
      }
      final email = phoneToAuthEmail(phone);
      UserCredential credential;
      try {
        credential = await _auth.createUserWithEmailAndPassword(
          email: email,
          password: password,
        );
      } on FirebaseAuthException catch (e) {
        throw _authErrorToAccountException(e);
      }
      try {
        await _callRegister(
          fullName: fullName,
          phone: phone,
          address: address,
        );
        await _finishLogin(credential.user!);
      } on AccountException {
        // The function deleted the fresh Auth account when the device was
        // taken; make sure the client is signed out either way.
        await _auth.currentUser?.delete().catchError((_) {});
        await _signOutInternal();
        rethrow;
      }
    });
  }

  Future<void> _callRegister({
    required String fullName,
    required String phone,
    required String address,
  }) async {
    final device = await DeviceIdentity.describe();
    try {
      await _functions
          .httpsCallable('registerAccount',
              options: HttpsCallableOptions(timeout: const Duration(seconds: 30)))
          .call({
        'fullName': fullName,
        'phone': phone,
        'address': address,
        'device': device.toMap(),
      });
    } on FirebaseFunctionsException catch (e) {
      throw AccountException(_detailCode(e), _friendlyMessage(e));
    }
  }

  // ------------------------------------------------------------------
  // sign in
  // ------------------------------------------------------------------

  /// Phone + password sign-in, then a fresh access grant.
  Future<void> signIn({
    required String phoneRaw,
    required String password,
  }) async {
    await _guard(() async {
      await _enforceLocalBackoff();
      final phone = normalizePhone(phoneRaw);
      if (phone == null) {
        throw AccountException('invalid-phone', 'Enter a valid phone number.');
      }
      try {
        final credential = await _auth.signInWithEmailAndPassword(
          email: phoneToAuthEmail(phone),
          password: password,
        );
        await _finishLogin(credential.user!);
        _rememberSuccess();
      } on FirebaseAuthException catch (e) {
        _rememberAuthFailure(e.code);
        throw _authErrorToAccountException(e);
      }
    });
  }

  Future<void> _finishLogin(User user) async {
    final device = await DeviceIdentity.id();
    await _refreshGrant(device, allowCacheFallback: false);
    if (!_grant!.payload.allowed) {
      _lockReason = _reasonFrom(_grant!.payload.reason);
      _phase = AccountPhase.locked;
      notifyListeners();
      return;
    }
    _phase = AccountPhase.allowed;
    _lockReason = null;
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // biometric
  // ------------------------------------------------------------------

  /// Enables fingerprint/Face ID for this device. Requires the user to
  /// confirm the biometric prompt and stores the phone+password pair ONLY
  /// in secure storage (Android Keystore-backed / iOS Keychain).
  Future<void> enableBiometric({
    required String phoneRaw,
    required String password,
  }) async {
    await _guard(() async {
      final phone = normalizePhone(phoneRaw);
      if (phone == null) {
        throw AccountException('invalid-phone', 'Enter a valid phone number.');
      }
      final didAuth = await _localAuth.authenticate(
        localizedReason: 'Confirm to enable biometric login',
        biometricOnly: true,
        persistAcrossBackgrounding: true,
      );
      if (!didAuth) {
        throw AccountException('biometric-failed', 'Biometric authentication failed.');
      }
      await _secure.write(key: _kBiometricPhoneKey, value: phone);
      await _secure.write(key: _kBiometricPasswordKey, value: password);
      await _lazyPrefs?.setBool(_kBiometricEnabledKey, true);
      _biometricEnabled = true;
      notifyListeners();
    });
  }

  Future<void> disableBiometric() async {
    await _secure.delete(key: _kBiometricPhoneKey);
    await _secure.delete(key: _kBiometricPasswordKey);
    await _lazyPrefs?.setBool(_kBiometricEnabledKey, false);
    _biometricEnabled = false;
    notifyListeners();
  }

  /// Unlocks with fingerprint / Face ID using the stored credentials.
  /// Phone + password remain the fallback at all times.
  Future<void> signInWithBiometrics() async {
    await _guard(() async {
      final phone = await _secure.read(key: _kBiometricPhoneKey);
      final password = await _secure.read(key: _kBiometricPasswordKey);
      if (phone == null || password == null) {
        throw AccountException('no-biometric-credentials', 'Biometric login is not set up.');
      }
      final didAuth = await _localAuth.authenticate(
        localizedReason: 'Unlock sfet_lehulum',
        biometricOnly: true,
        persistAcrossBackgrounding: true,
      );
      if (!didAuth) {
        throw AccountException('biometric-failed', 'Biometric authentication failed.');
      }
      await signIn(phoneRaw: phone, password: password);
    });
  }

  // ------------------------------------------------------------------
  // grant refresh / offline
  // ------------------------------------------------------------------

  /// Re-checks access with the server (call on app resume, after coming
  /// back online, and periodically). Falls back to the cached grant offline.
  Future<void> refreshAccess() async {
    if (_auth.currentUser == null) return;
    try {
      final device = await DeviceIdentity.id();
      await _refreshGrant(device, allowCacheFallback: true);
      _phase = _grant!.payload.allowed ? AccountPhase.allowed : AccountPhase.locked;
      _lockReason = _grant!.payload.allowed ? null : _reasonFrom(_grant!.payload.reason);
    } catch (_) {
      // Keep the current phase; the UI shows the offline banner via [offline].
    }
    notifyListeners();
  }

  Future<void> _refreshGrant(String deviceId, {required bool allowCacheFallback}) async {
    final device = await DeviceIdentity.describe();
    try {
      final result = await _functions
          .httpsCallable('getAccessGrant',
              options: HttpsCallableOptions(timeout: const Duration(seconds: 20)))
          .call({'device': device.toMap()});
      final data = Map<String, dynamic>.from(result.data as Map);
      final token = data['token'] as String;
      // Verify the signature before trusting the payload (defense in depth:
      // the server signs, the client double-checks).
      final check = await verifyGrantToken(
        token,
        expectedUid: _auth.currentUser!.uid,
        expectedDeviceId: deviceId,
        deviceNowMs: DateTime.now().millisecondsSinceEpoch,
        lastServerTimeMs: _prefs?.getInt(_kLastServerTimeKey) ?? 0,
      );
      if (check == GrantCheck.valid) {
        _grant = grantFromToken(token);
        await _persistGrant(token);
      } else {
        _grant = null;
      }
      final payload = _grant?.payload;
      final profile = Map<String, dynamic>.from(data['user'] as Map? ?? {});
      _fullName = profile['fullName'] as String? ?? _fullName;
      _phone = profile['phone'] as String? ?? _phone;
      _address = profile['address'] as String? ?? _address;
      if (payload != null && !payload.allowed && payload.reason == 'device_pending') {
        // Server recorded the new device; keep the grant null so the UI
        // shows the pending screen.
        _grant = null;
      }
    } on FirebaseFunctionsException catch (e) {
      final detail = _detailCode(e);
      if (detail == 'not-registered') {
        throw AccountException(detail, _friendlyMessage(e));
      }
      if (detail == 'device-already-registered' ||
          detail == 'device-mismatch' ||
          detail == 'account-blocked') {
        throw AccountException(detail, _friendlyMessage(e));
      }
      if (!allowCacheFallback) rethrow;
      final ok = await _tryCachedGrant(_auth.currentUser!.uid, deviceId, _prefs?.getInt(_kLastServerTimeKey) ?? 0);
      if (!ok) rethrow;
    }
  }

  Future<bool> _tryCachedGrant(String uid, String deviceId, int lastServerTime) async {
    final token = await _secure.read(key: _kGrantTokenKey);
    if (token == null) return false;
    final check = await verifyGrantToken(
      token,
      expectedUid: uid,
      expectedDeviceId: deviceId,
      deviceNowMs: DateTime.now().millisecondsSinceEpoch,
      lastServerTimeMs: lastServerTime,
    );
    if (check != GrantCheck.valid) return false;
    _grant = grantFromToken(token);
    return _grant!.payload.allowed;
  }

  Future<void> _persistGrant(String token) async {
    await _secure.write(key: _kGrantTokenKey, value: token);
    await _lazyPrefs?.setInt(
      _kLastServerTimeKey,
      DateTime.now().millisecondsSinceEpoch,
    );
  }

  // ------------------------------------------------------------------
  // profile / sign out
  // ------------------------------------------------------------------

  Future<void> updateProfile({String? fullName, String? address}) async {
    await _guard(() async {
      try {
        await _functions.httpsCallable('updateMyProfile').call({
          if (fullName != null) 'fullName': fullName,
          if (address != null) 'address': address,
        });
        if (fullName != null) _fullName = fullName;
        if (address != null) _address = address;
        notifyListeners();
      } on FirebaseFunctionsException catch (e) {
        throw AccountException(_detailCode(e), _friendlyMessage(e));
      }
    });
  }

  /// Signs out and clears every cached credential (grant + biometrics).
  Future<void> signOut() async {
    await _signOutInternal();
    await _secure.delete(key: _kGrantTokenKey);
    await disableBiometric();
    _grant = null;
    _phase = AccountPhase.signedOut;
    _lockReason = null;
    notifyListeners();
  }

  Future<void> _signOutInternal() async {
    await _auth.signOut().catchError((_) {});
  }

  // ------------------------------------------------------------------
  // helpers
  // ------------------------------------------------------------------

  Future<void> _guard(Future<void> Function() action) async {
    if (_busy) return;
    _busy = true;
    notifyListeners();
    try {
      await action();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  LockReason _reasonFrom(String? reason) {
    switch (reason) {
      case 'blocked':
        return LockReason.blocked;
      case 'revoked':
        return LockReason.revoked;
      case 'expired':
        return LockReason.trialExpired;
      case 'device_pending':
        return LockReason.devicePending;
      case 'device_in_use':
        return LockReason.deviceInUse;
      default:
        return LockReason.unknown;
    }
  }

  String _detailCode(FirebaseFunctionsException e) {
    final details = e.details;
    if (details is Map && details['code'] is String) {
      return details['code'] as String;
    }
    return e.code;
  }

  /// Login throttling: exponential backoff after repeated failures. The
  /// server (Firebase Auth) also rate-limits; this keeps a modified client
  /// from hammering the endpoint.
  Future<void> _enforceLocalBackoff() async {
    final prefs = _prefs;
    if (prefs == null) return;
    final failures = prefs.getInt(_kFailureCountKey) ?? 0;
    final lastFailure = prefs.getInt(_kLastFailureKey) ?? 0;
    if (failures >= 5) {
      final waitMs = (1 << (failures - 5).clamp(0, 6)) * 30 * 1000;
      final elapsed = DateTime.now().millisecondsSinceEpoch - lastFailure;
      if (elapsed < waitMs) {
        throw AccountException(
          'too-many-attempts',
          'Too many attempts. Try again in ${((waitMs - elapsed) / 1000).ceil()} seconds.',
        );
      }
    }
  }

  void _rememberSuccess() {
    _lazyPrefs?.setInt(_kFailureCountKey, 0);
    _lazyPrefs?.setInt(_kLastFailureKey, 0);
  }

  void _rememberAuthFailure(String code) {
    if (code == 'wrong-password' || code == 'invalid-credential') {
      final failures = (_prefs?.getInt(_kFailureCountKey) ?? 0) + 1;
      _lazyPrefs?.setInt(_kFailureCountKey, failures);
      _lazyPrefs?.setInt(_kLastFailureKey, DateTime.now().millisecondsSinceEpoch);
    }
  }

  AccountException _authErrorToAccountException(FirebaseAuthException e) {
    switch (e.code) {
      case 'invalid-email':
        return AccountException('invalid-phone', 'Enter a valid phone number.');
      case 'wrong-password':
      case 'invalid-credential':
      case 'user-not-found':
        // Deliberately vague: no account enumeration.
        return AccountException(
          'bad-credentials',
          'Phone number or password is incorrect.',
        );
      case 'email-already-in-use':
      case 'account-exists-with-different-credential':
        return AccountException(
          'phone-in-use',
          'An account with this phone number already exists. Sign in instead.',
        );
      case 'weak-password':
        return AccountException('weak-password', 'Password is too weak.');
      case 'too-many-requests':
        return AccountException(
          'too-many-attempts',
          'Too many attempts. Please wait and try again.',
        );
      case 'network-request-failed':
        return AccountException('offline', 'No internet connection.');
      case 'user-disabled':
        return AccountException('account-blocked', 'This account has been blocked.');
      default:
        return AccountException(e.code, e.message ?? 'Sign-in failed.');
    }
  }

  /// Maps server error codes to UI message keys (the UI translates them).
  String _friendlyMessage(FirebaseFunctionsException e) => _detailCode(e);

  /// Test support: expose the internal grant.
  @visibleForTesting
  VerifiedGrant? get grantForTest => _grant;

  // ------------------------------------------------------------------
  // test support: UI tests drive the provider without Firebase
  // ------------------------------------------------------------------

  @visibleForTesting
  void debugSetPhase(AccountPhase phase, {LockReason? reason}) {
    _phase = phase;
    _lockReason = reason;
    notifyListeners();
  }

  @visibleForTesting
  void debugSetProfile({
    String? fullName,
    String? phone,
    String? address,
    bool? biometricAvailable,
    bool? biometricEnabled,
    String? accessSource,
    int? daysRemaining,
  }) {
    if (fullName != null) _fullName = fullName;
    if (phone != null) _phone = phone;
    if (address != null) _address = address;
    if (biometricAvailable != null) _biometricAvailable = biometricAvailable;
    if (biometricEnabled != null) _biometricEnabled = biometricEnabled;
    if (accessSource != null) {
      _grant = VerifiedGrant(
        GrantPayload(
          uid: 'test-uid',
          deviceId: 'test-device',
          allowed: true,
          reason: null,
          issuedAt: 0,
          expiresAt: 9e15.toInt(),
          accessEndAt:
              daysRemaining == null ? null : DateTime.now().millisecondsSinceEpoch + daysRemaining * 86400000,
          trialEndAt: null,
          subscriptionEndAt: null,
          source: accessSource,
        ),
        'test.token',
      );
    }
    notifyListeners();
  }
}
