import 'dart:async';

import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';
import '../services/creditors_api.dart';
import '../services/local_auth_service.dart';
import '../services/offline_store.dart';
import '../services/platform_admin_api.dart';
import '../services/printer_service.dart';
import '../services/transaction_sync_service.dart';
import '../utils/clickcircuit_formatters.dart';

class CreditorDetailsScreen extends StatefulWidget {
  final String token;
  final String creditorId;
  final bool readOnly;

  const CreditorDetailsScreen({
    super.key,
    required this.token,
    required this.creditorId,
    this.readOnly = false,
  });

  @override
  State<CreditorDetailsScreen> createState() => _CreditorDetailsScreenState();
}

class _CreditorDetailsScreenState extends State<CreditorDetailsScreen> {
  Color get _blue => context.appColors.primary;
  Color get _ink => context.appColors.ink;
  Color get _green => context.appColors.success;
  Color get _red => context.appColors.danger;

  bool _loading = true;
  bool _busy = false;
  bool _canManage = false;
  bool _canRecordPayment = false;
  String? _error;

  Map<String, dynamic> _creditor = {};
  List<Map<String, dynamic>> _history = [];
  List<Map<String, dynamic>> _branches = [];

  @override
  void initState() {
    super.initState();
    _loadDetails();
  }

  String _message(Object error) => ClickCircuitErrorHandler.message(error);

  bool _isNetworkError(Object error) {
    return ClickCircuitErrorHandler.isSafeToQueue(error);
  }

  String _money(dynamic value) => '\$${ClickCircuitFormatters.amount(value)}';

  String _formatDateTime(dynamic value) {
    final date = DateTime.tryParse(value?.toString() ?? '');
    if (date == null) return value?.toString() ?? '';
    return '${date.day.toString().padLeft(2, '0')}/'
        '${date.month.toString().padLeft(2, '0')}/'
        '${date.year} '
        '${date.hour.toString().padLeft(2, '0')}:'
        '${date.minute.toString().padLeft(2, '0')}';
  }

  double _number(dynamic value) =>
      double.tryParse(value?.toString() ?? '') ?? 0;

  List<Map<String, dynamic>> _asMaps(dynamic value) {
    if (value is List) {
      return value
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
    }
    return [];
  }

