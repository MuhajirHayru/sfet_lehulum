/// Client-side port of the access policy that used to run inside the
/// getAccessGrant Cloud Function (functions/src/accessPolicy.ts).
///
/// On the Spark plan there is no callable, so the app reads its own
/// users/{uid} document — which Firestore security rules keep immutable
/// for every entitlement field — and evaluates the same rules locally.
/// The real enforcement boundary remains the security rules: a modified
/// client can ignore this lock screen (shop data is local anyway), but it
/// cannot change its own trial/subscription/access/device fields.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

const int kTrialDays = 14;
const int kDayMs = 24 * 60 * 60 * 1000;

/// How long a cached offline decision may be trusted (was GRANT_TTL_HOURS).
const int kOfflineAccessMaxAgeMs = 72 * 60 * 60 * 1000;

enum AccessSource { trial, subscription, approved }

enum DenyReason { blocked, revoked, expired, devicePending, deviceInUse }

class AccessDecision {
  const AccessDecision({
    required this.allowed,
    required this.reason,
    required this.accessEndAt,
    required this.source,
  });

  final bool allowed;
  final DenyReason? reason;

  /// Epoch ms when the longest active entitlement ends; null = unlimited.
  final int? accessEndAt;
  final AccessSource? source;

  static const denied = AccessDecision(
    allowed: false,
    reason: DenyReason.expired,
    accessEndAt: null,
    source: null,
  );
}

/// Reads a timestamp that may be stored as a Firestore Timestamp or a
/// legacy epoch-millis number (admin-created docs predate the migration).
int? msOf(dynamic value) {
  if (value == null) return null;
  if (value is Timestamp) return value.millisecondsSinceEpoch;
  if (value is int) return value;
  if (value is num) return value.toInt();
  return null;
}

/// Evaluates trial / subscription / approval exactly like the old server
/// function did. `user` is the raw users/{uid} document data.
AccessDecision evaluateAccess(Map<String, dynamic> user, int nowMs) {
  if (user['status'] == 'blocked') {
    return const AccessDecision(
      allowed: false,
      reason: DenyReason.blocked,
      accessEndAt: null,
      source: null,
    );
  }
  final access = (user['access'] as Map?)?.cast<String, dynamic>() ??
      const <String, dynamic>{};
  if (access['revoked'] == true) {
    return const AccessDecision(
      allowed: false,
      reason: DenyReason.revoked,
      accessEndAt: null,
      source: null,
    );
  }

  final candidates = <({AccessSource source, int? endAt})>[];

  final trialEnd = msOf(user['trialEndAt']);
  if (trialEnd != null && nowMs < trialEnd) {
    candidates.add((source: AccessSource.trial, endAt: trialEnd));
  }

  final sub = user['subscription'];
  if (sub is Map) {
    final s = sub.cast<String, dynamic>();
    final endAt = msOf(s['endAt']);
    if (s['paymentStatus'] == 'paid' && endAt != null && nowMs < endAt) {
      candidates.add((source: AccessSource.subscription, endAt: endAt));
    }
  }

  if (access['approved'] == true) {
    final until = msOf(access['approvedUntil']);
    if (until == null || nowMs < until) {
      candidates.add((source: AccessSource.approved, endAt: until));
    }
  }

  if (candidates.isEmpty) return AccessDecision.denied;

  // Unlimited entitlements sort after every dated one; then pick the
  // latest end so a short trial never cuts a longer subscription short.
  candidates.sort((a, b) {
    final ra = a.endAt ?? 0x7FFFFFFFFFFFFFFF;
    final rb = b.endAt ?? 0x7FFFFFFFFFFFFFFF;
    return ra.compareTo(rb);
  });
  final best = candidates.last;
  return AccessDecision(
    allowed: true,
    reason: null,
    accessEndAt: best.endAt,
    source: best.source,
  );
}

/// Trial window written at registration: start = now, end = now + 14d.
/// trialEndAt is a Firestore Timestamp so security rules can pin it to
/// request.time; trialStartAt stays a Timestamp for symmetry.
({Timestamp startAt, Timestamp endAt}) trialWindow() {
  final start = DateTime.now();
  return (
    startAt: Timestamp.fromDate(start),
    endAt: Timestamp.fromDate(
        start.add(const Duration(days: kTrialDays))),
  );
}
