import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:sfet_lehulum/l10n/app_localizations.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/account_provider.dart';
import '../services/payment_service.dart';
import '../util/brand_colors.dart';
import 'common.dart';

/// Subscription plans + direct-payment (manual verification) flow.
///
/// The customer picks a plan, pays the owner's bank/Telebirr account
/// directly, then submits the transaction reference. An admin approves it
/// in the dashboard — the subscription activates only after approval.
class SubscriptionScreen extends StatefulWidget {
  const SubscriptionScreen({super.key});

  @override
  State<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

class _SubscriptionScreenState extends State<SubscriptionScreen> {
  final _service = PaymentService();
  List<PaymentMethodInfo> _methods = const [];

  @override
  void initState() {
    super.initState();
    _service.paymentMethods().then((m) {
      if (mounted) setState(() => _methods = m);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final account = context.watch<AccountProvider>();
    final uid = account.firebaseUid;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.subscriptionTitle)),
      body: uid == null
          ? Center(child: Text(l10n.signInRequired))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _currentPlanCard(context, l10n, account),
                const SizedBox(height: 16),
                Text(l10n.choosePlan, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                StreamBuilder<List<PlanInfo>>(
                  stream: _service.watchPlans(),
                  builder: (context, snap) {
                    final plans = snap.data ?? const <PlanInfo>[];
                    if (snap.connectionState == ConnectionState.waiting && plans.isEmpty) {
                      return const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    if (plans.isEmpty) {
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(l10n.noPlans),
                        ),
                      );
                    }
                    return Column(
                      children: [
                        for (final plan in plans) _planCard(context, l10n, plan),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 24),
                Text(l10n.myPayments, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                StreamBuilder<List<PaymentRequestInfo>>(
                  stream: _service.watchMyRequests(uid),
                  builder: (context, snap) {
                    final items = snap.data ?? const <PaymentRequestInfo>[];
                    if (items.isEmpty) {
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(l10n.noPaymentsYet),
                        ),
                      );
                    }
                    return Card(
                      child: Column(
                        children: [
                          for (final p in items) _paymentTile(context, l10n, p),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 24),
                OutlinedButton.icon(
                  onPressed: () => launchUrl(
                    Uri.parse('https://t.me/ASISS_HCI_Assignment'),
                    mode: LaunchMode.externalApplication,
                  ),
                  icon: const Icon(Icons.support_agent),
                  label: Text(l10n.contactSupport),
                ),
              ],
            ),
    );
  }

  Widget _currentPlanCard(
      BuildContext context, AppLocalizations l10n, AccountProvider account) {
    final source = account.accessSource;
    final days = account.daysRemaining;
    final label = switch (source) {
      'trial' => l10n.trialStatus(days ?? 0),
      'subscription' => days == null ? l10n.planUnlimited : l10n.planStatus(days),
      'approved' => days == null ? l10n.approvedUnlimited : l10n.planStatus(days),
      _ => l10n.genericError,
    };
    return Card(
      child: ListTile(
        leading: Icon(Icons.card_membership, color: BrandColors.success),
        title: Text(label),
        subtitle: Text(l10n.contactAdminRenew),
      ),
    );
  }

  Widget _planCard(BuildContext context, AppLocalizations l10n, PlanInfo plan) {
    final period = plan.isYearly ? l10n.perYear : l10n.perMonth;
    final price = plan.isFree ? l10n.freePlan : '${plan.amount} ${plan.currency} $period';
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        title: Text(plan.name),
        subtitle: Text(plan.description.isEmpty ? price : '${plan.description}\n$price'),
        isThreeLine: plan.description.isNotEmpty,
        trailing: FilledButton.tonal(
          onPressed: () => _openPaymentSheet(context, plan),
          child: Text(plan.isFree ? l10n.requestPlan : l10n.subscribe),
        ),
      ),
    );
  }

  Widget _paymentTile(
      BuildContext context, AppLocalizations l10n, PaymentRequestInfo p) {
    final (label, color) = switch (p.status) {
      'approved' => (l10n.statusApproved, BrandColors.success),
      'rejected' => (l10n.statusRejected, BrandColors.error),
      _ => (l10n.statusPending, BrandColors.warning),
    };
    final when = p.createdAt == null ? '' : DateFormat.yMMMd().format(p.createdAt!);
    return ListTile(
      dense: true,
      leading: Icon(Icons.receipt_long, color: color),
      title: Text('${p.planName} · ${p.amountPaid} ETB'),
      subtitle: Text(
        '${p.reference} · $when'
        '${p.status == 'rejected' && p.reviewNote != null ? '\n${l10n.rejectionReason}: ${p.reviewNote}' : ''}',
      ),
      isThreeLine: p.status == 'rejected' && p.reviewNote != null,
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(label, style: TextStyle(color: color, fontSize: 12)),
      ),
    );
  }

  void _openPaymentSheet(BuildContext context, PlanInfo plan) {
    final l10n = AppLocalizations.of(context)!;
    final account = context.read<AccountProvider>();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => _PaymentSheet(
        service: _service,
        methods: _methods,
        plan: plan,
        userName: account.fullName ?? '',
        phone: account.phone ?? '',
        uid: account.firebaseUid!,
        l10n: l10n,
      ),
    );
  }
}

