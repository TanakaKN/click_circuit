import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';

import '../services/platform_admin_api.dart';
import '../services/sales_records_api.dart';
import '../utils/clickcircuit_formatters.dart';

/// Server-backed records only. Reversals require an online connection.
class SalesRecordsScreen extends StatefulWidget {
  final String token;
  const SalesRecordsScreen({super.key, required this.token});

  @override
  State<SalesRecordsScreen> createState() => _SalesRecordsScreenState();
}

class _SalesRecordsScreenState extends State<SalesRecordsScreen> {
  final _itemController = TextEditingController();
  DateTime _startDate = DateUtils.dateOnly(DateTime.now());
  DateTime _endDate = DateUtils.dateOnly(DateTime.now());
  bool _loading = true;
  bool _reversing = false;
  String? _error;
  List<Map<String, dynamic>> _sales = [];
  List<Map<String, dynamic>> _branches = [];
  String _branchId = '';
  String _paymentMethod = '';
  String _status = '';
  String _activeItemFilter = '';
  int _page = 1;
  int _count = 0;
  int _pageSize = 50;

  @override
  void initState() {
    super.initState();
    _loadBranches();
    _load();
  }

  @override
  void dispose() {
    _itemController.dispose();
    super.dispose();
  }

  String _date(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  String _friendlyDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/'
      '${date.month.toString().padLeft(2, '0')}/${date.year}';

  String _money(dynamic amount) => ClickCircuitFormatters.money(amount);

  // Display whole-unit quantities, without altering inventory or sale data.
  String _quantity(dynamic value) {
    final number = num.tryParse(value?.toString() ?? '');
    if (number == null || !number.isFinite) return '—';
    return ClickCircuitFormatters.stock(number);
  }

  String _when(dynamic value) {
    final date = DateTime.tryParse('$value')?.toLocal();
    if (date == null) return '';
    return '${_friendlyDate(date)} '
        '${date.hour.toString().padLeft(2, '0')}:'
        '${date.minute.toString().padLeft(2, '0')}';
  }

  List<Map<String, dynamic>> _maps(dynamic raw) => raw is List
      ? raw
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList()
      : [];

  Future<void> _loadBranches() async {
    try {
      final result = await PlatformAdminApi.getOwnerBranches(
        token: widget.token,
      );
      final branches = _maps(result['branches'] ?? result['results']);
      if (mounted) setState(() => _branches = branches);
    } catch (_) {
      // The sales list still works without optional branch names.
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await SalesRecordsApi.getSales(
        token: widget.token,
        startDate: _date(_startDate),
        endDate: _date(_endDate),
        branchId: _branchId,
        productName: _activeItemFilter,
        paymentMethod: _paymentMethod,
        status: _status,
        page: _page,
      );
      if (!mounted) return;
      setState(() {
        _sales = _maps(result['results']);
        _count = int.tryParse('${result['count']}') ?? 0;
        _pageSize = int.tryParse('${result['page_size']}') ?? 50;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(error);
        _loading = false;
      });
    }
  }

  Future<void> _selectDates() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _startDate, end: _endDate),
    );
    if (range == null || !mounted) return;
    setState(() {
      _startDate = range.start;
      _endDate = range.end;
      _page = 1;
    });
    await _load();
  }

  Future<void> _today() async {
    final now = DateUtils.dateOnly(DateTime.now());
    setState(() {
      _startDate = now;
      _endDate = now;
      _page = 1;
    });
    await _load();
  }

  Future<void> _reverse(Map<String, dynamic> sale) async {
    if (_reversing || sale['status'] == 'reversed') return;
    final isCash = sale['payment_method'] == 'cash';
    String reason = '';
    bool refundConfirmed = false;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Reverse this entire sale?'),
          content: SizedBox(
            width: 450,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${sale['receipt_number']} · ${_money(sale['total'])}'),
                  const SizedBox(height: 8),
                  Text(
                    isCash
                        ? 'All sold items will return to stock. Sales and profit will be reduced. Confirm you have returned the cash to the customer.'
                        : 'All sold items will return to stock. Sales and the unpaid creditor balance will be reduced. Existing repayments will not be erased.',
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    maxLength: 500,
                    maxLines: 3,
                    onChanged: (value) => update(() => reason = value),
                    decoration: const InputDecoration(
                      labelText: 'Reason for reversal (required)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (isCash)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'I confirm the full cash refund was paid.',
                      ),
                      value: refundConfirmed,
                      onChanged: (value) =>
                          update(() => refundConfirmed = value ?? false),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed:
                  reason.trim().length < 5 || (isCash && !refundConfirmed)
                  ? null
                  : () => Navigator.of(dialogContext).pop(true),
              child: const Text('Reverse sale'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _reversing = true);
    try {
      await SalesRecordsApi.reverseSale(
        token: widget.token,
        saleId: sale['id'].toString(),
        reason: reason,
        cashRefundConfirmed: refundConfirmed,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Sale reversed; stock and records updated.'),
        ),
      );
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
        );
      }
    } finally {
      if (mounted) setState(() => _reversing = false);
    }
  }

  Widget _saleCard(Map<String, dynamic> sale) {
    final isReversed = sale['status'] == 'reversed';
    final items = _maps(sale['items']);
    final info = sale['reversal'];
    final reversal = info is Map ? Map<String, dynamic>.from(info) : null;
    final creditorSuffix = sale['creditor_name'] == null
        ? ''
        : ' · Creditor: ${sale['creditor_name']}';
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${sale['receipt_number'] ?? 'Receipt'} · ${_money(sale['total'])}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                ),
                Chip(
                  label: Text(
                    isReversed
                        ? 'REVERSED'
                        : '${sale['payment_method'] ?? ''}'.toUpperCase(),
                  ),
                  visualDensity: VisualDensity.compact,
                  backgroundColor: isReversed
                      ? context.appColors.redTint
                      : context.appColors.blueTint,
                ),
              ],
            ),
            Text('${sale['branch_name'] ?? ''}'),
            if (sale['client_created_at'] != null)
              Text(
                'Device time (unverified): '
                '${_when(sale['client_created_at'])}',
              ),
            if (sale['server_accepted_at'] != null)
              Text(
                'Accepted by server: '
                '${_when(sale['server_accepted_at'])}',
              ),
            if (sale['client_created_at'] == null &&
                sale['server_accepted_at'] == null)
              Text(
                'Legacy recorded time (source unknown): '
                '${_when(sale['occurred_at'])}',
              ),
            Text('Sold by ${sale['cashier'] ?? 'Unknown'}$creditorSuffix'),
            const SizedBox(height: 8),
            for (final item in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(
                  '${item['product_name'] ?? 'Item'}  × ${_quantity(item['quantity'])}  · ${_money(item['line_total'])}',
                ),
              ),
            if (isReversed && reversal != null) ...[
              const SizedBox(height: 8),
              Text(
                'Reversed ${_when(reversal['reversed_at'])} · ${reversal['reversed_by'] ?? ''}',
                style: TextStyle(color: context.appColors.danger),
              ),
              Text('Reason: ${reversal['reason'] ?? ''}'),
            ] else ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  onPressed: _loading || _reversing
                      ? null
                      : () => _reverse(sale),
                  icon: const Icon(Icons.undo_rounded),
                  label: const Text('Reverse'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: context.appColors.danger,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Sales Records'),
      actions: [
        IconButton(
          tooltip: 'Refresh sales',
          onPressed: _loading || _reversing ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _loading ? null : _today,
                        icon: const Icon(Icons.today),
                        label: const Text('Today'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: OutlinedButton.icon(
                        onPressed: _loading ? null : _selectDates,
                        icon: const Icon(Icons.date_range),
                        label: Text(
                          '${_friendlyDate(_startDate)} – ${_friendlyDate(_endDate)}',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _itemController,
                  onSubmitted: (_) {
                    _activeItemFilter = _itemController.text.trim();
                    _page = 1;
                    _load();
                  },
                  decoration: InputDecoration(
                    labelText: 'Search by item name',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: 'Apply item filter',
                      onPressed: () {
                        _activeItemFilter = _itemController.text.trim();
                        _page = 1;
                        _load();
                      },
                      icon: const Icon(Icons.search),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _branchId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Branch',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          const DropdownMenuItem(
                            value: '',
                            child: Text('All branches'),
                          ),
                          ..._branches.map(
                            (b) => DropdownMenuItem(
                              value: b['id'].toString(),
                              child: Text(
                                '${b['name']}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                        onChanged: (value) {
                          setState(() {
                            _branchId = value ?? '';
                            _page = 1;
                          });
                          _load();
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _paymentMethod,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Payment',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(value: '', child: Text('All sales')),
                          DropdownMenuItem(value: 'cash', child: Text('Cash')),
                          DropdownMenuItem(
                            value: 'credit',
                            child: Text('Credit'),
                          ),
                        ],
                        onChanged: (value) {
                          setState(() {
                            _paymentMethod = value ?? '';
                            _page = 1;
                          });
                          _load();
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _status,
                        decoration: const InputDecoration(
                          labelText: 'Status',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: '',
                            child: Text('All statuses'),
                          ),
                          DropdownMenuItem(
                            value: 'completed',
                            child: Text('Completed'),
                          ),
                          DropdownMenuItem(
                            value: 'reversed',
                            child: Text('Reversed'),
                          ),
                        ],
                        onChanged: (value) {
                          setState(() {
                            _status = value ?? '';
                            _page = 1;
                          });
                          _load();
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '$_count sales · Newest first',
                        textAlign: TextAlign.end,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_loading || _reversing) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                _error!,
                style: TextStyle(color: context.appColors.danger),
              ),
            ),
          Expanded(
            child: _sales.isEmpty
                ? Center(
                    child: Text(
                      _loading
                          ? 'Loading sales…'
                          : 'No sales for the selected date and filters.',
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _sales.length,
                    itemBuilder: (_, index) => _saleCard(_sales[index]),
                  ),
          ),
          if (_count > _pageSize)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Previous page',
                    onPressed: _loading || _page <= 1
                        ? null
                        : () {
                            setState(() => _page--);
                            _load();
                          },
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text('Page $_page of ${(_count / _pageSize).ceil()}'),
                  IconButton(
                    tooltip: 'Next page',
                    onPressed: _loading || _page * _pageSize >= _count
                        ? null
                        : () {
                            setState(() => _page++);
                            _load();
                          },
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(12, 2, 12, 6),
            child: Text(
              'Online, synchronized sales only. Reversals are final and audited; '
              'check pending offline transactions before reversing.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: context.appColors.muted),
            ),
          ),
        ],
      ),
    ),
  );
}
