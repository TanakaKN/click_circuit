import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';
import '../services/offline_store.dart';
import '../services/platform_admin_api.dart';
import '../services/sales_records_api.dart';
import '../utils/clickcircuit_formatters.dart';

class BusinessReportsScreen extends StatefulWidget {
  final String token;

  const BusinessReportsScreen({super.key, required this.token});

  @override
  State<BusinessReportsScreen> createState() => _BusinessReportsScreenState();
}

class _BusinessReportsScreenState extends State<BusinessReportsScreen> {
  Color get _ink => context.appColors.ink;
  Color get _muted => context.appColors.muted;
  Color get _blue => context.appColors.primary;

  late DateTime _startDate;
  late DateTime _endDate;
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _report = {};

  // A live cash position is intentionally separate from the date-filtered
  // business report: it comes from today's server cash-book summary.
  Map<String, dynamic>? _liveCash;
  bool _liveCashLoading = true;
  String? _liveCashError;
  int _cashRefreshSequence = 0;
  bool _noticeExpanded = false;
  int _section = 0;
  String _period = 'month';
  List<Map<String, dynamic>> _receipts = [];
  String? _receiptsError;
  List<Map<String, dynamic>> _reversals = [];
  String? _reversalsError;
  List<Map<String, dynamic>> _adjustments = [];
  String? _adjustmentsError;
  final TextEditingController _stockSearch = TextEditingController();

