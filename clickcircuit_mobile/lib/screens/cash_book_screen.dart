import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';

import '../services/cash_book_api.dart';
import '../services/transaction_sync_service.dart';
import '../utils/clickcircuit_formatters.dart';

class CashBookScreen extends StatefulWidget {
  final String token;
  final String username;
  final String branchId;
  final String branchName;

  const CashBookScreen({
    super.key,
    required this.token,
    required this.username,
    required this.branchId,
    required this.branchName,
  });

  @override
  State<CashBookScreen> createState() => _CashBookScreenState();
}

class _CashBookScreenState extends State<CashBookScreen> {
  Map<String, dynamic>? _data;
  String? _error;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await CashBookApi.getBranch(
        token: widget.token,
        branchId: widget.branchId,
      );
      if (!mounted) return;
      setState(() => _data = result);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = ClickCircuitErrorHandler.message(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Map<String, dynamic>? get _position {
    final rows = _data?['cash_available_branches'];
    if (rows is List && rows.isNotEmpty && rows.first is Map) {
      return Map<String, dynamic>.from(rows.first as Map);
    }
    return null;
  }

  String _money(dynamic value) => ClickCircuitFormatters.money(value);

  Future<Map<String, String>?> _amountDialog({required bool count}) async {
    var amount = '';
    var note = '';
    var direction = 'cash_in';
    String? validation;
    return showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(
            count ? 'Count physical cash' : 'Record a cash adjustment',
          ),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    count
                        ? 'Enter the physical cash you have counted at this branch now. '
                              'This becomes the new starting balance; previous cash movements '
                              'will not be added again.'
                        : 'Use this only for cash entering or leaving the branch that '
                              'has NOT already been recorded as a sale, creditor payment, '
                              'expense, or drawing.',
                  ),
                  const SizedBox(height: 12),
                  if (!count) ...[
                    DropdownButtonFormField<String>(
                      initialValue: direction,
                      decoration: const InputDecoration(labelText: 'Direction'),
                      items: const [
                        DropdownMenuItem(
                          value: 'cash_in',
                          child: Text('Cash in'),
                        ),
                        DropdownMenuItem(
                          value: 'cash_out',
                          child: Text('Cash out'),
                        ),
                      ],
                      onChanged: (value) =>
                          setDialogState(() => direction = value ?? 'cash_in'),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextFormField(
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Amount (USD)',
                      prefixText: 'USD ',
                    ),
                    onChanged: (value) => amount = value.trim(),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    maxLines: 2,
                    decoration: InputDecoration(
                      labelText: count
                          ? 'Count notes (optional)'
                          : 'Reason (required)',
                    ),
                    onChanged: (value) => note = value.trim(),
                  ),
                  if (validation != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      validation!,
                      style: TextStyle(color: context.appColors.danger),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final number = double.tryParse(amount);
                if (number == null ||
                    !number.isFinite ||
                    number < 0 ||
                    (!count && number == 0)) {
                  setDialogState(
                    () => validation = count
                        ? 'Enter a valid cash count, zero or greater.'
                        : 'Enter an amount greater than zero.',
                  );
                  return;
                }
                if (!count && note.isEmpty) {
                  setDialogState(
                    () => validation = 'Enter the reason for this adjustment.',
                  );
                  return;
                }
                Navigator.of(dialogContext).pop({
                  'amount': number.toStringAsFixed(2),
                  'note': note,
                  'direction': direction,
                });
              },
              child: Text(count ? 'Continue' : 'Record adjustment'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _recordCount() async {
    if (_saving) return;
    final entry = await _amountDialog(count: true);
    if (entry == null || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm new cash baseline'),
        content: Text(
          'You counted ${_money(entry['amount'])} in ${widget.branchName}. '
          'This will replace the previous cash baseline, not add to it. '
          'Have all pending offline transactions been synchronized?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Confirm cash count'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final eventId = TransactionSyncService.newEventId();
    final payload = {
      'action': 'count',
      'branch_id': widget.branchId,
      'amount': entry['amount']!,
      'notes': entry['note'] ?? '',
    };
    await _save(
      () => CashBookApi.recordCount(
        token: widget.token,
        branchId: widget.branchId,
        amount: entry['amount']!,
        notes: entry['note'] ?? '',
        eventId: eventId,
      ),
      'Cash count recorded.',
      eventId: eventId,
      payload: payload,
    );
  }

  Future<void> _recordAdjustment() async {
    if (_saving) return;
    final entry = await _amountDialog(count: false);
    if (entry == null || !mounted) return;
    final eventId = TransactionSyncService.newEventId();
    final payload = {
      'action': 'adjust',
      'branch_id': widget.branchId,
      'amount': entry['amount']!,
      'direction': entry['direction']!,
      'reason': entry['note']!,
    };
    await _save(
      () => CashBookApi.recordAdjustment(
        token: widget.token,
        branchId: widget.branchId,
        amount: entry['amount']!,
        direction: entry['direction']!,
        reason: entry['note']!,
        eventId: eventId,
      ),
      'Cash adjustment recorded.',
      eventId: eventId,
      payload: payload,
    );
  }

  Future<void> _save(
    Future<Map<String, dynamic>> Function() action,
    String success, {
    required String eventId,
    required Map<String, dynamic> payload,
  }) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await action();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(success)));
      await _refresh();
    } catch (error) {
      if (!mounted) return;
      if (ClickCircuitErrorHandler.isTransactionOutcomeUnknown(error)) {
        try {
          await TransactionSyncService.enqueue(
            eventType: 'cash_book',
            actorUsername: widget.username,
            payload: payload,
            eventId: eventId,
          );
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Saved offline and pending sync.')),
          );
        } catch (queueError, stackTrace) {
          if (!mounted) return;
          ClickCircuitErrorHandler.log(
            'cash book retry could not be queued',
            queueError,
            stackTrace: stackTrace,
          );
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '${ClickCircuitErrorHandler.transactionUnknownMessage}\n'
                '${ClickCircuitErrorHandler.message(queueError)}',
              ),
            ),
          );
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _metric(String label, dynamic amount) => Card(
    elevation: 0,
    child: ListTile(
      title: Text(label),
      trailing: Text(
        _money(amount),
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final position = _position;
    final tracked = position?['status'] == 'tracked';
    final amounts = _data?['recent_cash_adjustments'];
    final counts = _data?['recent_cash_counts'];
    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.branchName} cash book'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading || _saving ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading && _data == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        _error!,
                        style: TextStyle(color: context.appColors.danger),
                      ),
                    ),
                  Card(
                    elevation: 0,
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Cash Available Now',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            tracked
                                ? _money(position?['cash_available_now'])
                                : 'Not tracked',
                            style: const TextStyle(
                              fontSize: 27,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            tracked
                                ? 'Server-tracked balance; excludes unsynced transactions and unrecorded cash movement.'
                                : 'Record a physical cash count to start tracking this branch.',
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _saving ? null : _recordCount,
                        icon: const Icon(Icons.fact_check_outlined),
                        label: const Text('Count physical cash'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _saving || !tracked
                            ? null
                            : _recordAdjustment,
                        icon: const Icon(Icons.add_card_outlined),
                        label: const Text('Cash adjustment'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (tracked) ...[
                    const Text(
                      'Since the last cash count',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    _metric('Cash counted', position?['counted_cash']),
                    _metric('Cash sales', position?['cash_sales_since_count']),
                    _metric(
                      'Cash creditor repayments',
                      position?['cash_repayments_since_count'],
                    ),
                    _metric(
                      'Expenses and drawings',
                      position?['cash_outs_since_count'],
                    ),
                    _metric(
                      'Other cash movement (net)',
                      position?['cash_adjustments_net_since_count'],
                    ),
                    const SizedBox(height: 18),
                  ],
                  if (counts is List && counts.isNotEmpty) ...[
                    const Text(
                      'Recent physical cash counts',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    for (final item in counts.whereType<Map>())
                      ListTile(
                        title: Text(_money(item['amount'])),
                        subtitle: Text(
                          [
                            if (item['client_created_at'] != null)
                              'Device time (unverified): ${item['client_created_at']}',
                            if (item['server_accepted_at'] != null)
                              'Accepted by server: ${item['server_accepted_at']}',
                            if (item['client_created_at'] == null &&
                                item['server_accepted_at'] == null)
                              'Legacy recorded time (source unknown): ${item['occurred_at'] ?? ''}',
                          ].join('\n'),
                        ),
                      ),
                    const SizedBox(height: 12),
                  ],
                  if (amounts is List && amounts.isNotEmpty) ...[
                    const Text(
                      'Recent cash adjustments',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    for (final item in amounts.whereType<Map>())
                      ListTile(
                        leading: Icon(
                          item['direction'] == 'cash_in'
                              ? Icons.add_circle_outline
                              : Icons.remove_circle_outline,
                        ),
                        title: Text(
                          '${item['direction'] == 'cash_in' ? 'Cash in' : 'Cash out'}  '
                          '${_money(item['amount'])}',
                        ),
                        subtitle: Text(
                          [
                            item['reason']?.toString() ?? '',
                            if (item['client_created_at'] != null)
                              'Device time (unverified): ${item['client_created_at']}',
                            if (item['server_accepted_at'] != null)
                              'Accepted by server: ${item['server_accepted_at']}',
                            if (item['client_created_at'] == null &&
                                item['server_accepted_at'] == null)
                              'Legacy recorded time (source unknown): ${item['occurred_at'] ?? ''}',
                          ].where((line) => line.isNotEmpty).join('\n'),
                        ),
                      ),
                  ],
                ],
              ),
            ),
    );
  }
}
