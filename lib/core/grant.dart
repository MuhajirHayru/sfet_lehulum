/// Signed access grant verification (offline path).
///
/// When the device is offline the app trusts the last grant only if the
/// signature verifies with the embedded public key AND the grant has not
/// expired. Expiry is checked against max(deviceNow, lastSeenServerTime):
/// the last seen server time is persisted whenever the app talks to the
/// backend, so setting the device clock backwards cannot stretch a grant.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'grant_key.dart';

/// The signed payload returned by the getAccessGrant callable.
///
/// Field names match the TypeScript GrantPayload in functions/src/types.ts.
class GrantPayload {
  const GrantPayload({
    required this.uid,
    required this.deviceId,
    required this.allowed,
    required this.reason,
    required this.issuedAt,
    required this.expiresAt,
    required this.accessEndAt,
    required this.trialEndAt,
    required this.subscriptionEndAt,
    required this.source,
  });

  final String uid;
  final String deviceId;
  final bool allowed;
  final String? reason; // blocked | revoked | expired | device_pending | device_in_use
  final int issuedAt;
  final int expiresAt;
  final int? accessEndAt;
  final int? trialEndAt;
  final int? subscriptionEndAt;
  final String? source; // trial | subscription | approved

  factory GrantPayload.fromJson(Map<String, dynamic> json) => GrantPayload(
        uid: json['uid'] as String,
        deviceId: json['deviceId'] as String,
        allowed: json['allowed'] as bool,
        reason: json['reason'] as String?,
        issuedAt: json['issuedAt'] as int,
        expiresAt: json['expiresAt'] as int,
        accessEndAt: json['accessEndAt'] as int?,
        trialEndAt: json['trialEndAt'] as int?,
        subscriptionEndAt: json['subscriptionEndAt'] as int?,
        source: json['source'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'deviceId': deviceId,
        'allowed': allowed,
        'reason': reason,
        'issuedAt': issuedAt,
        'expiresAt': expiresAt,
        'accessEndAt': accessEndAt,
        'trialEndAt': trialEndAt,
        'subscriptionEndAt': subscriptionEndAt,
        'source': source,
      };
}

/// A verified grant plus the token bytes it came from.
class VerifiedGrant {
  const VerifiedGrant(this.payload, this.token);
  final GrantPayload payload;
  final String token;
}

/// Result of checking a stored grant offline.
enum GrantCheck { valid, invalidSignature, expired, wrongDevice, wrongUser }

/// Verifies the `<base64url payload>.<base64url signature>` token.
///
/// [publicKeyBytes] defaults to the embedded key (tests inject their own).
/// [deviceNowMs] is the wall clock; [lastServerTimeMs] is the newest server
/// time the app has observed. The check uses the later of the two, so a
/// user who sets the clock back cannot extend an expired grant. Setting the
/// clock forward only locks themselves out early (harmless).
Future<GrantCheck> verifyGrantToken(
  String token, {
  required String expectedUid,
  required String expectedDeviceId,
  required int deviceNowMs,
  required int lastServerTimeMs,
  List<int> publicKeyBytes = GrantKey.publicKeyBytes,
}) async {
  final parts = token.split('.');
  if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
    return GrantCheck.invalidSignature;
  }
  final segment = Uint8List.fromList(utf8.encode(parts[0]));
  final Uint8List signature;
  try {
    signature = base64Url.decode(base64Url.normalize(parts[1]));
  } on FormatException {
    return GrantCheck.invalidSignature;
  }

  final algo = Ed25519();
  final publicKey = SimplePublicKey(
    Uint8List.fromList(publicKeyBytes),
    type: KeyPairType.ed25519,
  );
  final verified = await algo.verify(
    segment,
    signature: Signature(signature, publicKey: publicKey),
  );
  if (!verified) return GrantCheck.invalidSignature;

  GrantPayload payload;
  try {
    // The segment is base64url(JSON); decode it before parsing.
    final payloadBytes = base64Url.decode(base64Url.normalize(parts[0]));
    payload = GrantPayload.fromJson(
      json.decode(utf8.decode(payloadBytes)) as Map<String, dynamic>,
    );
  } on FormatException {
    return GrantCheck.invalidSignature;
  } on TypeError {
    return GrantCheck.invalidSignature;
  } on ArgumentError {
    return GrantCheck.invalidSignature;
  }

  if (payload.uid != expectedUid || payload.deviceId != expectedDeviceId) {
    return GrantCheck.wrongDevice;
  }
  final now = deviceNowMs > lastServerTimeMs ? deviceNowMs : lastServerTimeMs;
  if (now >= payload.expiresAt) return GrantCheck.expired;
  return GrantCheck.valid;
}

/// Builds a VerifiedGrant from a token already proven valid by
/// [verifyGrantToken].
VerifiedGrant grantFromToken(String token) {
  final payload = GrantPayload.fromJson(
    json.decode(utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[0]))))
        as Map<String, dynamic>,
  );
  return VerifiedGrant(payload, token);
}

/// True when the platform has network connectivity. Used only to choose
/// between the online and the cached grant path — never to grant access.
Future<bool> hasNetwork() async {
  try {
    final result = await InternetAddress.lookup('firebase.io')
        .timeout(const Duration(seconds: 5));
    return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
  } catch (_) {
    return false;
  }
}
