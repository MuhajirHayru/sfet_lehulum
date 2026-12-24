import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/access_policy.dart';
import '../core/device_id.dart';
import '../core/phone.dart';

/// Where the app stands in the access lifecycle.
enum AccountPhase {
  /// Startup work (Firebase init, cached access check) is running.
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
  biometricRequired, // persistent Firebase session needs local unlock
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

/// Central account state: authentication, multi-device access, biometric
/// unlock and access enforcement.
///
/// Spark-plan architecture: there are no Cloud Functions, so the app reads
/// and writes Firestore directly. Firestore security rules are the
/// enforcement boundary — they pin the trial window to the server clock,
/// whitelist every self-update and gate all admin data behind the `admin`
/// custom claim. This class only *evaluates* the access policy for the UI;
/// it cannot grant itself anything the rules would not already allow.
class AccountProvider extends ChangeNotifier {
  AccountProvider({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
    FlutterSecureStorage? secureStorage,
    SharedPreferences? prefs,
  }) : _authOverride = auth,
       _firestoreOverride = firestore,
       _secure = secureStorage ?? const FlutterSecureStorage(),
       _prefsOverride = prefs;

  static const _kAccessCacheKey = 'sfet.access.cache';
  // Biometric enrollment is bound to the Firebase session and device; no
  // Firebase password is stored on the device.
  static const _kBiometricDeviceKey = 'sfet.biometric.device';
  static const _kBiometricUidKey = 'sfet.biometric.uid';
  // Previous password-based biometric credential format, deleted on load.
  static const _kBiometricEmailKey = 'sfet.biometric.email';
  static const _kBiometricPasswordKey = 'sfet.biometric.firebase_password';
  static const _kLegacyBiometricSecretKey = 'sfet.biometric.secret';
  static const _kLegacyBiometricPhoneKey = 'sfet.biometric.phone';
  static const _kLegacyBiometricPasswordKey = 'sfet.biometric.password';
  static const _kBiometricEnabledKey = 'sfet.biometric.enabled';
  static const _kFailureCountKey = 'sfet.login.failures';
  static const _kLastFailureKey = 'sfet.login.last_failure_at';
  static const _kLastLoginWriteMs = 15 * 60 * 1000;

  // Firebase singletons resolve lazily: constructing the provider must work
  // without an initialized Firebase app (widget tests, splash phase).
  final FirebaseAuth? _authOverride;
  final FirebaseFirestore? _firestoreOverride;
  final FlutterSecureStorage _secure;
  final SharedPreferences? _prefsOverride;
  SharedPreferences? _lazyPrefs;

  FirebaseAuth get _auth => _authOverride ?? FirebaseAuth.instance;
  FirebaseFirestore get _db => _firestoreOverride ?? FirebaseFirestore.instance;
  SharedPreferences? get _prefs => _lazyPrefs;

  AccountPhase _phase = AccountPhase.loading;
  LockReason? _lockReason;
  AccessDecision? _decision;
  String? _fullName;
  String? _phone;
  String? _address;
  bool _biometricAvailable = false;
  bool _biometricEnabled = false;
  bool _mustChangePassword = false;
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

  /// True after an admin password reset until the user picks a new one.
  bool get mustChangePassword => _mustChangePassword;
  bool get signedIn => _auth.currentUser != null;

  /// Firebase Auth uid of the signed-in user (null when signed out).
  String? get firebaseUid => _auth.currentUser?.uid;

  /// Activates the account's private local data partition before account
  /// records are exposed by the UI.
  Future<void> Function(String uid)? onAuthenticated;

  /// Days of access remaining, null when unlimited.
  int? get daysRemaining {
    final end = _decision?.accessEndAt;
    if (end == null) return _decision?.allowed == true ? null : 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    return end > now ? ((end - now) / kDayMs).ceil() : 0;
  }

  /// Source of the current access: trial | subscription | approved.
  String? get accessSource => _decision?.source?.name;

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
  /// Firestore read; offline → evaluate the cached profile snapshot.
  Future<void> load() async {
    try {
      _lazyPrefs =
          _prefsOverride ?? _lazyPrefs ?? await SharedPreferences.getInstance();
      _biometricEnabled = _lazyPrefs!.getBool(_kBiometricEnabledKey) ?? false;
      // Remove credentials from the previous password-based implementation.
      await _secure.delete(key: _kLegacyBiometricPhoneKey);
      await _secure.delete(key: _kLegacyBiometricPasswordKey);
      await _secure.delete(key: _kLegacyBiometricSecretKey);
      await _secure.delete(key: _kBiometricEmailKey);
      await _secure.delete(key: _kBiometricPasswordKey);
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

      await onAuthenticated?.call(user.uid);
      final device = await DeviceIdentity.id();
      try {
        await _refreshAccess(device, allowCacheFallback: false);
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
        // Network (or rules) unavailable → fall back to the cached profile.
        final ok = await _tryCachedAccess(user.uid, device);
        _offline = !ok;
        if (!ok) {
          _phase = AccountPhase.locked;
          _lockReason = LockReason.unknown;
          return;
        }
        await _applyBiometricGate(user.uid);
        return;
      }
      await _applyBiometricGate(user.uid);
    } finally {
      notifyListeners();
    }
  }

