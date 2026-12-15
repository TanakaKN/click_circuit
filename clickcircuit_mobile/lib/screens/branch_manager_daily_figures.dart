import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';

import '../services/cash_book_api.dart';
import '../services/creditors_api.dart';
import '../services/daily_repayments_api.dart';
import '../services/daily_summary_api.dart';

class BranchManagerDailyFigures extends StatefulWidget {
  final String token;
  final String branchId;
  final VoidCallback? onSalesTap;

  const BranchManagerDailyFigures({
    super.key,
    required this.token,
    required this.branchId,
    this.onSalesTap,
  });

  @override
  State<BranchManagerDailyFigures> createState() =>
      _BranchManagerDailyFiguresState();
}

class _BranchManagerDailyFiguresState extends State<BranchManagerDailyFigures> {
  bool _loading = true;

  String? _salesError;
  String? _repaymentsError;

  Map<String, dynamic>? _sales;
  Map<String, dynamic>? _repayments;
  double? _creditorBalance;
  String? _creditorError;
  Map<String, dynamic>? _cashBook;
  String? _cashBookError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant BranchManagerDailyFigures oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.token != widget.token ||
        oldWidget.branchId != widget.branchId) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _salesError = null;
      _repaymentsError = null;
    });

    final results = await Future.wait([
      _loadSales(),
      _loadRepayments(),
      _loadCreditors(),
      _loadCashBook(),
    ]);

    if (!mounted) return;

    setState(() {
      _sales = results[0].data;
      _salesError = results[0].error;
      _repayments = results[1].data;
      _repaymentsError = results[1].error;
      _creditorBalance = double.tryParse(
        results[2].data?['net_balance']?.toString() ?? '',
      );
      _creditorError = results[2].error;
      _cashBook = results[3].data;
      _cashBookError = results[3].error;
      _loading = false;
    });
  }

  // Read-only: uses the Cash Book's own response for this branch.
  Future<_SummaryResult> _loadCashBook() async {
    try {
      final data = await CashBookApi.getBranch(
        token: widget.token,
        branchId: widget.branchId,
      );
      return _SummaryResult(data: data);
    } catch (error) {
      return _SummaryResult(error: ClickCircuitErrorHandler.message(error));
    }
  }

  // Returns (amount, subtitle) using only the Cash Book's recorded count.
  (String, String) _physicalCashCount() {
    const source = 'Last recorded count from Cash Book';
    final rows = _cashBook?['cash_available_branches'];
    final position = rows is List && rows.isNotEmpty && rows.first is Map
        ? rows.first as Map
        : null;
    if (position == null) return ('Unavailable', 'Cash Book data unavailable');
    switch (position['status']) {
      case 'tracked':
        final counted = double.tryParse(
          position['counted_cash']?.toString() ?? '',
        );
        if (counted == null || !counted.isFinite) {
          return ('Unavailable', 'Cash Book count could not be read');
        }
        return (DailySummaryApi.formatMoney(counted), source);
      case 'not_counted':
        return ('No count recorded', 'No physical count in Cash Book yet');
      default:
        return (
          'Unavailable',
          'Cash Book count cannot be shown until its records are verified',
        );
    }
  }

  Future<_SummaryResult> _loadSales() async {
    try {
      final data = await DailySummaryApi.getSalesSummary(
        token: widget.token,
        branchId: widget.branchId,
      );

      return _SummaryResult(data: data);
    } catch (error) {
      return _SummaryResult(error: ClickCircuitErrorHandler.message(error));
    }
  }

  Future<_SummaryResult> _loadRepayments() async {
    try {
      final data = await DailyRepaymentsApi.getSummary(
        token: widget.token,
        branchId: widget.branchId,
      );

      return _SummaryResult(data: data);
    } catch (error) {
      return _SummaryResult(error: ClickCircuitErrorHandler.message(error));
    }
  }

  Future<_SummaryResult> _loadCreditors() async {
    try {
      final result = await CreditorsApi.getCreditors(token: widget.token);
      final creditors = result['creditors'];
      if (creditors is! List) {
        throw const FormatException('Invalid creditor list response.');
      }

      final netBalance = creditors.whereType<Map>().fold<double>(
        0,
        (total, creditor) =>
            total +
            (double.tryParse(
                  creditor['outstanding_balance']?.toString() ?? '',
                ) ??
                0),
      );

      return _SummaryResult(data: {'net_balance': netBalance});
    } catch (error) {
      return _SummaryResult(error: ClickCircuitErrorHandler.message(error));
    }
  }

  Widget _summaryCard({
    required String title,
    required IconData icon,
    required String amount,
    required String subtitle,
    String? error,
    VoidCallback? onTap,
    Color? amountColor,
  }) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (_loading)
                const LinearProgressIndicator()
              else if (error != null)
                Text(
                  'Unable to load',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                )
              else
                Text(
                  amount,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: amountColor,
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                error ?? subtitle,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Daily sales contain both cash and credit checkouts. Creditor repayments
  // are reported separately and must never be treated as new sales.
  int? _amountInCents(dynamic value) {
    final text = value?.toString().trim() ?? '';
    final match = RegExp(r'^(-?)(\d+)(?:\.(\d{1,2}))?$').firstMatch(text);
    if (match == null) return null;

    final whole = int.tryParse(match.group(2)!);
    final fraction = int.tryParse((match.group(3) ?? '').padRight(2, '0'));
    if (whole == null || fraction == null) return null;
    final cents = whole * 100 + fraction;
    return match.group(1) == '-' ? -cents : cents;
  }

  @override
  Widget build(BuildContext context) {
    final cashCents = _amountInCents(_sales?['cash_sales_total']);
    final totalCents = _amountInCents(_sales?['total_sales']);
    final cashSalesAmount = cashCents == null
        ? 'Unavailable'
        : DailySummaryApi.formatMoney(cashCents / 100);
    final creditSalesAmount = cashCents == null || totalCents == null
        ? 'Unavailable'
        : DailySummaryApi.formatMoney((totalCents - cashCents) / 100);
    final salesCount = DailySummaryApi.readCount(_sales?['transaction_count']);

    final repaymentsAmount = DailyRepaymentsApi.formatMoney(
      _repayments?['total_repayments'],
    );

    final repaymentsCount = DailyRepaymentsApi.readCount(
      _repayments?['payment_count'],
    );
    final creditorBalance = _creditorBalance ?? 0;
    final expenseTotal = DailySummaryApi.formatMoney(_sales?['expense_total']);
    final drawingTotal = DailySummaryApi.formatMoney(_sales?['drawing_total']);
    final netProfit = _sales?['net_profit'];
    final parsedNetProfit = double.tryParse(netProfit?.toString() ?? '');
    final physicalCount = _physicalCashCount();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.branchId.trim().isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              'No assigned branch ID was provided. Check the staff branch assignment.',
              style: TextStyle(color: context.appColors.danger),
            ),
          ),
        Row(
          children: [
            Expanded(
              child: Text(
                "Today's Summary",
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            IconButton(
              onPressed: _loading ? null : _load,
              tooltip: 'Refresh daily summary',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _summaryCard(
          title: "Today's Cash Sales",
          icon: Icons.point_of_sale,
          amount: cashSalesAmount,
          subtitle: 'Cash checkout sales only',
          error: _salesError,
          onTap: widget.onSalesTap,
        ),
        const SizedBox(height: 8),
        _summaryCard(
          title: "Today's Credit Sales",
          icon: Icons.receipt_long_outlined,
          amount: creditSalesAmount,
          subtitle: 'New credit sales; excludes creditor repayments',
          error: _salesError,
          onTap: widget.onSalesTap,
        ),
        const SizedBox(height: 4),
        if (!_loading && _salesError == null && _sales != null) ...[
          Text(
            '$salesCount completed sales today (cash and credit combined)',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
        ],
        _summaryCard(
          title: 'Creditor Repayments Today',
          icon: Icons.payments_outlined,
          amount: repaymentsAmount,
          subtitle: '$repaymentsCount repayments received today',
          error: _repaymentsError,
        ),
        const SizedBox(height: 8),
        _summaryCard(
          title: 'Total Creditor Balance',
          icon: Icons.account_balance_wallet_outlined,
          amount: DailySummaryApi.formatMoney(creditorBalance),
          subtitle: creditorBalance > 0
              ? 'Outstanding across all creditor accounts'
              : creditorBalance < 0
              ? 'Net credit held for creditors'
              : 'No outstanding creditor balance',
          error: _creditorError,
          amountColor: creditorBalance > 0
              ? context.appColors.danger
              : creditorBalance < 0
              ? context.appColors.success
              : null,
        ),
        const SizedBox(height: 8),
        _summaryCard(
          title: "Today's Expenses",
          icon: Icons.receipt_long_outlined,
          amount: expenseTotal,
          subtitle: 'Expenses reduce net profit',
          error: _salesError,
          amountColor: context.appColors.warning,
        ),
        const SizedBox(height: 8),
        _summaryCard(
          title: "Today's Drawings",
          icon: Icons.account_balance_wallet_outlined,
          amount: drawingTotal,
          subtitle: 'Cash withdrawn, not a business expense',
          error: _salesError,
          amountColor: context.appColors.danger,
        ),
        const SizedBox(height: 8),
        _summaryCard(
          title: "Today's Net Profit",
          icon: Icons.trending_up,
          amount: netProfit == null
              ? 'Incomplete'
              : parsedNetProfit == null || !parsedNetProfit.isFinite
              ? 'Unavailable'
              : DailySummaryApi.formatMoney(parsedNetProfit),
          subtitle: _sales?['profit_data_complete'] == true
              ? 'Sales less recorded cost and expenses'
              : 'Requires complete product cost data',
          error: _salesError,
          amountColor: context.appColors.success,
        ),
        const SizedBox(height: 8),
        _summaryCard(
          title: 'Physical Cash Count',
          icon: Icons.savings_outlined,
          amount: physicalCount.$1,
          subtitle: physicalCount.$2,
          error: _cashBookError,
        ),
      ],
    );
  }
}

class _SummaryResult {
  final Map<String, dynamic>? data;
  final String? error;

  const _SummaryResult({this.data, this.error});
}
