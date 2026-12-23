import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';

/// A subscription plan from the `plans` collection.
class PlanInfo {
  const PlanInfo({
    required this.id,
    required this.name,
    required this.description,
    required this.durationDays,
    required this.amount,
    required this.currency,
  });

  final String id;
  final String name;
  final String description;
  final int durationDays;
  final num amount;
  final String currency;

  bool get isFree => amount == 0;
  bool get isYearly => durationDays >= 300;
}

/// A customer-facing payment method from `config/payment_methods`.
class PaymentMethodInfo {
  const PaymentMethodInfo({
    required this.id,
    required this.name,
    required this.account,
    required this.note,
  });

  final String id;
  final String name;
  final String account;
  final String note;
}

/// A row from `payment_requests` — the customer's own submissions.
class PaymentRequestInfo {
  const PaymentRequestInfo({
    required this.id,
    required this.planName,
    required this.amount,
    required this.amountPaid,
    required this.method,
    required this.reference,
    required this.status,
    required this.createdAt,
    this.reviewNote,
    this.subscriptionEndAt,
  });

  final String id;
  final String planName;
  final num amount;
  final num amountPaid;
  final String method;
  final String reference;
  final String status; // pending | approved | rejected
  final DateTime? createdAt;
  final String? reviewNote;
  final DateTime? subscriptionEndAt;
}

/// Direct-payment (manual verification) client.
///
/// The customer picks a plan, pays the owner's bank/Telebirr account
/// themselves, then submits the transaction reference here. The document
/// id is `pr_<sha256(method|reference)>` so the same reference can never be
/// submitted twice — a second write lands on an existing doc, which the
/// security rules treat as an admin-only update and deny. Approval happens
/// exclusively in the admin dashboard; nothing here can activate a
/// subscription.
class PaymentService {
  PaymentService([FirebaseFirestore? db])
      : _db = db ?? FirebaseFirestore.instance;

  final FirebaseFirestore _db;

  /// Receipt images are stored as base64 inside the Firestore document
  /// (1 MiB doc limit). ~560 KB of image ≈ 750k base64 chars, safely under
  /// the rules' 800 000-char cap.
  static const int maxReceiptBytes = 560 * 1024;

  static const _fallbackMethods = <PaymentMethodInfo>[
    PaymentMethodInfo(
      id: 'cbe',
      name: 'Commercial Bank of Ethiopia (CBE)',
      account: '1000714055317',
      note: 'Account holder: Muhajir Hayru Arebu',
    ),
    PaymentMethodInfo(
      id: 'telebirr',
      name: 'Telebirr',
      account: '0931843475',
      note: 'Send to this Telebirr number, then submit the transaction code.',
    ),
    PaymentMethodInfo(
      id: 'abyssinia',
      name: 'Bank of Abyssinia',
      account: '135731382',
      note: 'Bank transfer — use your full name as the sender.',
    ),
    PaymentMethodInfo(
      id: 'apollo',
      name: 'Apollo',
      account: '0931843475',
      note: 'Apollo payment number.',
    ),
  ];

  Stream<List<PlanInfo>> watchPlans() {
    return _db
        .collection('plans')
        .where('active', isEqualTo: true)
        .snapshots()
        .map((snap) => snap.docs
            .map((d) => _planFrom(d.id, d.data()))
            .toList()
          ..sort((a, b) => a.amount.compareTo(b.amount)))
        .handleError((_) => <PlanInfo>[]);
  }

  /// One-shot read of the active plans (for the payment sheet).
  Future<List<PlanInfo>> fetchPlans() async {
    final snap = await _db
        .collection('plans')
        .where('active', isEqualTo: true)
        .get();
    return snap.docs
        .map((d) => _planFrom(d.id, d.data()))
        .toList()
      ..sort((a, b) => a.amount.compareTo(b.amount));
  }