  // ------------------------------------------------------------------
  // sign up
  // ------------------------------------------------------------------

  /// Creates the Auth account, then writes the account profile and audit
  /// record. Device metadata is descriptive; it does not restrict sign-in.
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
      final uid = credential.user!.uid;
      try {
        await _register(
          uid,
          fullName: fullName,
          phone: phone,
          address: address,
        );
        await _finishLogin(uid);
      } on AccountException {
        // Roll back the Auth account so a failed registration leaves
        // nothing behind (same contract the callable had).
        await _auth.currentUser?.delete().catchError((_) {});
        await _signOutInternal();
        rethrow;
      }
    });
  }

  Future<void> _register(
    String uid, {
    required String fullName,
    required String phone,
    required String address,
  }) async {
    final device = await DeviceIdentity.describe();
    final now = DateTime.now().millisecondsSinceEpoch;
    final trial = trialWindow();
    final userRecord = <String, dynamic>{
      'uid': uid,
      'role': 'user',
      'status': 'active',
      'fullName': fullName,
      'phone': phone,
      'address': address,
      'authEmail': phoneToAuthEmail(phone),
      'createdAt': now,
      'updatedAt': now,
      'lastLoginAt': now,
      'trialStartAt': trial.startAt,
      'trialEndAt': trial.endAt,
      'access': {
        'approved': false,
        'approvedAt': null,
        'approvedBy': null,
        'approvedUntil': null,
        'revoked': false,
        'revokedAt': null,
        'revokedBy': null,
        'revokedReason': null,
      },
      'subscription': null,
      'device': {
        'id': device.id,
        'model': device.model,
        'platform': device.platform,
        'osVersion': device.osVersion,
        'appVersion': device.appVersion,
        'registeredAt': now,
      },
      'pendingDevice': null,
      'blockedAt': null,
      'blockedBy': null,
      'blockReason': null,
    };

    final auditRecord = <String, dynamic>{
      'at': now,
      'actorUid': uid,
      'actorEmail': phoneToAuthEmail(phone),
      'action': 'account_registered',
      'targetUid': uid,
      'target': fullName,
      'details': {
        'phone': phone,
        'deviceId': device.id,
        'platform': device.platform,
      },
      'ip': null,
    };

    final batch = _db.batch();
    batch.set(_db.collection('users').doc(uid), userRecord);
    batch.set(_db.collection('audit_log').doc(), auditRecord);
    try {
      await batch.commit();
    } on FirebaseException catch (e) {
      throw AccountException('register-failed', _friendlyFirestoreError(e));
    }
  }

  // ------------------------------------------------------------------
  // sign in
  // ------------------------------------------------------------------

  /// Phone + password sign-in, then a fresh access check.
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
        await _finishLogin(credential.user!.uid);
        _rememberSuccess();
      } on FirebaseAuthException catch (e) {
        _rememberAuthFailure(e.code);
        throw _authErrorToAccountException(e);
      }
    });
  }

  Future<void> _finishLogin(String uid) async {
    await onAuthenticated?.call(uid);
    if (_biometricEnabled &&
        await _secure.read(key: _kBiometricUidKey) != uid) {
      await disableBiometric();
    }
    final device = await DeviceIdentity.id();
    await _refreshAccess(device, allowCacheFallback: false);
    if (!_decision!.allowed) {
      _lockReason = _reasonFrom(_decision!);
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

  /// Enables biometric unlocking for this device after recent Firebase
  /// reauthentication and a local biometric check.
  Future<void> enableBiometric({required String password}) async {
    await _guard(() async {
      final user = _auth.currentUser;
      final email = user?.email;
      if (user == null || email == null) {
        throw AccountException('signed-out', 'You must be signed in.');
      }
      var didAuth = false;
      try {
        didAuth = await _localAuth.authenticate(
          localizedReason: 'Confirm to enable biometric login',
          biometricOnly: true,
          persistAcrossBackgrounding: true,
        );
      } on LocalAuthException {
        didAuth = false;
      }
      if (!didAuth) {
        throw AccountException(
          'biometric-failed',
          'Biometric authentication failed.',
        );
      }
      try {
        await user.reauthenticateWithCredential(
          EmailAuthProvider.credential(email: email, password: password),
        );
      } on FirebaseAuthException catch (e) {
        throw _authErrorToAccountException(e);
      }
      await _secure.write(
        key: _kBiometricDeviceKey,
        value: await DeviceIdentity.id(),
      );
      await _secure.write(key: _kBiometricUidKey, value: user.uid);
      await _lazyPrefs?.setBool(_kBiometricEnabledKey, true);
      _biometricEnabled = true;
      notifyListeners();
    });
  }

  Future<void> disableBiometric() async {
    await _secure.delete(key: _kBiometricDeviceKey);
    await _secure.delete(key: _kBiometricUidKey);
    await _secure.delete(key: _kBiometricEmailKey);
    await _secure.delete(key: _kBiometricPasswordKey);
    await _lazyPrefs?.setBool(_kBiometricEnabledKey, false);
    _biometricEnabled = false;
    notifyListeners();
  }

  /// Unlocks the persistent Firebase session after local biometric
  /// authentication. After logout there is no session to unlock, so normal
  /// password authentication is always required.
  Future<void> signInWithBiometrics() async {
    await _guard(() async {
      final user = _auth.currentUser;
      if (user == null) {
        throw AccountException(
          'signed-out',
          'Sign in with your password after logging out.',
        );
      }
      final deviceId = await _secure.read(key: _kBiometricDeviceKey);
      final uid = await _secure.read(key: _kBiometricUidKey);
      if (deviceId == null || uid != user.uid) {
        throw AccountException(
          'no-biometric-credentials',
          'Biometric unlock is not set up for this account.',
        );
      }
      if (deviceId != await DeviceIdentity.id()) {
        await disableBiometric();
        throw AccountException(
          'no-biometric-credentials',
          'Biometric unlock is not set up for this device.',
        );
      }
      var didAuth = false;
      try {
        didAuth = await _localAuth.authenticate(
          localizedReason: 'Unlock sfet_lehulum',
          biometricOnly: true,
          persistAcrossBackgrounding: true,
        );
      } on LocalAuthException {
        didAuth = false;
      }
      if (!didAuth) {
        throw AccountException(
          'biometric-failed',
          'Biometric authentication failed.',
        );
      }
      try {
        await _refreshAccess(deviceId, allowCacheFallback: false);
        _offline = false;
      } on AccountException {
        rethrow;
      } catch (_) {
        if (!await _tryCachedAccess(user.uid, deviceId)) {
          throw AccountException(
            'offline',
            'The saved session is unavailable or has expired. Sign in online.',
          );
        }
        _offline = true;
      }
      _phase = _decision!.allowed ? AccountPhase.allowed : AccountPhase.locked;
      _lockReason = _decision!.allowed ? null : _reasonFrom(_decision!);
      if (_decision!.allowed) _rememberSuccess();
      notifyListeners();
    });
  }

  Future<void> _applyBiometricGate(String uid) async {
    if (_decision!.allowed && _biometricEnabled) {
      final enrolledUid = await _secure.read(key: _kBiometricUidKey);
      final enrolledDevice = await _secure.read(key: _kBiometricDeviceKey);
      if (_biometricAvailable &&
          enrolledUid == uid &&
          enrolledDevice == await DeviceIdentity.id()) {
        _phase = AccountPhase.locked;
        _lockReason = LockReason.biometricRequired;
        return;
      }
      await disableBiometric();
      await _signOutInternal();
      _decision = null;
      _phase = AccountPhase.signedOut;
      _lockReason = null;
      return;
    }
    _phase = _decision!.allowed ? AccountPhase.allowed : AccountPhase.locked;
    _lockReason = _decision!.allowed ? null : _reasonFrom(_decision!);
  }

  // ------------------------------------------------------------------
  // access refresh / offline
  // ------------------------------------------------------------------

  /// Re-checks access against Firestore (call on app resume, after coming
  /// back online, and periodically). Falls back to the cached profile
  /// snapshot when the network is unavailable.
  ///
  /// Never re-arms the biometric gate: once a user has unlocked with a
  /// fingerprint (or signed in with a password), background checks must not
  /// lock them out of a live session.
  Future<void> refreshAccess() async {
    if (_auth.currentUser == null) return;
    try {
      final device = await DeviceIdentity.id();
      await _refreshAccess(device, allowCacheFallback: true);
      // A background refresh never unlocks a biometric-gated session; the
      // user must still pass the fingerprint check.
      if (_phase == AccountPhase.locked &&
          _lockReason == LockReason.biometricRequired) {
        return;
      }
      _phase = _decision!.allowed ? AccountPhase.allowed : AccountPhase.locked;
      _lockReason = _decision!.allowed ? null : _reasonFrom(_decision!);
    } catch (_) {
      // Keep the current phase; the UI shows the offline banner via [offline].
    }
    notifyListeners();
  }

  /// The online path: read users/{uid}, evaluate access and cache the
  /// snapshot for offline use. One Firebase account may use multiple devices.
  Future<void> _refreshAccess(
    String deviceId, {
    required bool allowCacheFallback,
  }) async {
    final uid = _auth.currentUser!.uid;
    final userRef = _db.collection('users').doc(uid);
    final snap = await userRef.get();
    if (!snap.exists) {
      throw AccountException(
        'not-registered',
        'This account is not registered. Please sign up again.',
      );
    }
    final user = Map<String, dynamic>.from(snap.data()!);
    final device = await DeviceIdentity.describe();
    final now = DateTime.now().millisecondsSinceEpoch;

    // Refresh lastLoginAt at most every 15 minutes. Device metadata in the
    // user profile is retained for existing admin tooling, not used as an
    // authorization gate.
    final last = msOf(user['lastLoginAt']) ?? 0;
    if (now - last > _kLastLoginWriteMs || user['pendingDevice'] != null) {
      try {
        final patch = <String, dynamic>{'lastLoginAt': now, 'updatedAt': now};
        if (user['pendingDevice'] != null) {
          patch['pendingDevice'] = null;
          user['pendingDevice'] = null;
        }
        await userRef.update(patch);
      } on FirebaseException {
        // Cosmetic field — ignore failures.
      }
    }

    final decision = evaluateAccess(user, now);
    _decision = decision;
    _mustChangePassword = user['mustChangePassword'] == true;
    _fullName = user['fullName'] as String? ?? _fullName;
    _phone = user['phone'] as String? ?? _phone;
    _address = user['address'] as String? ?? _address;
    await _persistAccessCache(user, device.id);
  }

  /// Offline fallback: evaluate the last cached profile. Trusted only
  /// for [kOfflineAccessMaxAgeMs] after the last successful server read —
  /// the same bound the signed grants used to have.
  Future<bool> _tryCachedAccess(String uid, String deviceId) async {
    final raw = await _secure.read(key: _kAccessCacheKey);
    if (raw == null) return false;
    try {
      final cache = jsonDecode(raw) as Map<String, dynamic>;
      final savedAt = cache['savedAt'] as int? ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - savedAt >
          kOfflineAccessMaxAgeMs) {
        return false;
      }
      final user = Map<String, dynamic>.from(cache['user'] as Map);
      if (user['uid'] != uid || cache['deviceId'] != deviceId) {
        return false;
      }
      _decision = evaluateAccess(user, DateTime.now().millisecondsSinceEpoch);
      _mustChangePassword = user['mustChangePassword'] == true;
      _fullName = user['fullName'] as String? ?? _fullName;
      _phone = user['phone'] as String? ?? _phone;
      _address = user['address'] as String? ?? _address;
      return _decision!.allowed;
    } catch (_) {
      return false;
    }
  }

  /// Caches the fields needed for the offline decision. Timestamps are
  /// stored via [msOf]-compatible values (ints) so the cache survives
  /// JSON round-trips.
  Future<void> _persistAccessCache(
    Map<String, dynamic> user,
    String deviceId,
  ) async {
    dynamic plain(dynamic v) {
      if (v is Timestamp) return v.millisecondsSinceEpoch;
      if (v is Map) {
        return v.map((k, val) => MapEntry(k.toString(), plain(val)));
      }
      if (v is List) return v.map(plain).toList();
      return v;
    }

    final cache = {
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'deviceId': deviceId,
      'user': plain(user),
    };
    await _secure.write(key: _kAccessCacheKey, value: jsonEncode(cache));
  }

  // ------------------------------------------------------------------
  // profile / sign out
  // ------------------------------------------------------------------

  /// Edits only the whitelisted profile fields; rules reject anything else.
  Future<void> updateProfile({String? fullName, String? address}) async {
    await _guard(() async {
      final uid = _auth.currentUser?.uid;
      if (uid == null) {
        throw AccountException('signed-out', 'You must be signed in.');
      }
      final patch = <String, dynamic>{
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      };
      if (fullName != null) patch['fullName'] = fullName;
      if (address != null) patch['address'] = address;
      try {
        await _db.collection('users').doc(uid).update(patch);
      } on FirebaseException catch (e) {
        throw AccountException(_detailCode(e), _friendlyFirestoreError(e));
      }
      if (fullName != null) _fullName = fullName;
      if (address != null) _address = address;
      notifyListeners();
    });
  }

  /// Signs out and clears the session + access cache. Biometric enrollment
  /// remains device-bound, but cannot create a Firebase session after
  /// logout; the next login must use the account password. Local shop data
  /// is untouched.
  Future<void> signOut() async {
    await _signOutInternal();
    await _secure.delete(key: _kAccessCacheKey);
    _decision = null;
    _mustChangePassword = false;
    _phase = AccountPhase.signedOut;
    _lockReason = null;
    notifyListeners();
  }

  /// Self-service password change through Firebase Auth, with recent
  /// reauthentication using the current password.
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    await _guard(() async {
      final user = _auth.currentUser;
      final phone = _phone;
      if (user == null) {
        throw AccountException('signed-out', 'You must be signed in.');
      }
      // The sign-in identity is the phone-mapped Auth email; the profile
      // phone is only a cached copy and may be missing (e.g. offline cache
      // built before the field existed). Prefer the Auth email so the
      // reauthentication can never use a stale or malformed identity.
      final email =
          user.email ??
          (phone == null
              ? null
              : phoneToAuthEmail(normalizePhone(phone) ?? phone));
      if (email == null) {
        throw AccountException('signed-out', 'You must be signed in.');
      }
      try {
        await user.reauthenticateWithCredential(
          EmailAuthProvider.credential(email: email, password: currentPassword),
        );
        await user.updatePassword(newPassword);
      } on FirebaseAuthException catch (e) {
        if (e.code == 'requires-recent-login') {
          throw AccountException(
            'session-expired',
            'Please sign in again before changing your password.',
          );
        }
        throw _authErrorToAccountException(e);
      }
      if (_mustChangePassword) {
        try {
          await _db.collection('users').doc(user.uid).update({
            'mustChangePassword': false,
            'updatedAt': DateTime.now().millisecondsSinceEpoch,
          });
        } on FirebaseException catch (e) {
          throw AccountException(_detailCode(e), _friendlyFirestoreError(e));
        }
      }
      _mustChangePassword = false;
      notifyListeners();
    });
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

  LockReason _reasonFrom(AccessDecision decision) {
    switch (decision.reason) {
      case DenyReason.blocked:
        return LockReason.blocked;
      case DenyReason.revoked:
        return LockReason.revoked;
      case DenyReason.expired:
        return LockReason.trialExpired;
      case DenyReason.devicePending:
        return LockReason.devicePending;
      case DenyReason.deviceInUse:
        return LockReason.deviceInUse;
      case null:
        return LockReason.unknown;
    }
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
      _lazyPrefs?.setInt(
        _kLastFailureKey,
        DateTime.now().millisecondsSinceEpoch,
      );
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
          'This phone number is already registered. Try signing in instead.',
        );
      case 'weak-password':
        return AccountException(
          'weak-password',
          'Password is too weak. Use at least 8 characters.',
        );
      case 'too-many-requests':
        return AccountException(
          'too-many-attempts',
          'Too many attempts. Please wait a moment and try again.',
        );
      case 'network-request-failed':
        return AccountException('offline', 'No internet connection.');
      case 'user-disabled':
        return AccountException(
          'account-blocked',
          'This account has been blocked.',
        );
      default:
        return AccountException('auth-error', e.message ?? 'Sign-in failed.');
    }
  }

  String _detailCode(FirebaseException e) => e.code;

  String _friendlyFirestoreError(FirebaseException e) {
    switch (e.code) {
      case 'permission-denied':
        return 'This action is not allowed.';
      case 'unavailable':
        return 'No connection. Check your internet and try again.';
      default:
        return e.message ?? 'Something went wrong. Please try again.';
    }
  }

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
      _decision = AccessDecision(
        allowed: true,
        reason: null,
        accessEndAt: daysRemaining == null
            ? null
            : DateTime.now().millisecondsSinceEpoch + daysRemaining * kDayMs,
        source: AccessSource.values.firstWhere(
          (s) => s.name == accessSource,
          orElse: () => AccessSource.trial,
        ),
      );
    }
    notifyListeners();
  }
}
