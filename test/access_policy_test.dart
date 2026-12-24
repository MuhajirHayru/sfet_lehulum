import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sfet_lehulum/core/access_policy.dart';

/// Client-side access policy — the logic that decides what the UI shows.
/// The Firestore rules remain the enforcement boundary.
void main() {
  const day = kDayMs;
  final now = DateTime(2026, 12, 24).millisecondsSinceEpoch;

  Map<String, dynamic> user({
    String status = 'active',
    Object? trialEndAt,
    Object? subscription,
    bool approved = false,
    bool revoked = false,
    Object? approvedUntil,
  }) => {
    'status': status,
    'trialEndAt': trialEndAt,
    'subscription': subscription,
    'access': {
      'approved': approved,
      'revoked': revoked,
      'approvedUntil': approvedUntil,
    },
  };

  group('evaluateAccess', () {
    test('active trial allows access with the trial source', () {
      final d = evaluateAccess(user(trialEndAt: now + 5 * day), now);
      expect(d.allowed, isTrue);
      expect(d.source, AccessSource.trial);
      expect(d.accessEndAt, now + 5 * day);
    });

    test('expired trial is denied with expired reason', () {
      final d = evaluateAccess(user(trialEndAt: now - 1), now);
      expect(d.allowed, isFalse);
      expect(d.reason, DenyReason.expired);
    });

    test('blocked account is denied regardless of trial', () {
      final d = evaluateAccess(
        user(status: 'blocked', trialEndAt: now + 5 * day),
        now,
      );
      expect(d.allowed, isFalse);
      expect(d.reason, DenyReason.blocked);
    });

    test('revoked approval is denied even with a paid subscription', () {
      final d = evaluateAccess(
        user(
          trialEndAt: null,
          subscription: {'paymentStatus': 'paid', 'endAt': now + 30 * day},
          approved: true,
          revoked: true,
        ),
        now,
      );
      expect(d.allowed, isFalse);
      expect(d.reason, DenyReason.revoked);
    });

    test('paid subscription allows access with the subscription source', () {
      final d = evaluateAccess(
        user(
          trialEndAt: null,
          subscription: {'paymentStatus': 'paid', 'endAt': now + 30 * day},
        ),
        now,
      );
      expect(d.allowed, isTrue);
      expect(d.source, AccessSource.subscription);
    });

    test('unpaid subscription grants nothing', () {
      final d = evaluateAccess(
        user(
          trialEndAt: null,
          subscription: {'paymentStatus': 'pending', 'endAt': now + 30 * day},
        ),
        now,
      );
      expect(d.allowed, isFalse);
      expect(d.reason, DenyReason.expired);
    });

    test('unlimited admin approval wins over a dating trial', () {
      final d = evaluateAccess(
        user(trialEndAt: now + 5 * day, approved: true, approvedUntil: null),
        now,
      );
      expect(d.allowed, isTrue);
      expect(d.source, AccessSource.approved);
      expect(d.accessEndAt, isNull);
    });

    test('longer entitlement wins over a shorter one', () {
      final d = evaluateAccess(
        user(
          trialEndAt: now + 5 * day,
          subscription: {'paymentStatus': 'paid', 'endAt': now + 30 * day},
        ),
        now,
      );
      expect(d.source, AccessSource.subscription);
      expect(d.accessEndAt, now + 30 * day);
    });

    test('Firestore Timestamp timestamps are accepted like epoch ms', () {
      final d = evaluateAccess(
        user(trialEndAt: Timestamp.fromMillisecondsSinceEpoch(now + 5 * day)),
        now,
      );
      expect(d.allowed, isTrue);
      expect(d.source, AccessSource.trial);
    });

    test('missing fields fall back to denied (expired)', () {
      final d = evaluateAccess(const <String, dynamic>{}, now);
      expect(d.allowed, isFalse);
      expect(d.reason, DenyReason.expired);
    });
  });
}