  Future<List<PaymentMethodInfo>> paymentMethods() async {
    try {
      final snap = await _db.doc('config/payment_methods').get();
      final data = snap.data();
      final list = (data?['methods'] as List?) ?? const [];
      final methods = list
          .whereType<Map>()
          .map((m) => PaymentMethodInfo(
                id: m['id'] as String? ?? '',
                name: m['name'] as String? ?? '',
                account: m['account'] as String? ?? '',
                note: m['note'] as String? ?? '',
              ))
          .where((m) => m.id.isNotEmpty)
          .toList();
      if (methods.isNotEmpty) return methods;
    } catch (_) {
      // Offline or rules — fall through to built-in defaults.
    }
    return _fallbackMethods;
  }

  /// The signed-in user's own submissions, newest first.
  Stream<List<PaymentRequestInfo>> watchMyRequests(String uid) {
    return _db
        .collection('payment_requests')
        .where('uid', isEqualTo: uid)
        .orderBy('createdAt', descending: true)
        .limit(50)
        .snapshots()
        .map((snap) => snap.docs.map(_requestFrom).toList())
        .handleError((_) => <PaymentRequestInfo>[]);
  }

  /// Submits a payment for verification. Throws [ArgumentError] on
  /// client-side validation failures; Firestore permission errors surface
  /// as [FirebaseException] (e.g. duplicate reference).
  Future<void> submitPaymentRequest({
    required String uid,
    required String userName,
    required String phone,
    required PlanInfo plan,
    required PaymentMethodInfo method,
    required String reference,
    required num amountPaid,
    required DateTime paidAt,
    String? note,
    String? receiptBase64,
  }) async {
    final ref = reference.trim();
    if (ref.length < 2 || ref.length > 64 ||
        !RegExp(r'^[A-Za-z0-9][A-Za-z0-9 ._/-]{1,63}$').hasMatch(ref)) {
      throw ArgumentError('invalid-reference');
    }
    if (amountPaid < 0 || amountPaid > 10000000) {
      throw ArgumentError('invalid-amount');
    }
    if (receiptBase64 != null && receiptBase64.length > 800000) {
      throw ArgumentError('receipt-too-large');
    }

    final docId =
        'pr_${sha256.convert(utf8.encode('${method.id}|$ref')).toString()}';
    final now = DateTime.now();
    await _db.collection('payment_requests').doc(docId).set({
      'uid': uid,
      'userName': userName,
      'phone': phone.isEmpty ? null : phone,
      'planId': plan.id,
      'planName': plan.name,
      'amount': plan.amount,
      'currency': plan.currency,
      'method': method.id,
      'reference': ref,
      'amountPaid': amountPaid,
      'paidAt': Timestamp.fromMillisecondsSinceEpoch(paidAt.millisecondsSinceEpoch),
      'note': (note == null || note.trim().isEmpty) ? null : note.trim(),
      'receipt': receiptBase64,
      'status': 'pending',
      'createdAt': Timestamp.fromDate(now),
      'reviewedAt': null,
      'reviewedBy': null,
      'reviewNote': null,
      'subscriptionEndAt': null,
    });
  }

  PlanInfo _planFrom(String id, Map<String, dynamic> data) {
    return PlanInfo(
      id: id,
      name: data['name'] as String? ?? id,
      description: data['description'] as String? ?? '',
      durationDays: (data['durationDays'] as num?)?.toInt() ?? 30,
      amount: (data['amount'] as num?) ?? 0,
      currency: data['currency'] as String? ?? 'ETB',
    );
  }

  PaymentRequestInfo _requestFrom(DocumentSnapshot<Map<String, dynamic>> d) {
    final data = d.data() ?? const <String, dynamic>{};
    return PaymentRequestInfo(
      id: d.id,
      planName: data['planName'] as String? ?? '',
      amount: (data['amount'] as num?) ?? 0,
      amountPaid: (data['amountPaid'] as num?) ?? 0,
      method: data['method'] as String? ?? '',
      reference: data['reference'] as String? ?? '',
      status: data['status'] as String? ?? 'pending',
      createdAt: _tsToDate(data['createdAt']),
      reviewNote: data['reviewNote'] as String?,
      subscriptionEndAt: _msToDate(data['subscriptionEndAt']),
    );
  }

  DateTime? _tsToDate(dynamic v) {
    if (v is Timestamp) return v.toDate();
    if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
    return null;
  }

  DateTime? _msToDate(dynamic v) {
    if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
    return null;
  }
}
