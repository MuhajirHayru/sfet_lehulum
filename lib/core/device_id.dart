import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:uuid/uuid.dart';

/// A stable, per-install device identity used for device binding.
///
/// - Android: Settings.Secure.ANDROID_ID via a small MethodChannel in
///   MainActivity (stable per device per app signing key, resets only on a
///   factory reset). device_info_plus no longer exposes it.
/// - iOS: a random UUID stored in the Keychain. The Keychain survives app
///   uninstall + reinstall, so a user cannot evade the device lock by
///   reinstalling the app.
class DeviceIdentity {
  DeviceIdentity._();
  static const _keychainKey = 'sfet.device.install_id';
  static const _methodChannel = MethodChannel('sfet/device');
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  static String? _cached;

  /// Returns the device id, creating the iOS install UUID on first use.
  static Future<String> id() async {
    if (_cached != null) return _cached!;
    if (Platform.isAndroid) {
      String? androidId;
      try {
        androidId = await _methodChannel.invokeMethod<String>('androidId');
      } on PlatformException {
        androidId = null;
      } on MissingPluginException {
        androidId = null;
      }
      _cached = (androidId?.isNotEmpty ?? false)
          ? androidId!.toLowerCase()
          : await _fallbackInstallId('android');
    } else if (Platform.isIOS) {
      _cached = await _fallbackInstallId('ios');
    } else {
      // Desktops / tests: a stable-enough pseudo id.
      _cached = 'other-${Platform.operatingSystem}';
    }
    return _cached!;
  }

  /// Keychain-backed UUID (used on iOS always; on Android only when
  /// ANDROID_ID is unavailable, in which case an admin can unbind it).
  static Future<String> _fallbackInstallId(String prefix) async {
    String? stored;
    try {
      stored = await _storage.read(key: _keychainKey);
    } catch (_) {
      // Secure storage unavailable (tests) — fall through.
    }
    if (stored == null || stored.isEmpty) {
      stored = const Uuid().v4();
      try {
        await _storage.write(key: _keychainKey, value: stored);
      } catch (_) {}
    }
    return '$prefix-$stored';
  }

  /// Collects the device description shown in the admin dashboard.
  static Future<DeviceInfoDescription> describe() async {
    final plugin = DeviceInfoPlugin();
    String model = '';
    String osVersion = Platform.operatingSystemVersion;
    String platform = Platform.operatingSystem;
    if (Platform.isAndroid) {
      final info = await plugin.androidInfo;
      model = '${info.manufacturer} ${info.model}'.trim();
      osVersion = 'Android ${info.version.release} (API ${info.version.sdkInt})';
    } else if (Platform.isIOS) {
      final info = await plugin.iosInfo;
      model = info.utsname.machine;
      osVersion = info.systemVersion;
      platform = 'ios';
    }
    String appVersion = '';
    try {
      final info = await PackageInfo.fromPlatform();
      appVersion = '${info.version}+${info.buildNumber}';
    } catch (_) {
      appVersion = '';
    }
    return DeviceInfoDescription(
      id: await id(),
      model: model.isEmpty ? platform : model,
      platform: platform,
      osVersion: osVersion,
      appVersion: appVersion,
    );
  }

  /// Test hook.
  static void overrideForTests(String id) => _cached = id;
}

/// Plain description sent to the backend (kept separate from
/// [DeviceIdentity] so tests can construct it without platform channels).
class DeviceInfoDescription {
  const DeviceInfoDescription({
    required this.id,
    required this.model,
    required this.platform,
    required this.osVersion,
    required this.appVersion,
  });

  final String id;
  final String model;
  final String platform;
  final String osVersion;
  final String appVersion;

  Map<String, String> toMap() => {
        'id': id,
        'model': model,
        'platform': platform,
        'osVersion': osVersion,
        'appVersion': appVersion,
      };
}
