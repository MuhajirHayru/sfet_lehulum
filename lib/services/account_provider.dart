import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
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
  })  : _authOverride = auth,
        _firestoreOverride = firestore,
        _secure = secureStorage ?? const FlutterSecureStorage(),
        _prefsOverride = prefs;

  static const _kAccessCacheKey = 'sfet.access.cache';
  // Biometric login uses a backend-issued device credential, never the
  // account password. Legacy installs stored phone+password here; those
  // keys are deleted on load.
  static const _kBiometricDeviceKey = 'sfet.biometric.device';
  static const _kBiometricSecretKey = 'sfet.biometric.secret';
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
  FirebaseFirestore get _db =>
      _firestoreOverride ?? FirebaseFirestore.instance;
  FirebaseFunctions get _functions =>
      FirebaseFunctions.instanceFor(region: 'africa-south1');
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
      // Purge the legacy phone+password biometric credentials — the new
      // scheme stores a backend-issued device secret instead.
      await _secure.delete(key: _kLegacyBiometricPhoneKey);
      await _secure.delete(key: _kLegacyBiometricPasswordKey);
      if (_biometricEnabled &&
          (await _secure.read(key: _kBiometricSecretKey)) == null) {
        // Enabled flag survived but the credential did not (reinstall,
        // biometric re-enrollment wiped the keystore, admin reset): the
        // user must sign in once with their password and re-enable.
        _biometricEnabled = false;
        await _lazyPrefs!.setBool(_kBiometricEnabledKey, false);
      }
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
        _phase = _decision!.allowed ? AccountPhase.allowed : AccountPhase.locked;
        _lockReason = _decision!.allowed ? null : _reasonFrom(_decision!);
        return;
      }
      _phase = _decision!.allowed ? AccountPhase.allowed : AccountPhase.locked;
      _lockReason = _decision!.allowed ? null : _reasonFrom(_decision!);
    } finally {
      notifyListeners();
    }
  }

  // ------------------------------------------------------------------
  // sign up
  // ------------------------------------------------------------------

  /// Creates the Auth account, then writes the registration documents
  /// (users/{uid}, devices/{id}, audit_log) in one batch. Security rules
  /// validate every field server-side; a taken device id makes the device
  /// doc write fail, and the fresh Auth account is rolled back.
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
        await _register(uid, fullName: fullName, phone: phone, address: address);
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
    final deviceRef = _db.collection('devices').doc(device.id);

    // Friendly pre-check; the rules are the real enforcement (creating
    // over an existing doc is an update and non-admins can't update).
    try {
      final existing = await deviceRef.get();
      final data = existing.data();
      if (existing.exists &&
          data?['status'] == 'active' &&
          data?['uid'] != uid) {
        throw AccountException(
          'device-already-registered',
          'This device is already registered to another account. '
              'Contact the administrator.',
        );
      }
    } on FirebaseException {
      // Couldn't check (offline/rules) — let the batch decide.
    }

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

    final deviceRecord = <String, dynamic>{
      'id': device.id,
      'uid': uid,
      'model': device.model,
      'platform': device.platform,
      'osVersion': device.osVersion,
      'appVersion': device.appVersion,
      'registeredAt': now,
      'status': 'active',
      'releasedAt': null,
      'releasedBy': null,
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
    batch.set(deviceRef, deviceRecord);
    batch.set(_db.collection('audit_log').doc(), auditRecord);
    try {
      await batch.commit();
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw AccountException(
          'device-already-registered',
          'This device is already registered to another account. '
              'Contact the administrator.',
        );
      }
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

  /// Enables fingerprint/Face ID for this device. Requires the user to
  /// confirm the biometric prompt, then asks the backend to issue a
  /// device credential for the bound device. Only that credential —
  /// never the password — is stored, and only in secure storage
  /// (Android Keystore-backed / iOS Keychain).
  Future<void> enableBiometric() async {
    await _guard(() async {
      if (_auth.currentUser == null) {
        throw AccountException('signed-out', 'You must be signed in.');
      }
      final didAuth = await _localAuth.authenticate(
        localizedReason: 'Confirm to enable biometric login',
        biometricOnly: true,
        persistAcrossBackgrounding: true,
      );
      if (!didAuth) {
        throw AccountException('biometric-failed', 'Biometric authentication failed.');
      }
      final device = await DeviceIdentity.describe();
      final result = await _functions
          .httpsCallable('enrollDeviceSecret')
          .call<Map<String, dynamic>>({'device': device.toMap()});
      final data = Map<String, dynamic>.from(result.data as Map);
      final secret = data['secret'] as String?;
      final deviceId = data['deviceId'] as String?;
      if (secret == null || deviceId == null) {
        throw AccountException('biometric-failed', 'Could not enroll this device.');
      }
      await _secure.write(key: _kBiometricDeviceKey, value: deviceId);
      await _secure.write(key: _kBiometricSecretKey, value: secret);
      await _lazyPrefs?.setBool(_kBiometricEnabledKey, true);
      _biometricEnabled = true;
      notifyListeners();
    });
  }

  Future<void> disableBiometric() async {
    await _secure.delete(key: _kBiometricDeviceKey);
    await _secure.delete(key: _kBiometricSecretKey);
    await _lazyPrefs?.setBool(_kBiometricEnabledKey, false);
    _biometricEnabled = false;
    notifyListeners();
  }

  /// Unlocks with fingerprint / Face ID: the biometric prompt authorizes
  /// release of the stored device credential, which the backend exchanges
  /// for a Firebase custom token. The normal sign-in + device-binding +
  /// access checks then run exactly as they do for a password login —
  /// biometrics never bypass backend authentication. Phone + password
  /// remain the fallback at all times.
  Future<void> signInWithBiometrics() async {
    await _guard(() async {
      final deviceId = await _secure.read(key: _kBiometricDeviceKey);
      final secret = await _secure.read(key: _kBiometricSecretKey);
      if (deviceId == null || secret == null) {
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
      try {
        final result = await _functions
            .httpsCallable('issueDeviceToken')
            .call<Map<String, dynamic>>({'deviceId': deviceId, 'secret': secret});
        final token = (result.data as Map)['token'] as String?;
        if (token == null) throw StateError('no token');
        final credential = await _auth.signInWithCustomToken(token);
        await _finishLogin(credential.user!.uid);
        _rememberSuccess();
      } on FirebaseFunctionsException catch (e) {
        final code = (e.details is Map ? e.details['code'] : null) as String? ??
            e.code;
        if (code == 'invalid-device-credential' ||
            code == 'device-mismatch' ||
            code == 'not-registered') {
          // Credential revoked (admin reset, device change, biometric
          // re-enrollment): drop it so the user re-enables biometrics
          // after a normal password login.
          await disableBiometric();
        }
        throw AccountException('biometric-failed', 'Biometric login failed.');
      } on FirebaseAuthException catch (e) {
        _rememberAuthFailure(e.code);
        throw _authErrorToAccountException(e);
      }
    });
  }

  // ------------------------------------------------------------------
  // access refresh / offline
  // ------------------------------------------------------------------

  /// Re-checks access against Firestore (call on app resume, after coming
  /// back online, and periodically). Falls back to the cached profile
  /// snapshot when the network is unavailable.
  Future<void> refreshAccess() async {
    if (_auth.currentUser == null) return;
    try {
      final device = await DeviceIdentity.id();
      await _refreshAccess(device, allowCacheFallback: true);
      _phase = _decision!.allowed ? AccountPhase.allowed : AccountPhase.locked;
      _lockReason = _decision!.allowed ? null : _reasonFrom(_decision!);
    } catch (_) {
      // Keep the current phase; the UI shows the offline banner via [offline].
    }
    notifyListeners();
  }

  /// The online path: read users/{uid}, apply the device-binding rules,
  /// evaluate the access policy and cache the snapshot for offline use.
  Future<void> _refreshAccess(String deviceId, {required bool allowCacheFallback}) async {
    final uid = _auth.currentUser!.uid;
    final userRef = _db.collection('users').doc(uid);
    final snap = await userRef.get();
    if (!snap.exists) {
      throw AccountException('not-registered',
          'This account is not registered. Please sign up again.');
    }
    final user = Map<String, dynamic>.from(snap.data()!);
    final device = await DeviceIdentity.describe();
    final now = DateTime.now().millisecondsSinceEpoch;

    AccessDecision decision;
    final bound = user['device'];
    if (bound == null) {
      // No binding (fresh account or admin unbind): claim this device.
      // Rules allow it only while device == null, and the devices/{id}
      // create fails if another account owns the id.
      try {
        final batch = _db.batch();
        batch.set(_db.collection('devices').doc(device.id), {
          'id': device.id,
          'uid': uid,
          'model': device.model,
          'platform': device.platform,
          'osVersion': device.osVersion,
          'appVersion': device.appVersion,
          'registeredAt': now,
          'status': 'active',
          'releasedAt': null,
          'releasedBy': null,
        });
        batch.update(userRef, {
          'device': {
            'id': device.id,
            'model': device.model,
            'platform': device.platform,
            'osVersion': device.osVersion,
            'appVersion': device.appVersion,
            'registeredAt': now,
          },
          'pendingDevice': null,
          'lastLoginAt': now,
          'updatedAt': now,
        });
        await batch.commit();
        user['device'] = {
          'id': device.id,
          'registeredAt': now,
        };
        user['pendingDevice'] = null;
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied') {
          // Device id owned by someone else.
          decision = const AccessDecision(
            allowed: false,
            reason: DenyReason.deviceInUse,
            accessEndAt: null,
            source: null,
          );
          _decision = decision;
          return;
        }
        rethrow;
      }
      decision = evaluateAccess(user, now);
    } else if ((bound as Map)['id'] != device.id) {
      // Login from an unknown device: never granted, but remembered so
      // the admin can approve the change from the dashboard.
      final pending = user['pendingDevice'];
      if (pending == null || (pending as Map)['id'] != device.id) {
        try {
          await userRef.update({
            'pendingDevice': {
              'id': device.id,
              'model': device.model,
              'platform': device.platform,
              'osVersion': device.osVersion,
              'appVersion': device.appVersion,
              'requestedAt': now,
            },
            'updatedAt': now,
          });
        } on FirebaseException {
          // Best effort: even if the write is denied the lock still applies.
        }
      }
      decision = const AccessDecision(
        allowed: false,
        reason: DenyReason.devicePending,
        accessEndAt: null,
        source: null,
      );
    } else {
      // Same device: refresh lastLoginAt at most every 15 minutes.
      final last = msOf(user['lastLoginAt']) ?? 0;
      if (now - last > _kLastLoginWriteMs) {
        try {
          await userRef.update({'lastLoginAt': now, 'updatedAt': now});
        } on FirebaseException {
          // Cosmetic field — ignore failures.
        }
      }
      user['pendingDevice'] = null;
      decision = evaluateAccess(user, now);
    }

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
      final device = user['device'];
      if (device == null || (device as Map)['id'] != deviceId) {
        _decision = const AccessDecision(
          allowed: false,
          reason: DenyReason.devicePending,
          accessEndAt: null,
          source: null,
        );
        return true;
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
  Future<void> _persistAccessCache(Map<String, dynamic> user, String deviceId) async {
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

  /// Signs out and clears the session + access cache. The biometric
  /// preference and its device credential are preserved: they are bound
  /// to this device, useless on any other, and let the same user sign
  /// back in with biometrics — exactly what the spec requires. Local
  /// shop data is untouched.
  Future<void> signOut() async {
    await _signOutInternal();
    await _secure.delete(key: _kAccessCacheKey);
    _decision = null;
    _mustChangePassword = false;
    _phase = AccountPhase.signedOut;
    _lockReason = null;
    notifyListeners();
  }

  /// Self-service password change: re-authenticate with the current
  /// password, set the new one, then ask the backend to clear the
  /// mustChangePassword flag an admin reset may have raised.
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    await _guard(() async {
      final user = _auth.currentUser;
      final phone = _phone;
      if (user == null || phone == null) {
        throw AccountException('signed-out', 'You must be signed in.');
      }
      try {
        await user.reauthenticateWithCredential(
          EmailAuthProvider.credential(
            email: phoneToAuthEmail(normalizePhone(phone) ?? phone),
            password: currentPassword,
          ),
        );
        await user.updatePassword(newPassword);
      } on FirebaseAuthException catch (e) {
        throw _authErrorToAccountException(e);
      }
      try {
        await _functions
            .httpsCallable('completePasswordChange')
            .call();
      } catch (_) {
        // The flag clear is best-effort; the password itself already
        // changed. Worst case the user sees the change screen once more.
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
        return AccountException('account-blocked', 'This account has been blocked.');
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
            : DateTime.now().millisecondsSinceEpoch +
                daysRemaining * kDayMs,
        source: AccessSource.values.firstWhere(
          (s) => s.name == accessSource,
          orElse: () => AccessSource.trial,
        ),
      );
    }
    notifyListeners();
  }
}