  Future<void> _loadDetails() async {
    if (!mounted) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final results = await Future.wait([
        CreditorsApi.getCreditorDetails(
          token: widget.token,
          creditorId: widget.creditorId,
        ),
        PlatformAdminApi.getCurrentUser(token: widget.token),
      ]);

      final detailResult = results[0];
      final currentUserResponse = results[1];
      final nestedUser = currentUserResponse['user'];
      final userResult = nestedUser is Map
          ? <String, dynamic>{
              ...currentUserResponse,
              ...Map<String, dynamic>.from(nestedUser),
            }
          : currentUserResponse;

      final creditorData = detailResult['creditor'];
      if (creditorData is! Map) {
        throw Exception('The server returned invalid creditor details.');
      }

      final role = userResult['role']?.toString().toLowerCase().replaceAll(
        '_',
        '',
      );

      final canManage = !widget.readOnly && role == 'shopowner';
      final canRecordPayment =
          !widget.readOnly &&
          {'shopowner', 'branchmanager', 'teller', 'cashier'}.contains(role);

      final history = <Map<String, dynamic>>[];

      for (final transaction in _asMaps(detailResult['transactions'])) {
        history.add({
          ...transaction,
          '_kind': 'transaction',
          '_sortDate': transaction['created_at']?.toString() ?? '',
        });
      }

      for (final payment in _asMaps(detailResult['payments'])) {
        history.add({
          ...payment,
          '_kind': 'payment',
          '_sortDate': payment['created_at']?.toString() ?? '',
        });
        for (final reversal in _asMaps(payment['reversals'])) {
          history.add({
            ...reversal,
            '_kind': 'payment_reversal',
            'branch_name': payment['branch_name'],
            'payment_reference': payment['receipt_reference'],
            '_sortDate': reversal['created_at']?.toString() ?? '',
          });
        }
      }

      history.sort((a, b) {
        final dateA = DateTime.tryParse(a['_sortDate']?.toString() ?? '');
        final dateB = DateTime.tryParse(b['_sortDate']?.toString() ?? '');

        if (dateA == null && dateB == null) return 0;
        if (dateA == null) return 1;
        if (dateB == null) return -1;

        return dateB.compareTo(dateA);
      });

      List<Map<String, dynamic>> branches = [];

      if (canManage) {
        try {
          final branchResult = await PlatformAdminApi.getOwnerBranches(
            token: widget.token,
          );

          branches = _asMaps(branchResult['branches'])
              .where(
                (branch) =>
                    (branch['status']?.toString().toLowerCase() ?? 'active') ==
                    'active',
              )
              .toList();
        } catch (_) {
          // The rest of the account screen remains usable if branches fail.
        }
      } else if (canRecordPayment) {
        // Branch staff must only be offered their assigned branch. The backend
        // independently enforces this same branch restriction.
        final assignedBranch = userResult['branch'];
        final branchId =
            (userResult['branch_id'] ??
                    (assignedBranch is Map
                        ? assignedBranch['id']
                        : assignedBranch) ??
                    '')
                .toString();
        if (branchId.isNotEmpty) {
          branches = [
            {
              'id': branchId,
              'name':
                  userResult['branch_name']?.toString().trim().isNotEmpty ==
                      true
                  ? userResult['branch_name'].toString()
                  : 'Assigned branch',
              'status': 'active',
            },
          ];
        }
      }

      await OfflineStore.saveSnapshot('creditor-detail:${widget.creditorId}', {
        'creditor': Map<String, dynamic>.from(creditorData),
        'history': history,
        'branches': branches,
        'can_manage': canManage,
        'can_record_payment': canRecordPayment,
      });

      if (!mounted) return;

      setState(() {
        _creditor = Map<String, dynamic>.from(creditorData);
        _history = history;
        _canManage = canManage;
        _canRecordPayment = canRecordPayment;
        _branches = branches;
        _loading = false;
      });
    } catch (e) {
      final cached = await OfflineStore.readSnapshot(
        'creditor-detail:${widget.creditorId}',
      );
      final cachedCreditor = cached?['creditor'];
      if (cachedCreditor is Map) {
        final cachedHistory = cached?['history'];
        final cachedBranches = cached?['branches'];
        if (!mounted) return;
        setState(() {
          _creditor = Map<String, dynamic>.from(cachedCreditor);
          _history = cachedHistory is List
              ? cachedHistory
                    .whereType<Map>()
                    .map((item) => Map<String, dynamic>.from(item))
                    .toList()
              : [];
          _branches = cachedBranches is List
              ? cachedBranches
                    .whereType<Map>()
                    .map((item) => Map<String, dynamic>.from(item))
                    .toList()
              : [];
          _canManage = !widget.readOnly && cached?['can_manage'] == true;
          _canRecordPayment =
              !widget.readOnly && cached?['can_record_payment'] == true;
          _error = 'Showing saved account details';
          _loading = false;
        });
        return;
      }
      if (!mounted) return;

      setState(() {
        _error = _message(e);
        _loading = false;
      });
    }
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? _red : _green,
      ),
    );
  }

  Future<void> _editCreditor() async {
    final formKey = GlobalKey<FormState>();

    final nameController = TextEditingController(
      text: _creditor['name']?.toString() ?? '',
    );
    final phoneController = TextEditingController(
      text: _creditor['phone']?.toString() ?? '',
    );
    final emailController = TextEditingController(
      text: _creditor['email']?.toString() ?? '',
    );
    final addressController = TextEditingController(
      text: _creditor['address']?.toString() ?? '',
    );
    final limitController = TextEditingController(
      text: _creditor['credit_limit']?.toString() ?? '0.00',
    );

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Edit creditor'),
        content: SizedBox(
          width: 440,
          child: Form(
            key: formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _textField(nameController, 'Full name', requiredField: true),
                  _textField(phoneController, 'Phone number'),
                  _textField(emailController, 'Email address'),
                  _textField(addressController, 'Address', maxLines: 2),
                  _textField(
                    limitController,
                    'Credit limit',
                    requiredField: true,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    validator: (value) {
                      final amount = double.tryParse(value?.trim() ?? '');
                      if (amount == null || amount < 0) {
                        return 'Enter a valid non-negative amount.';
                      }
                      return null;
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState!.validate()) {
                Navigator.pop(dialogContext, true);
              }
            },
            child: const Text('Save changes'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);

    try {
      await CreditorsApi.updateCreditor(
        token: widget.token,
        creditorId: widget.creditorId,
        name: nameController.text,
        phone: phoneController.text,
        email: emailController.text,
        address: addressController.text,
        creditLimit: limitController.text,
      );

      await _loadDetails();
      if (mounted) _showMessage('Creditor details updated successfully.');
    } catch (e) {
      _showMessage(_message(e), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _adjustBalance() async {
    if (_branches.isEmpty) {
      _showMessage(
        'No active branches were loaded. Refresh and try again.',
        isError: true,
      );
      return;
    }

    final formKey = GlobalKey<FormState>();
    final amountController = TextEditingController();
    final reasonController = TextEditingController();
    final referenceController = TextEditingController();

    String adjustmentType = 'increase';
    String? selectedBranchId = _branches.first['id']?.toString();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Adjust outstanding balance'),
          content: SizedBox(
            width: 440,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: selectedBranchId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Branch',
                        border: OutlineInputBorder(),
                      ),
                      items: _branches.map((branch) {
                        final id = branch['id']?.toString() ?? '';
                        final name = branch['name']?.toString() ?? 'Branch';
                        return DropdownMenuItem(value: id, child: Text(name));
                      }).toList(),
                      onChanged: (value) {
                        setDialogState(() => selectedBranchId = value);
                      },
                      validator: (value) =>
                          value == null ? 'Select a branch.' : null,
                    ),
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      initialValue: adjustmentType,
                      decoration: const InputDecoration(
                        labelText: 'Adjustment',
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'increase',
                          child: Text('Increase amount owed'),
                        ),
                        DropdownMenuItem(
                          value: 'decrease',
                          child: Text('Decrease amount owed'),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setDialogState(() => adjustmentType = value);
                        }
                      },
                    ),
                    const SizedBox(height: 14),
                    _textField(
                      amountController,
                      'Amount',
                      requiredField: true,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      validator: (value) {
                        final amount = double.tryParse(value?.trim() ?? '');
                        if (amount == null || amount <= 0) {
                          return 'Enter an amount greater than zero.';
                        }
                        if (adjustmentType == 'decrease' &&
                            amount >
                                _number(_creditor['outstanding_balance'])) {
                          return 'Cannot exceed the outstanding balance.';
                        }
                        return null;
                      },
                    ),
                    _textField(
                      reasonController,
                      'Reason for adjustment',
                      requiredField: true,
                      maxLines: 2,
                    ),
                    _textField(referenceController, 'Reference (optional)'),
                    const SizedBox(height: 8),
                    Text(
                      'This adjustment will be recorded in the creditor history.',
                      style: TextStyle(
                        fontSize: 12,
                        color: context.appColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (formKey.currentState!.validate()) {
                  Navigator.pop(dialogContext, true);
                }
              },
              child: const Text('Apply adjustment'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted || selectedBranchId == null) return;

    setState(() => _busy = true);

    try {
      await CreditorsApi.adjustCreditorBalance(
        token: widget.token,
        creditorId: widget.creditorId,
        branchId: selectedBranchId!,
        adjustmentType: adjustmentType,
        amount: amountController.text.trim(),
        reason: reasonController.text.trim(),
        reference: referenceController.text.trim(),
      );

      await _loadDetails();
      if (mounted) _showMessage('Balance adjustment recorded successfully.');
    } catch (e) {
      _showMessage(_message(e), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recordPayment() async {
    if (!_canRecordPayment) {
      _showMessage(
        'You are not authorised to record creditor payments.',
        isError: true,
      );
      return;
    }

    final outstanding = _number(_creditor['outstanding_balance']);

    if (_branches.isEmpty) {
      _showMessage(
        'No active branches were loaded. Refresh and try again.',
        isError: true,
      );
      return;
    }

    final details = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) =>
          _CreditorPaymentDialog(outstanding: outstanding, branches: _branches),
    );

    if (details == null || !mounted) return;

    setState(() => _busy = true);
    try {
      final eventId = TransactionSyncService.newEventId();
      final paymentPayload = <String, dynamic>{
        'client_event_id': eventId,
        'client_created_at': DateTime.now().toUtc().toIso8601String(),
        'creditor_id': widget.creditorId,
        'branch_id': details['branch_id']!,
        'amount': details['amount']!,
        'payment_method': details['payment_method']!,
        'receipt_reference': details['reference'] ?? '',
        'notes': details['notes'] ?? '',
      };
      final outcome =
          await ReceiptDispatcher.submitAndDispatch<
            ({Map<String, dynamic> result, bool queuedOffline})
          >(
            submitTransaction: () async {
              late Map<String, dynamic> result;
              var queuedOffline = false;
              try {
                result = await CreditorsApi.recordPayment(
                  token: widget.token,
                  creditorId: widget.creditorId,
                  branchId: details['branch_id']!,
                  amount: details['amount']!,
                  paymentMethod: details['payment_method']!,
                  receiptReference: details['reference'] ?? '',
                  notes: details['notes'] ?? '',
                  clientEventId: eventId,
                  clientCreatedAt: paymentPayload['client_created_at']!
                      .toString(),
                );
              } catch (error) {
                if (!_isNetworkError(error)) rethrow;
                queuedOffline = true;
                await TransactionSyncService.enqueue(
                  eventType: 'credit_payment',
                  actorUsername: await LocalAuthService.activeUsername() ?? '',
                  payload: paymentPayload,
                  eventId: eventId,
                );
                final amount = _number(details['amount']);
                final balanceAfter = outstanding - amount;
                final updatedCreditor = <String, dynamic>{
                  ..._creditor,
                  'outstanding_balance': balanceAfter.toStringAsFixed(2),
                  'available_credit':
                      (_number(_creditor['available_credit']) + amount)
                          .toStringAsFixed(2),
                };
                final localPayment = <String, dynamic>{
                  '_kind': 'payment',
                  '_sortDate': DateTime.now().toIso8601String(),
                  'created_at': paymentPayload['client_created_at'],
                  'client_created_at': paymentPayload['client_created_at'],
                  'amount': details['amount'],
                  'payment_method': details['payment_method'],
                  'receipt_reference': details['reference']?.isNotEmpty == true
                      ? details['reference']
                      : 'OFF-${eventId.substring(0, 8).toUpperCase()}',
                  'notes': details['notes'] ?? '',
                  'local_pending': true,
                };
                setState(() {
                  _creditor = updatedCreditor;
                  _history.insert(0, localPayment);
                });
                result = {
                  'message': 'Payment saved offline and is pending sync.',
                  'payment_id': eventId,
                  'creditor': updatedCreditor,
                };
                await OfflineStore.saveSnapshot(
                  'creditor-detail:${widget.creditorId}',
                  {'creditor': updatedCreditor, 'history': _history},
                );
              }
              return (result: result, queuedOffline: queuedOffline);
            },
            printerConnected: () => PrinterService.isConnected,
            transactionStatus: (completed) =>
                completed.result['message']?.toString() ??
                'Creditor payment recorded successfully.',
            notify: (message) {
              if (mounted) _showMessage(message);
            },
            printReceipt: (completed) async {
              final result = completed.result;
              final creditor = result['creditor'] is Map
                  ? Map<String, dynamic>.from(result['creditor'] as Map)
                  : <String, dynamic>{};
              final branch = _branches.firstWhere(
                (item) => item['id']?.toString() == details['branch_id'],
                orElse: () => <String, dynamic>{},
              );
              await PrinterService.printCreditorPaymentReceipt(
                creditorName: _creditor['name']?.toString() ?? 'Creditor',
                receiptReference:
                    details['reference']?.trim().isNotEmpty == true
                    ? details['reference']!.trim()
                    : result['payment_id']?.toString() ?? 'Payment',
                amount: details['amount']!,
                paymentMethod: details['payment_method']!,
                branchName: branch['name']?.toString() ?? 'Branch',
                balance: creditor['outstanding_balance']?.toString(),
                balanceEstimated: completed.queuedOffline,
                token: widget.token,
                branchId: details['branch_id'],
                tellerName: await LocalAuthService.activeUsername(),
              );
            },
          );
      if (!outcome.queuedOffline) unawaited(_loadDetails());
    } catch (e) {
      _showMessage(_message(e), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reversePayment(Map<String, dynamic> payment) async {
    if (!_canManage || _busy) return;
    final remaining = _number(payment['remaining_reversible_amount']);
    if (remaining <= 0) return;

    final amountController = TextEditingController(
      text: remaining.toStringAsFixed(2),
    );
    final reasonController = TextEditingController();
    final details = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reverse creditor payment?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Payment ${payment['receipt_reference']?.toString().isNotEmpty == true ? payment['receipt_reference'] : payment['id']} '
              'has ${_money(remaining)} remaining reversible.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: amountController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Amount to reverse'),
            ),
            TextField(
              controller: reasonController,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Reversal reason'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final amount = _number(amountController.text);
              final reason = reasonController.text.trim();
              if (amount <= 0 || amount > remaining || reason.length < 5) {
                return;
              }
              Navigator.pop(dialogContext, {
                'amount': amount.toStringAsFixed(2),
                'reason': reason,
              });
            },
            child: const Text('Confirm reversal'),
          ),
        ],
      ),
    );
    amountController.dispose();
    reasonController.dispose();
    if (details == null || !mounted) return;

    setState(() => _busy = true);
    try {
      final result = await CreditorsApi.reversePayment(
        token: widget.token,
        paymentId: payment['id'].toString(),
        amount: details['amount']!,
        reason: details['reason']!,
        clientEventId: TransactionSyncService.newEventId(),
      );
      await _loadDetails();
      if (mounted) {
        _showMessage(
          result['message']?.toString() ?? 'Payment reversal recorded.',
        );
      }
    } catch (error) {
      _showMessage(_message(error), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _archiveCreditor() async {
    final balance = _number(_creditor['outstanding_balance']);

    if (balance != 0) {
      _showMessage(
        'This account still has an outstanding balance. '
        'It cannot be archived yet.',
        isError: true,
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Archive creditor?'),
        content: Text(
          'Archive ${_creditor['name'] ?? 'this creditor'}? '
          'The account will no longer be active, but its history will be kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _red),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Archive account'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);

    try {
      await CreditorsApi.archiveCreditor(
        token: widget.token,
        creditorId: widget.creditorId,
      );

      if (!mounted) return;

      _showMessage('Creditor account archived.');
      Navigator.pop(context, true);
    } catch (e) {
      _showMessage(_message(e), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _textField(
    TextEditingController controller,
    String label, {
    bool requiredField = false,
    int maxLines = 1,
    TextInputType? keyboardType,
    String? Function(String?)? validator,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        controller: controller,
        maxLines: maxLines,
        keyboardType: keyboardType,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        validator:
            validator ??
            (requiredField
                ? (value) => value == null || value.trim().isEmpty
                      ? 'This field is required.'
                      : null
                : null),
      ),
    );
  }

  Widget _informationRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 135,
            child: Text(
              label,
              style: TextStyle(color: context.appColors.muted),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? '—' : value,
              style: TextStyle(color: _ink, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryCard(String title, String value, IconData icon) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: context.appColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(icon, color: _blue, size: 28),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: context.appColors.muted,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    value,
                    style: TextStyle(
                      color: _ink,
                      fontSize: 19,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryItem(Map<String, dynamic> item) {
    final isPayment = item['_kind'] == 'payment';
    final isPaymentReversal = item['_kind'] == 'payment_reversal';
    final type = item['type']?.toString() ?? '';
    final amount = _number(item['amount']);

    final isDecrease =
        type == 'credit_adjustment' ||
        type == 'sale_return' ||
        type == 'debit_adjustment_reversal';

    final positive = isPayment || isDecrease;
    final color = positive ? _green : _red;
    final sign = positive ? '−' : '+';

    final title = isPaymentReversal
        ? 'Payment reversal'
        : isPayment
        ? 'Payment received'
        : (item['type_display']?.toString().isNotEmpty == true
              ? item['type_display'].toString()
              : type.replaceAll('_', ' '));

    final displayDate = _formatDateTime(item['created_at']);
    final acceptedDate = _formatDateTime(item['server_accepted_at']);

    final description = isPaymentReversal
        ? [
            item['reference']?.toString(),
            item['payment_reference']?.toString(),
            item['reason']?.toString(),
          ].where((part) => part != null && part.trim().isNotEmpty).join(' • ')
        : isPayment
        ? [
            item['payment_method']?.toString(),
            item['receipt_reference']?.toString(),
            item['notes']?.toString(),
          ].where((part) => part != null && part.trim().isNotEmpty).join(' • ')
        : [
            item['description']?.toString(),
            item['reference']?.toString(),
          ].where((part) => part != null && part.trim().isNotEmpty).join(' • ');

    final transfer = item['stock_transfer'] is Map
        ? Map<String, dynamic>.from(item['stock_transfer'] as Map)
        : null;
    final leading = CircleAvatar(
      backgroundColor: color.withValues(alpha: 0.10),
      child: Icon(
        isPayment || isPaymentReversal
            ? Icons.payments_outlined
            : Icons.receipt_long_outlined,
        color: color,
      ),
    );
    final subtitle = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (item['branch_name'] != null) Text(item['branch_name'].toString()),
        if (description.isNotEmpty) Text(description),
        if (displayDate.isNotEmpty && item['client_created_at'] != null)
          Text('Device time claimed: $displayDate'),
        if (displayDate.isNotEmpty &&
            item['client_created_at'] == null &&
            acceptedDate.isEmpty)
          Text('Recorded time (source unavailable): $displayDate'),
        if (acceptedDate.isNotEmpty) Text('Accepted by server: $acceptedDate'),
      ],
    );
    final amountWidget = Text(
      '$sign${_money(amount).replaceFirst('\$', '')}',
      style: TextStyle(color: color, fontWeight: FontWeight.bold),
    );

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: context.appColors.border),
      ),
      child: transfer == null
          ? ListTile(
              leading: leading,
              title: Text(
                title,
                style: TextStyle(
                  color: _ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: subtitle,
              trailing:
                  isPayment &&
                      _canManage &&
                      _number(item['remaining_reversible_amount']) > 0
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        amountWidget,
                        IconButton(
                          tooltip: 'Reverse payment',
                          onPressed: _busy ? null : () => _reversePayment(item),
                          icon: Icon(Icons.undo, color: _red),
                        ),
                      ],
                    )
                  : amountWidget,
            )
          : ExpansionTile(
              leading: leading,
              title: Text(
                'Stock Transfer · ${transfer['reference'] ?? ''}',
                style: TextStyle(
                  color: _ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: subtitle,
              trailing: amountWidget,
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Source branch: ${transfer['source_branch'] ?? ''}'),
                      Text('Responsible: ${transfer['performed_by'] ?? ''}'),
                      if (transfer['reason']?.toString().isNotEmpty == true)
                        Text('Reason: ${transfer['reason']}'),
                      if (transfer['balance_before'] != null)
                        Text(
                          'Previous balance: '
                          '${_money(transfer['balance_before'])}',
                        ),
                      Text('Amount added: ${_money(transfer['total_cost'])}'),
                      if (transfer['balance_after'] != null)
                        Text(
                          'Resulting balance: '
                          '${_money(transfer['balance_after'])}',
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: 520,
                    child: Table(
                      columnWidths: const {
                        0: FlexColumnWidth(2),
                        1: FlexColumnWidth(1),
                        2: FlexColumnWidth(1),
                        3: FlexColumnWidth(1),
                      },
                      children: [
                        const TableRow(
                          children: [
                            Padding(
                              padding: EdgeInsets.symmetric(vertical: 6),
                              child: Text(
                                'Product',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            Text(
                              'Quantity',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            Text(
                              'Cost Price',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            Text(
                              'Total Value',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        for (final raw
                            in (transfer['items'] is List
                                ? transfer['items'] as List
                                : const <dynamic>[]))
                          if (raw is Map)
                            TableRow(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 5,
                                  ),
                                  child: Text(
                                    raw['product_name']?.toString() ?? '',
                                  ),
                                ),
                                Text(
                                  raw['quantity'] == null
                                      ? ''
                                      : ClickCircuitFormatters.stock(
                                          raw['quantity'],
                                        ),
                                ),
                                Text(_money(raw['unit_cost_price'])),
                                Text(_money(raw['total_cost'])),
                              ],
                            ),
                        TableRow(
                          children: [
                            const Padding(
                              padding: EdgeInsets.only(top: 8),
                              child: Text(
                                'Total',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            const SizedBox.shrink(),
                            const SizedBox.shrink(),
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                _money(transfer['total_cost']),
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildContent() {
    final name = _creditor['name']?.toString() ?? 'Creditor';
    final balance = _number(_creditor['outstanding_balance']);
    final limit = _number(_creditor['credit_limit']);
    final available = _number(_creditor['available_credit']);
    final active = _creditor['active'] == true;

    return RefreshIndicator(
      onRefresh: _loadDetails,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            elevation: 0,
            color: context.appColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: context.appColors.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 27,
                        backgroundColor: context.appColors.blueTint,
                        child: Icon(
                          Icons.person_outline,
                          color: _blue,
                          size: 30,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              style: TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.bold,
                                color: _ink,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              active ? 'Active account' : 'Archived account',
                              style: TextStyle(
                                color: active ? _green : _red,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _informationRow(
                    'Phone',
                    _creditor['phone']?.toString() ?? '',
                  ),
                  _informationRow(
                    'Email',
                    _creditor['email']?.toString() ?? '',
                  ),
                  _informationRow(
                    'Address',
                    _creditor['address']?.toString() ?? '',
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 520;
              final cards = [
                _summaryCard(
                  balance < 0 ? 'Customer credit' : 'Outstanding balance',
                  _money(balance.abs()),
                  Icons.account_balance_wallet_outlined,
                ),
                _summaryCard(
                  'Credit limit',
                  _money(limit),
                  Icons.credit_card_outlined,
                ),
                _summaryCard(
                  'Available credit',
                  _money(available),
                  Icons.check_circle_outline,
                ),
              ];

              if (compact) {
                return Column(
                  children: cards
                      .map(
                        (card) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: card,
                        ),
                      )
                      .toList(),
                );
              }

              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: cards
                    .map(
                      (card) => Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: card,
                        ),
                      ),
                    )
                    .toList(),
              );
            },
          ),
          if (_canRecordPayment) ...[
            const SizedBox(height: 12),
            Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: context.appColors.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Icon(
                      Icons.payments_outlined,
                      color: _green,
                      size: 28,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Record payment',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: _ink,
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Record a payment against this outstanding balance. Branch staff can only record payments for their assigned branch.',
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _busy ? null : _recordPayment,
                      icon: const Icon(Icons.add_card),
                      label: const Text('Payment'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_canManage) ...[
            const SizedBox(height: 12),
            Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: context.appColors.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Shopowner management',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _editCreditor,
                          icon: const Icon(Icons.edit_outlined),
                          label: const Text('Edit details'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _adjustBalance,
                          icon: const Icon(Icons.tune),
                          label: const Text('Adjust balance'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy || !active ? null : _archiveCreditor,
                          icon: const Icon(Icons.archive_outlined),
                          label: const Text('Archive account'),
                        ),
                      ],
                    ),
                    if (_busy) ...[
                      const SizedBox(height: 12),
                      const LinearProgressIndicator(),
                    ],
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 20),
          Text(
            'Transaction history',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.bold,
              color: _ink,
            ),
          ),
          const SizedBox(height: 10),
          if (_history.isEmpty)
            Card(
              elevation: 0,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Icon(
                      Icons.history,
                      size: 38,
                      color: context.appColors.border,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'No transactions or payments recorded yet.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            )
          else
            ..._history.map(_buildHistoryItem),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.appColors.background,
      appBar: AppBar(
        title: const Text('Creditor details'),
        backgroundColor: context.appColors.surface,
        foregroundColor: _ink,
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading || _busy ? null : _loadDetails,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline, size: 42, color: _red),
                    const SizedBox(height: 12),
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _loadDetails,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Try again'),
                    ),
                  ],
                ),
              ),
            )
          : _buildContent(),
    );
  }
}

class _CreditorPaymentDialog extends StatefulWidget {
  final double outstanding;
  final List<Map<String, dynamic>> branches;
  const _CreditorPaymentDialog({
    required this.outstanding,
    required this.branches,
  });
  @override
  State<_CreditorPaymentDialog> createState() => _CreditorPaymentDialogState();
}

class _CreditorPaymentDialogState extends State<_CreditorPaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  final _notes = TextEditingController();
  late String? _branchId;
  String _method = 'cash';

  @override
  void initState() {
    super.initState();
    _branchId = widget.branches.first['id']?.toString();
  }

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    _notes.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(context, <String, String>{
      'branch_id': _branchId!,
      'amount': _amount.text.trim(),
      'payment_method': _method,
      'reference': _reference.text.trim(),
      'notes': _notes.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Record creditor payment'),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.outstanding < 0
                      ? 'Customer credit available: ${ClickCircuitFormatters.money(-widget.outstanding)}'
                      : 'Outstanding balance: ${ClickCircuitFormatters.money(widget.outstanding)}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: _branchId,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Branch receiving payment',
                  border: OutlineInputBorder(),
                ),
                items: widget.branches
                    .map(
                      (branch) => DropdownMenuItem<String>(
                        value: branch['id'].toString(),
                        child: Text((branch['name'] ?? 'Branch').toString()),
                      ),
                    )
                    .toList(),
                onChanged: (value) => setState(() => _branchId = value),
                validator: (value) =>
                    value == null || value.isEmpty ? 'Select a branch.' : null,
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Payment amount',
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  final amount = double.tryParse(value?.trim() ?? '');
                  if (amount == null || amount <= 0) {
                    return 'Enter an amount greater than zero.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: _method,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Payment method',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 'cash', child: Text('Cash')),
                  DropdownMenuItem(
                    value: 'bank_transfer',
                    child: Text('Bank transfer'),
                  ),
                  DropdownMenuItem(
                    value: 'mobile_money',
                    child: Text('Mobile money'),
                  ),
                  DropdownMenuItem(value: 'card', child: Text('Card')),
                  DropdownMenuItem(value: 'other', child: Text('Other')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _method = value);
                },
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _reference,
                decoration: const InputDecoration(
                  labelText: 'Receipt/reference (optional)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _notes,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Notes (optional)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton.icon(
        onPressed: _submit,
        icon: const Icon(Icons.payments_outlined),
        label: const Text('Record payment'),
      ),
    ],
  );
}
