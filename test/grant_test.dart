import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sfet_lehulum/core/grant.dart';
import 'package:sfet_lehulum/core/grant_key.dart';

/// Grant verification: the app must accept real server-signed tokens and
/// reject tampered, wrong-key, wrong-device or expired ones.
void main() {
  test('embedded public key is a valid 32-byte Ed25519 key', () {
    expect(GrantKey.publicKeyBytes, hasLength(32));
    expect(base64.decode(GrantKey.publicKeyB64), GrantKey.publicKeyBytes);
  });

  // Fixed test keypair (raw 32-byte public key, base64) matching the
  // backend's Ed25519 signing.
  late SimpleKeyPair testKeyPair;
  late List<int> testPublicKeyBytes;

  setUp(() async {
    final pair = await Ed25519().newKeyPair();
    testKeyPair = pair;
    testPublicKeyBytes = (await pair.extractPublicKey()).bytes;
  });

  Future<String> signPayload(Map<String, dynamic> payload) async {
    final algo = Ed25519();
    final segment = base64Url.encode(utf8.encode(json.encode(payload)));
    final signature =
        await algo.sign(utf8.encode(segment), keyPair: testKeyPair);
    return '$segment.${base64Url.encode(signature.bytes)}';
  }

  Map<String, dynamic> payload({bool allowed = true, String? reason}) => {
        'v': 1,
        'uid': 'uid123',
        'deviceId': 'device-abc',
        'allowed': allowed,
        'reason': reason,
        'issuedAt': 1800000000000,
        'expiresAt': 1800000000000 + 72 * 3600 * 1000,
        'accessEndAt': 1800000000000 + 14 * 86400000,
        'trialEndAt': null,
        'subscriptionEndAt': null,
        'source': 'trial',
      };

  test('verifies a genuine token', () async {
    final token = await signPayload(payload());
    final check = await verifyGrantToken(
      token,
      expectedUid: 'uid123',
      expectedDeviceId: 'device-abc',
      deviceNowMs: 1800000000000,
      lastServerTimeMs: 0,
      publicKeyBytes: testPublicKeyBytes,
    );
    expect(check, GrantCheck.valid);
    final grant = grantFromToken(token);
    expect(grant.payload.uid, 'uid123');
    expect(grant.payload.source, 'trial');
    expect(grant.payload.accessEndAt, 1800000000000 + 14 * 86400000);
  });

  test('rejects a tampered payload (flipped allowed)', () async {
    final token = await signPayload(payload());
    final parts = token.split('.');
    final forged = {
      ...payload(),
      'allowed': false,
    };
    final forgedSegment = base64Url.encode(utf8.encode(json.encode(forged)));
    final check = await verifyGrantToken(
      '$forgedSegment.${parts[1]}',
      expectedUid: 'uid123',
      expectedDeviceId: 'device-abc',
      deviceNowMs: 1800000000000,
      lastServerTimeMs: 0,
      publicKeyBytes: testPublicKeyBytes,
    );
    expect(check, GrantCheck.invalidSignature);
  });

  test('rejects a token signed with a different key', () async {
    final otherPair = await Ed25519().newKeyPair();
    final segment = base64Url.encode(utf8.encode(json.encode(payload())));
    final sig = await Ed25519().sign(utf8.encode(segment), keyPair: otherPair);
    final token = '$segment.${base64Url.encode(sig.bytes)}';
    final check = await verifyGrantToken(
      token,
      expectedUid: 'uid123',
      expectedDeviceId: 'device-abc',
      deviceNowMs: 1800000000000,
      lastServerTimeMs: 0,
      publicKeyBytes: testPublicKeyBytes,
    );
    expect(check, GrantCheck.invalidSignature);
  });

  test('rejects a token for another device or user', () async {
    final token = await signPayload(payload());
    final wrongDevice = await verifyGrantToken(
      token,
      expectedUid: 'uid123',
      expectedDeviceId: 'other-device',
      deviceNowMs: 1800000000000,
      lastServerTimeMs: 0,
      publicKeyBytes: testPublicKeyBytes,
    );
    expect(wrongDevice, GrantCheck.wrongDevice);
    final wrongUser = await verifyGrantToken(
      token,
      expectedUid: 'someone-else',
      expectedDeviceId: 'device-abc',
      deviceNowMs: 1800000000000,
      lastServerTimeMs: 0,
      publicKeyBytes: testPublicKeyBytes,
    );
    expect(wrongUser, GrantCheck.wrongDevice);
  });

  test('expired grant is rejected — and a rolled-back clock cannot revive it',
      () async {
    final token = await signPayload(payload());
    // Device clock rolled back; the last observed SERVER time is later.
    final check = await verifyGrantToken(
      token,
      expectedUid: 'uid123',
      expectedDeviceId: 'device-abc',
      deviceNowMs: 1800000000000,
      lastServerTimeMs: 1800000000000 + 73 * 3600 * 1000,
      publicKeyBytes: testPublicKeyBytes,
    );
    expect(check, GrantCheck.expired);
  });

  test('malformed tokens are rejected', () async {
    for (final bad in ['', 'abc', 'a.b.c', 'a.', '.b']) {
      final check = await verifyGrantToken(
        bad,
        expectedUid: 'uid123',
        expectedDeviceId: 'device-abc',
        deviceNowMs: 0,
        lastServerTimeMs: 0,
      publicKeyBytes: testPublicKeyBytes,
      );
      expect(check, GrantCheck.invalidSignature, reason: 'token "$bad"');
    }
  });

  test('denied grant (allowed=false) verifies fine — UI shows the reason',
      () async {
    final token = await signPayload(payload(allowed: false, reason: 'blocked'));
    final check = await verifyGrantToken(
      token,
      expectedUid: 'uid123',
      expectedDeviceId: 'device-abc',
      deviceNowMs: 1800000000000,
      lastServerTimeMs: 0,
      publicKeyBytes: testPublicKeyBytes,
    );
    expect(check, GrantCheck.valid);
    expect(grantFromToken(token).payload.reason, 'blocked');
  });
}