class _PaymentSheet extends StatefulWidget {
  const _PaymentSheet({
    required this.service,
    required this.methods,
    required this.plan,
    required this.userName,
    required this.phone,
    required this.uid,
    required this.l10n,
  });

  final PaymentService service;
  final List<PaymentMethodInfo> methods;
  final PlanInfo plan;
  final String userName;
  final String phone;
  final String uid;
  final AppLocalizations l10n;

  @override
  State<_PaymentSheet> createState() => _PaymentSheetState();
}

class _PaymentSheetState extends State<_PaymentSheet> {
  final _reference = TextEditingController();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  PaymentMethodInfo? _method;
  DateTime _paidAt = DateTime.now();
  Uint8List? _receiptBytes;
  String? _receiptName;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _amount.text = widget.plan.amount == 0 ? '' : widget.plan.amount.toString();
    _method = widget.methods.isNotEmpty ? widget.methods.first : null;
  }

  @override
  void dispose() {
    _reference.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickReceipt() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
      maxWidth: 1600,
    );
    if (picked == null) return;
    final bytes = await picked.readAsBytes();
    if (bytes.length > PaymentService.maxReceiptBytes) {
      setState(() => _error = widget.l10n.receiptTooLarge);
      return;
    }
    setState(() {
      _receiptBytes = bytes;
      _receiptName = picked.name;
      _error = null;
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _paidAt.isAfter(now) ? now : _paidAt,
      firstDate: now.subtract(const Duration(days: 400)),
      lastDate: now,
    );
    if (picked != null) setState(() => _paidAt = picked);
  }

  Future<void> _submit() async {
    final l10n = widget.l10n;
    final reference = _reference.text.trim();
    if (reference.isEmpty) {
      setState(() => _error = l10n.referenceRequired);
      return;
    }
    final amountPaid = num.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (amountPaid == null || amountPaid < 0) {
      setState(() => _error = l10n.invalidAmount);
      return;
    }
    if (widget.methods.isNotEmpty && _method == null) {
      setState(() => _error = l10n.selectMethod);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.service.submitPaymentRequest(
        uid: widget.uid,
        userName: widget.userName,
        phone: widget.phone,
        plan: widget.plan,
        method: _method ?? widget.methods.first,
        reference: reference,
        amountPaid: amountPaid,
        paidAt: _paidAt,
        note: _note.text,
        receiptBase64: _receiptBytes == null ? null : base64Encode(_receiptBytes!),
      );
      if (mounted) {
        Navigator.pop(context);
        showSnack(context, l10n.paymentSubmittedOk);
      }
    } on ArgumentError catch (e) {
      setState(() {
        _submitting = false;
        _error = switch (e.message) {
          'invalid-reference' => l10n.invalidReference,
          'receipt-too-large' => l10n.receiptTooLarge,
          _ => l10n.genericError,
        };
      });
    } on FirebaseException catch (e) {
      setState(() {
        _submitting = false;
        _error = e.code == 'permission-denied'
            ? l10n.duplicateReference
            : l10n.genericError;
      });
    } catch (_) {
      setState(() {
        _submitting = false;
        _error = l10n.genericError;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    final theme = Theme.of(context);
    final plan = widget.plan;
    final period = plan.isYearly ? l10n.perYear : l10n.perMonth;
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${plan.name} — ${plan.isFree ? l10n.freePlan : '${plan.amount} ${plan.currency} $period'}',
                style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            if (widget.methods.isEmpty)
              Text(l10n.noPaymentMethods, style: theme.textTheme.bodySmall)
            else ...[
              DropdownButtonFormField<PaymentMethodInfo>(
                initialValue: _method,
                decoration: InputDecoration(
                  labelText: l10n.paymentMethod,
                  border: const OutlineInputBorder(),
                ),
                items: [
                  for (final m in widget.methods)
                    DropdownMenuItem(value: m, child: Text(m.name)),
                ],
                onChanged: (m) => setState(() => _method = m),
              ),
              if (_method != null) ...[
                const SizedBox(height: 12),
                Card(
                  color: theme.colorScheme.surfaceContainerHighest,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_method!.name, style: theme.textTheme.titleSmall),
                        const SizedBox(height: 4),
                        SelectableText(_method!.account,
                            style: theme.textTheme.titleMedium),
                        if (_method!.note.isNotEmpty)
                          Text(_method!.note, style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(l10n.payInstructions,
                    style: theme.textTheme.bodySmall),
              ],
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _reference,
              decoration: InputDecoration(
                labelText: l10n.referenceNumber,
                hintText: l10n.referenceHint,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _amount,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: l10n.amountPaid,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today, size: 18),
                    label: Text(DateFormat.yMMMd().format(_paidAt)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: l10n.optionalNote,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _pickReceipt,
              icon: const Icon(Icons.attach_file),
              label: Text(
                _receiptName == null ? l10n.attachReceipt : _receiptName!,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: BrandColors.error)),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _submitting ? null : _submit,
              child: _submitting
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l10n.submitPayment),
            ),
          ],
        ),
      ),
    );
  }
}