  static const _sections = [
    'Branches',
    'Tellers',
    'Best sellers',
    'Most profit',
    'Expenses',
    'Drawings',
    'Stock receiving',
    'Stock adjustments',
    'Sales reversals',
  ];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _startDate = DateTime(now.year, now.month, 1);
    _endDate = DateTime(now.year, now.month, now.day);
    _loadReport();
  }

  @override
  void dispose() {
    _stockSearch.dispose();
    super.dispose();
  }

  String _dateParam(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  String _dateLabel(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/'
      '${date.month.toString().padLeft(2, '0')}/'
      '${date.year}';

  double _number(dynamic value) =>
      double.tryParse(value?.toString() ?? '') ?? 0;

  String _money(dynamic value) => ClickCircuitFormatters.money(value);

  String _liveCashDisplay() {
    if (_liveCashLoading) return 'Updating…';
    if (_liveCashError != null || _liveCash == null) return 'Unavailable';

    // Never show a partial shop total as if all branches were counted.
    final status = _liveCash!['cash_available_status']?.toString();
    if (status == 'partial') return 'Counts needed';
    if (status == 'not_counted') return 'Not counted';
    if (status == 'no_active_branches') return 'No branches';
    if (status != 'tracked') return 'Unavailable';

    final value = _liveCash!['cash_available_now'];
    final amount = double.tryParse(value?.toString() ?? '');
    if (amount == null || !amount.isFinite) return 'Unavailable';
    return _money(amount);
  }

  Widget _liveCashExplanation() {
    String description;
    if (_liveCashLoading) {
      description = 'Refreshing the live cash position from your server…';
    } else if (_liveCashError != null) {
      description =
          'Unable to verify current cash. Check your connection and refresh. '
          'No cached balance is displayed.';
    } else {
      final status = _liveCash?['cash_available_status']?.toString() ?? '';
      final missing = _liveCash?['cash_uncounted_branch_ids'];
      final missingCount = missing is List ? missing.length : 0;
      if (status == 'tracked' && _liveCash?['cash_available_now'] != null) {
        description =
            'Live across active branches, based on counted cash plus '
            'synchronized cash sales, cash repayments, expenses, drawings and '
            'cash adjustments. Excludes pending offline transactions and '
            'non-cash payments.';
      } else if (status == 'partial') {
        description =
            '$missingCount active '
            '${missingCount == 1 ? 'branch still needs' : 'branches still need'} '
            'a cash count. The combined balance is hidden until all are counted.';
      } else if (status == 'not_counted') {
        description =
            'Record a cash count for each active branch from the Shop '
            'Owner dashboard to start tracking cash on hand.';
      } else if (status == 'no_active_branches') {
        description = 'Add an active branch before tracking available cash.';
      } else if (status == 'incomplete_unverified_time' ||
          status == 'partial_incomplete') {
        description =
            'A historical cash count or adjustment has no verified server '
            'acceptance time. The affected cash position is hidden.';
      } else {
        description = 'The server has not returned a verified cash position.';
      }
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 2, 2, 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 16, color: _muted),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Live cash on hand is not affected by the report date filter. '
              '$description',
              style: TextStyle(color: _muted, fontSize: 11, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  Widget _transactionTimeIntegrityNotice() {
    final raw = _report['transaction_time_integrity'];
    if (raw is! Map || raw['status'] == 'complete') {
      return const SizedBox.shrink();
    }
    final integrity = Map<String, dynamic>.from(raw);
    int count(String key) => int.tryParse('${integrity[key] ?? ''}') ?? 0;
    return _FinancialRecordNotice(
      expanded: _noticeExpanded,
      onToggle: () => setState(() => _noticeExpanded = !_noticeExpanded),
      serverRecordedCount:
          count('server_recorded_fallback_count') +
          count('legacy_server_recorded_count'),
      unverifiedCount: count('unverified_count'),
    );
  }

  Future<void> _refreshLiveCash() async {
    final sequence = ++_cashRefreshSequence;
    if (!mounted) return;
    setState(() {
      _liveCashLoading = true;
      _liveCashError = null;
      _liveCash = null;
    });
    try {
      final result = await PlatformAdminApi.getDailySalesSummary(
        token: widget.token,
      );
      if (!mounted || sequence != _cashRefreshSequence) return;
      setState(() {
        _liveCash = result;
        _liveCashLoading = false;
      });
    } catch (error) {
      if (!mounted || sequence != _cashRefreshSequence) return;
      setState(() {
        _liveCashError = ClickCircuitErrorHandler.message(error);
        _liveCashLoading = false;
        _liveCash = null;
      });
    }
  }

  // Stock movement quantities use whole-number display in reports only.
  // Inventory balances in storage/API are not rounded or changed.
  String _stockQuantity(dynamic value) {
    final quantity = num.tryParse(value?.toString() ?? '');
    if (quantity == null || !quantity.isFinite) return '—';
    return ClickCircuitFormatters.stock(quantity);
  }

  String _signedStockQuantity(dynamic value) {
    final quantity = num.tryParse(value?.toString() ?? '');
    if (quantity == null || !quantity.isFinite) return '—';
    return ClickCircuitFormatters.signedStock(quantity);
  }

  List<Map<String, dynamic>> _rows(String key) {
    final value = _report[key];
    if (value is! List) return [];
    return value.whereType<Map>().map(Map<String, dynamic>.from).toList();
  }

  Future<void> _loadReport() async {
    if (!mounted) return;
    // Refresh separately: a failed cash request must not hide historical
    // reports, and an offline report must not display stale cash as live.
    unawaited(_refreshLiveCash());
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await PlatformAdminApi.getBusinessSalesReport(
        token: widget.token,
        startDate: _dateParam(_startDate),
        endDate: _dateParam(_endDate),
      );
      List<Map<String, dynamic>> receipts = [];
      String? receiptsError;
      try {
        final receiptResult = await PlatformAdminApi.getStockReceivingHistory(
          token: widget.token,
          startDate: _dateParam(_startDate),
          endDate: _dateParam(_endDate),
        );
        final raw = receiptResult['results'];
        if (raw is List) {
          receipts = raw
              .whereType<Map>()
              .map((r) => Map<String, dynamic>.from(r))
              .toList();
        }
      } catch (error) {
        receiptsError = ClickCircuitErrorHandler.message(error);
      }
      List<Map<String, dynamic>> adjustments = [];
      String? adjustmentsError;
      try {
        final adjustmentResult =
            await PlatformAdminApi.getStockAdjustmentHistory(
              token: widget.token,
              startDate: _dateParam(_startDate),
              endDate: _dateParam(_endDate),
            );
        final raw = adjustmentResult['results'];
        if (raw is List) {
          adjustments = raw
              .whereType<Map>()
              .map((r) => Map<String, dynamic>.from(r))
              .toList();
        }
      } catch (error) {
        adjustmentsError = ClickCircuitErrorHandler.message(error);
      }
      List<Map<String, dynamic>> reversals = [];
      String? reversalsError;
      try {
        final reversalResult = await SalesRecordsApi.getReversals(
          token: widget.token,
          startDate: _dateParam(_startDate),
          endDate: _dateParam(_endDate),
        );
        final raw = reversalResult['results'];
        if (raw is List) {
          reversals = raw
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList();
        }
      } catch (error) {
        reversalsError = ClickCircuitErrorHandler.message(error);
      }
      try {
        await OfflineStore.saveSnapshot(_cacheKey, result);
      } catch (_) {
        // A failed offline cache write must not hide a report that loaded.
      }
      if (!mounted) return;
      setState(() {
        _report = result;
        _receipts = receipts;
        _receiptsError = receiptsError;
        _adjustments = adjustments;
        _adjustmentsError = adjustmentsError;
        _reversals = reversals;
        _reversalsError = reversalsError;
        _loading = false;
      });
    } catch (error) {
      final cached = await OfflineStore.readSnapshot(_cacheKey);
      if (cached != null) {
        if (!mounted) return;
        setState(() {
          _report = cached;
          _error = 'Showing saved report data';
          _loading = false;
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(error);
        _loading = false;
      });
    }
  }

  String get _cacheKey =>
      'owner-report:${_dateParam(_startDate)}:${_dateParam(_endDate)}';

  Future<void> _chooseDateRange() async {
    final selected = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _startDate, end: _endDate),
    );
    if (selected == null || !mounted) return;
    setState(() {
      _startDate = selected.start;
      _endDate = selected.end;
      _period = 'custom';
    });
    await _loadReport();
  }

  Future<void> _choosePeriod(String period) async {
    final today = DateTime.now();
    final end = DateTime(today.year, today.month, today.day);
    final start = switch (period) {
      'day' => end,
      'week' => end.subtract(Duration(days: end.weekday - 1)),
      'month' => DateTime(end.year, end.month),
      'year' => DateTime(end.year),
      _ => _startDate,
    };
    setState(() {
      _period = period;
      _startDate = start;
      _endDate = end;
    });
    await _loadReport();
  }

  Widget _metric({
    required String label,
    required String value,
    required IconData icon,
    Color? color,
  }) {
    final colors = context.appColors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color ?? _blue),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: TextStyle(color: _muted, fontSize: 12)),
                  const SizedBox(height: 4),
                  Text(
                    value,
                    style: TextStyle(
                      color: color ?? _ink,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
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

  Widget _reportRow({
    required String title,
    required String subtitle,
    required String trailing,
    String? secondary,
    Color? color,
  }) {
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: context.appColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: context.appColors.border),
      ),
      child: ListTile(
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(subtitle),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              trailing,
              style: TextStyle(
                color: color ?? _ink,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (secondary != null)
              Text(secondary, style: TextStyle(color: _muted, fontSize: 11)),
          ],
        ),
      ),
    );
  }

  Widget _stockNameSearch() {
    if (_section != 6 && _section != 7 && _section != 8) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: _stockSearch,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: 'Filter history by item name',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: _stockSearch.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    _stockSearch.clear();
                    setState(() {});
                  },
                ),
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  Widget _buildRows() {
    final search = _stockSearch.text.trim().toLowerCase();
    if (_section == 8) {
      if (_reversalsError != null) {
        return Text(
          'Unable to load sales reversals: $_reversalsError',
          style: TextStyle(color: context.appColors.danger),
        );
      }
      final records = _reversals.where((record) {
        if (search.isEmpty) return true;
        final items = record['items'];
        if (items is! List) return false;
        return items.whereType<Map>().any(
          (item) =>
              (item['name']?.toString() ?? '').toLowerCase().contains(search),
        );
      }).toList();
      if (records.isEmpty) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Text(
            'No sales reversals for the selected dates and item name.',
          ),
        );
      }
      return Column(
        children: records.map((r) {
          final reversedAt = DateTime.tryParse(
            '${r['reversed_at']}',
          )?.toLocal();
          final when = reversedAt == null
              ? ''
              : '${_dateLabel(reversedAt)} ${reversedAt.hour.toString().padLeft(2, '0')}:${reversedAt.minute.toString().padLeft(2, '0')}';
          final itemList = r['items'];
          final productNames = itemList is List
              ? itemList
                    .whereType<Map>()
                    .map(
                      (item) =>
                          '${item['name']} × ${_stockQuantity(item['quantity'])}',
                    )
                    .join(', ')
              : '';
          return Card(
            child: ListTile(
              isThreeLine: true,
              leading: Icon(
                Icons.undo_rounded,
                color: context.appColors.danger,
              ),
              title: Text('Reversed sale · ${r['receipt_number'] ?? ''}'),
              subtitle: Text(
                [
                  '${r['branch_name'] ?? ''} · ${r['payment_method'] ?? ''} · $when',
                  'Items returned: $productNames',
                  'By ${r['reversed_by'] ?? ''} · Reason: ${r['reason'] ?? ''}',
                  'Cash refunded: ${_money(r['cash_refund'])} · Credit reversed: ${_money(r['creditor_debit_reversed'])}',
                ].join('\n'),
              ),
              trailing: Text(
                _money(r['sale_total']),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          );
        }).toList(),
      );
    }

    if (_section == 7) {
      if (_adjustmentsError != null) {
        return Text(
          'Unable to load stock adjustments: $_adjustmentsError',
          style: TextStyle(color: context.appColors.danger),
        );
      }
      final records = _adjustments
          .where(
            (r) => (r['product_name']?.toString() ?? '').toLowerCase().contains(
              search,
            ),
          )
          .toList();
      if (records.isEmpty) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Text(
            'No stock adjustments match this period and product name.',
            textAlign: TextAlign.center,
          ),
        );
      }
      return Column(
        children: records.map((r) {
          final date = DateTime.tryParse(r['adjusted_at']?.toString() ?? '');
          final when = date == null
              ? ''
              : '${date.toLocal().day}/${date.toLocal().month}/${date.toLocal().year}';
          final delta = _number(r['quantity_change']);
          final changeText = _signedStockQuantity(r['quantity_change']);
          final reference = (r['reference']?.toString() ?? '').trim();
          final notes = (r['notes']?.toString() ?? '').trim();
          final isReversedStock = notes.startsWith('[SALE_REVERSAL]');
          return Card(
            child: ListTile(
              isThreeLine: true,
              title: Text(
                isReversedStock
                    ? 'Stock reversed · ${r['product_name'] ?? 'Product'}'
                    : r['product_name']?.toString() ?? 'Product',
              ),
              subtitle: Text(
                [
                  r['branch_name']?.toString() ?? '',
                  'By ${r['performed_by'] ?? 'Unknown'} · $when',
                  'Before ${_stockQuantity(r['quantity_before'])} → After ${_stockQuantity(r['quantity_after'])}',
                  if (reference.isNotEmpty) 'Ref: $reference',
                  if (notes.isNotEmpty) 'Notes: $notes',
                ].join('\n'),
              ),
              trailing: Text(
                changeText,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: delta < 0
                      ? context.appColors.danger
                      : context.appColors.success,
                ),
              ),
            ),
          );
        }).toList(),
      );
    }

    if (_section == 6) {
      if (_receiptsError != null) {
        return Text(
          'Unable to load stock receiving history: $_receiptsError',
          style: TextStyle(color: context.appColors.danger),
        );
      }
      if (_receipts.isEmpty) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Text(
            'No stock receipts for this period.',
            textAlign: TextAlign.center,
          ),
        );
      }
      return Column(
        children: _receipts
            .where(
              (r) => (r['product_name']?.toString() ?? '')
                  .toLowerCase()
                  .contains(search),
            )
            .map((r) {
              final date = DateTime.tryParse(
                r['received_at']?.toString() ?? '',
              );
              final when = date == null
                  ? ''
                  : '${date.toLocal().day}/${date.toLocal().month}/${date.toLocal().year}';
              final supplier = (r['supplier']?.toString() ?? '').trim();
              final reference = (r['reference']?.toString() ?? '').trim();
              return Card(
                child: ListTile(
                  isThreeLine: true,
                  title: Text(r['product_name']?.toString() ?? 'Product'),
                  subtitle: Text(
                    [
                      r['branch_name']?.toString() ?? '',
                      if (supplier.isNotEmpty) 'Supplier: $supplier',
                      if (reference.isNotEmpty) 'Ref: $reference',
                      'By ${r['received_by'] ?? 'Unknown'} · $when',
                      'Before ${_stockQuantity(r['quantity_before'])} → After ${_stockQuantity(r['quantity_after'])}',
                    ].join('\n'),
                  ),
                  trailing: Text(
                    '+${_stockQuantity(r['quantity_received'])}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: context.appColors.success,
                    ),
                  ),
                ),
              );
            })
            .toList(),
      );
    }

    final rows = switch (_section) {
      0 => _rows('branches').map(
        (row) => _reportRow(
          title: row['branch_name']?.toString() ?? 'Branch',
          subtitle: '${row['transaction_count'] ?? 0} completed sales',
          trailing: _money(row['total_sales']),
        ),
      ),
      1 => _rows('tellers').map(
        (row) => _reportRow(
          title: row['username']?.toString() ?? 'Teller',
          subtitle: '${row['transaction_count'] ?? 0} completed sales',
          trailing: _money(row['total_sales']),
        ),
      ),
      2 => _rows('products').map(
        (row) => _reportRow(
          title: row['product_name']?.toString() ?? 'Product',
          subtitle: '${_stockQuantity(row['quantity_sold'])} units sold',
          trailing: _money(row['sales_total']),
        ),
      ),
      _ => _rows('most_profitable_products').map(
        (row) => _reportRow(
          title: row['product_name']?.toString() ?? 'Product',
          subtitle: 'Gross profit after recorded cost',
          trailing: _money(row['gross_profit']),
          secondary: 'Sales ${_money(row['sales_total'])}',
          color: context.appColors.success,
        ),
      ),
    };

    final cashOutKey = _section == 4
        ? 'expenses_by_category'
        : _section == 5
        ? 'drawings_by_category'
        : null;
    if (cashOutKey != null) {
      final cashOutRows = _rows(cashOutKey).map(
        (row) => _reportRow(
          title: row['category_name']?.toString() ?? 'Category',
          subtitle: '${row['entry_count'] ?? 0} entries',
          trailing: _money(row['total']),
          color: _section == 4
              ? context.appColors.warning
              : context.appColors.danger,
        ),
      );
      if (cashOutRows.isEmpty) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Text(
            'No cash-out records for this period.',
            textAlign: TextAlign.center,
          ),
        );
      }
      return Column(children: cashOutRows.toList());
    }

    if (rows.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Text(
          'No report rows for this period.',
          textAlign: TextAlign.center,
          style: TextStyle(color: _muted),
        ),
      );
    }
    return Column(children: rows.toList());
  }

  Widget _inventoryValuation() {
    final raw = _report['inventory_valuation'];
    if (raw is! Map) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'Stock valuation is unavailable. Update the backend reports API.',
          ),
        ),
      );
    }
    final v = Map<String, dynamic>.from(raw);
    final complete = v['complete'] == true;
    final missing =
        int.tryParse('${v['missing_cost_stock_records'] ?? 0}') ?? 0;
    final invalid =
        int.tryParse('${v['invalid_selling_price_stock_records'] ?? 0}') ?? 0;
    final date = DateTime.tryParse(v['as_of']?.toString() ?? '')?.toLocal();
    final timestamp = date == null
        ? 'Current snapshot'
        : 'As at ${_dateLabel(date)} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    Widget line(String title, String value, {bool emphasis = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontWeight: emphasis ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: emphasis && complete ? context.appColors.success : _ink,
              ),
            ),
          ),
        ],
      ),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Business stock valuation & projected profit',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              'All branches · $timestamp · Not affected by sales date filters',
              style: TextStyle(color: _muted, fontSize: 12),
            ),
            const SizedBox(height: 10),
            line(
              'Total stock at cost',
              v['stock_cost_value'] == null
                  ? 'Incomplete'
                  : _money(v['stock_cost_value']),
            ),
            line(
              'Net customer balances',
              v['creditor_net_balance'] == null
                  ? 'Unavailable'
                  : _money(v['creditor_net_balance']),
            ),
            line(
              'Business value',
              v['business_value'] == null
                  ? (v['stock_cost_complete'] == false
                        ? 'Incomplete'
                        : 'Unavailable')
                  : _money(v['business_value']),
              emphasis: true,
            ),
            line(
              'Total stock at selling prices',
              v['stock_selling_value'] == null
                  ? 'Incomplete'
                  : _money(v['stock_selling_value']),
            ),
            const Divider(),
            line(
              'Projected gross profit',
              complete ? _money(v['projected_gross_profit']) : 'Incomplete',
              emphasis: true,
            ),
            line(
              'Potential gross margin',
              v['gross_margin_percent'] == null
                  ? '—'
                  : '${v['gross_margin_percent']}%',
            ),
            line(
              'Markup on cost',
              v['markup_percent'] == null ? '—' : '${v['markup_percent']}%',
            ),
            if (!complete)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Valuation incomplete: $missing stock records have no cost price; '
                  '$invalid have an invalid selling price. Known cost: ${_money(v['known_cost_value'])}. '
                  'Projected profit is withheld until all stock is priced.',
                  style: TextStyle(
                    color: context.appColors.warning,
                    fontSize: 12,
                  ),
                ),
              ),
            const SizedBox(height: 6),
            Text(
              'Gross projection only: excludes discounts, taxes, shrinkage, and future operating expenses.',
              style: TextStyle(color: _muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  List<Map<String, dynamic>> get _trend => _rows('sales_trend');

  Widget _trendChart() {
    if (_trend.isEmpty) return const SizedBox.shrink();
    final sales = _trend.map((row) => _number(row['sales'])).toList();
    final expenses = _trend.map((row) => _number(row['expenses'])).toList();
    final drawings = _trend.map((row) => _number(row['drawings'])).toList();
    final width = math.max(320.0, _trend.length * 22.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Daily cash flow',
          style: TextStyle(color: _ink, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 190,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: CustomPaint(
              size: Size(width, 170),
              painter: _TrendPainter(
                colors: context.appColors,
                sales: sales,
                expenses: expenses,
                drawings: drawings,
                labels: _trend
                    .map((row) => row['date']?.toString() ?? '')
                    .toList(),
              ),
            ),
          ),
        ),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            _ChartLegend(color: context.appColors.success, label: 'Sales'),
            _ChartLegend(color: context.appColors.warning, label: 'Expenses'),
            _ChartLegend(color: context.appColors.danger, label: 'Drawings'),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final summary = _report['summary'] is Map
        ? Map<String, dynamic>.from(_report['summary'] as Map)
        : <String, dynamic>{};
    final profitComplete = summary['profit_data_complete'] == true;

    return RefreshIndicator(
      onRefresh: _loadReport,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Business performance',
                  style: TextStyle(
                    color: _ink,
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Refresh reports',
                onPressed: _loading ? null : _loadReport,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'day', label: Text('Day')),
                ButtonSegment(value: 'week', label: Text('Week')),
                ButtonSegment(value: 'month', label: Text('Month')),
                ButtonSegment(value: 'year', label: Text('Year')),
              ],
              selected: _period == 'custom' ? {'month'} : {_period},
              onSelectionChanged: _loading
                  ? null
                  : (selection) => _choosePeriod(selection.first),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _loading ? null : _chooseDateRange,
              icon: const Icon(Icons.calendar_month_outlined),
              label: Text(
                _period == 'custom'
                    ? '${_dateLabel(_startDate)} - ${_dateLabel(_endDate)}'
                    : 'Custom range',
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_loading && _report.isEmpty)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: CircularProgressIndicator(),
              ),
            )
          else if (_error != null && _report.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: _loadReport,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Refresh failed: $_error',
                  style: TextStyle(color: context.appColors.danger),
                ),
              ),
            _MetricGrid(
              children: [
                _metric(
                  label: 'Sales',
                  value: _money(summary['total_sales']),
                  icon: Icons.point_of_sale_outlined,
                ),
                _metric(
                  label: 'Transactions',
                  value: '${summary['transaction_count'] ?? 0}',
                  icon: Icons.receipt_long_outlined,
                ),
                _metric(
                  label: 'Recorded cost',
                  value: profitComplete
                      ? _money(summary['cost_total'])
                      : 'Incomplete',
                  icon: Icons.inventory_2_outlined,
                  color: profitComplete ? _ink : context.appColors.warning,
                ),
                _metric(
                  label: 'Gross profit',
                  value: profitComplete
                      ? _money(summary['gross_profit'])
                      : 'Incomplete',
                  icon: Icons.trending_up,
                  color: profitComplete
                      ? context.appColors.success
                      : context.appColors.warning,
                ),
                _metric(
                  label: 'Expenses',
                  value: _money(summary['expense_total']),
                  icon: Icons.receipt_long_outlined,
                  color: context.appColors.warning,
                ),
                _metric(
                  label: 'Drawings',
                  value: _money(summary['drawing_total']),
                  icon: Icons.account_balance_wallet_outlined,
                  color: context.appColors.danger,
                ),
                _metric(
                  label: 'Creditor repayments (gross)',
                  value: _money(summary['creditor_repayments']),
                  icon: Icons.payments_outlined,
                ),
                _metric(
                  label: 'Creditor payment reversals',
                  value: _money(summary['creditor_payment_reversals']),
                  icon: Icons.undo_outlined,
                  color: context.appColors.danger,
                ),
                _metric(
                  label: 'Net creditor repayments',
                  value: _money(summary['creditor_repayments_net']),
                  icon: Icons.account_balance_wallet_outlined,
                  color: context.appColors.success,
                ),
                _metric(
                  label: 'Net profit',
                  value: profitComplete
                      ? _money(summary['net_profit'])
                      : 'Incomplete',
                  icon: Icons.trending_down,
                  color: profitComplete
                      ? context.appColors.success
                      : context.appColors.warning,
                ),
                _metric(
                  label: 'Live cash on hand',
                  value: _liveCashDisplay(),
                  icon: Icons.account_balance_wallet_outlined,
                  color: context.appColors.success,
                ),
              ],
            ),
            const SizedBox(height: 8),
            _liveCashExplanation(),

            const SizedBox(height: 12),
            _transactionTimeIntegrityNotice(),
            _inventoryValuation(),
            if (!profitComplete)
              Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Profit is calculated only where sale-time cost prices are known. Older sales without cost snapshots are excluded from profit totals.',
                  style: TextStyle(color: _muted, fontSize: 12),
                ),
              ),
            const SizedBox(height: 14),
            _trendChart(),
            const SizedBox(height: 18),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: List.generate(_sections.length, (index) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(_sections[index]),
                      selected: _section == index,
                      onSelected: (_) => setState(() => _section = index),
                    ),
                  );
                }),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _sections[_section],
              style: TextStyle(
                color: _ink,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            _stockNameSearch(),
            _buildRows(),
          ],
        ],
      ),
    );
  }
}

class _ChartLegend extends StatelessWidget {
  final Color color;
  final String label;

  const _ChartLegend({required this.color, required this.label});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      Text(
        label,
        style: TextStyle(fontSize: 11, color: context.appColors.muted),
      ),
    ],
  );
}

class _TrendPainter extends CustomPainter {
  final List<double> sales;
  final List<double> expenses;
  final List<double> drawings;
  final List<String> labels;
  final AppColors colors;

  const _TrendPainter({
    required this.colors,
    required this.sales,
    required this.expenses,
    required this.drawings,
    required this.labels,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const left = 8.0;
    const top = 8.0;
    const bottom = 26.0;
    final plotHeight = size.height - top - bottom;
    final plotWidth = size.width - left - 8;
    final maxValue = <double>[
      ...sales,
      ...expenses,
      ...drawings,
    ].fold<double>(1, (maximum, value) => math.max(maximum, value));
    final gridPaint = Paint()
      ..color = colors.border
      ..strokeWidth = 1;
    for (var index = 0; index <= 3; index++) {
      final y = top + plotHeight * index / 3;
      canvas.drawLine(Offset(left, y), Offset(size.width - 4, y), gridPaint);
    }
    void drawSeries(List<double> values, Color color) {
      if (values.isEmpty) return;
      final path = Path();
      for (var index = 0; index < values.length; index++) {
        final x =
            left +
            (values.length == 1
                ? plotWidth / 2
                : plotWidth * index / (values.length - 1));
        final y = top + plotHeight * (1 - values[index] / maxValue);
        if (index == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
        canvas.drawCircle(Offset(x, y), 2.5, Paint()..color = color);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke,
      );
    }

    drawSeries(sales, colors.success);
    drawSeries(expenses, colors.warning);
    drawSeries(drawings, colors.danger);
    if (labels.isNotEmpty) {
      final textStyle = TextStyle(color: colors.muted, fontSize: 9);
      final step = math.max(1, (labels.length / 6).ceil());
      for (var index = 0; index < labels.length; index += step) {
        final date = DateTime.tryParse(labels[index]);
        if (date == null) continue;
        final text = TextPainter(
          text: TextSpan(text: '${date.month}/${date.day}', style: textStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        final x =
            left +
            (labels.length == 1
                ? plotWidth / 2
                : plotWidth * index / (labels.length - 1));
        text.paint(canvas, Offset(x - text.width / 2, size.height - 16));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TrendPainter oldDelegate) =>
      oldDelegate.sales != sales ||
      oldDelegate.expenses != expenses ||
      oldDelegate.drawings != drawings ||
      oldDelegate.labels != labels ||
      oldDelegate.colors != colors;
}

/// Lays summary cards out in rows whose height follows the tallest card, so
/// wrapped labels and large text grow the card instead of overflowing.
class _MetricGrid extends StatelessWidget {
  final List<Widget> children;

  const _MetricGrid({required this.children});

  static const double _gap = 8;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final columns = width >= 760
            ? 4
            : (width < 300 || (textScale >= 1.3 && width < 420))
            ? 1
            : 2;
        final rows = <Widget>[];
        for (var start = 0; start < children.length; start += columns) {
          final cells = <Widget>[];
          for (var i = 0; i < columns; i++) {
            if (i > 0) cells.add(const SizedBox(width: _gap));
            final index = start + i;
            cells.add(
              Expanded(
                child: index < children.length
                    ? children[index]
                    : const SizedBox.shrink(),
              ),
            );
          }
          if (rows.isNotEmpty) rows.add(const SizedBox(height: _gap));
          rows.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: cells,
              ),
            ),
          );
        }
        return Column(children: rows);
      },
    );
  }
}

/// Compact, neutral, collapsible note about financial timestamps. The counts
/// come from the server's `transaction_time_integrity` block.
class _FinancialRecordNotice extends StatelessWidget {
  final bool expanded;
  final VoidCallback onToggle;
  final int serverRecordedCount;
  final int unverifiedCount;

  const _FinancialRecordNotice({
    required this.expanded,
    required this.onToggle,
    required this.serverRecordedCount,
    required this.unverifiedCount,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final body = TextStyle(color: colors.ink, fontSize: 12.5, height: 1.4);
    final lines = <String>[
      'Some financial records have no server-acceptance time, so the server '
          'uses the time it recorded each entry as its financial date.',
      if (serverRecordedCount > 0)
        '$serverRecordedCount record(s) use server-recorded creation times.',
      if (unverifiedCount > 0)
        '$unverifiedCount record(s) have no verifiable financial date and '
            'are excluded from dated totals.',
      'This concerns record timestamps only. Recorded amounts are not '
          'changed, and the counts cover all of your shop\u2019s financial '
          'records, not only the selected dates.',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceAlt,
          border: Border.all(color: colors.border),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: true,
              expanded: expanded,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: onToggle,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.info_outline, size: 16, color: colors.muted),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Financial record information',
                            style: TextStyle(
                              color: colors.muted,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        AnimatedRotation(
                          turns: expanded ? 0.5 : 0,
                          duration: const Duration(milliseconds: 200),
                          child: Icon(
                            Icons.expand_more,
                            size: 20,
                            color: colors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeInOut,
              alignment: Alignment.topCenter,
              child: expanded
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(34, 0, 12, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final line in lines)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Text(line, style: body),
                            ),
                        ],
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ],
        ),
      ),
    );
  }
}
