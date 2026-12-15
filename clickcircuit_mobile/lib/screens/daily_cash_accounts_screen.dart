import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';
import '../services/daily_cash_accounts_api.dart';
import '../utils/clickcircuit_formatters.dart';

String _amount(dynamic value) {
  final number = double.tryParse(value?.toString() ?? '');
  return number == null || !number.isFinite
      ? 'Unavailable'
      : ClickCircuitFormatters.money(number);
}

List<Map<String, dynamic>> _rows(dynamic value) => value is List
    ? value
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList()
    : [];

class DailyCashAccountsScreen extends StatefulWidget {
  final String token;
  final String branchId;
  final bool allowBranchSelection;
  final String branchName;
  final DateTime? initialDate;

  const DailyCashAccountsScreen({
    super.key,
    required this.token,
    this.branchId = '',
    this.allowBranchSelection = true,
    this.branchName = '',
    this.initialDate,
  });

  @override
  State<DailyCashAccountsScreen> createState() =>
      _DailyCashAccountsScreenState();
}

class _DailyCashAccountsScreenState extends State<DailyCashAccountsScreen> {
  late DateTime _date = widget.initialDate ?? DateTime.now();
  bool _loading = true;
  int _loadVersion = 0;
  String? _error;
  List<Map<String, dynamic>> _tellers = [];
  List<Map<String, dynamic>> _branches = [];

  String get _dateText =>
      '${_date.year.toString().padLeft(4, '0')}-'
      '${_date.month.toString().padLeft(2, '0')}-'
      '${_date.day.toString().padLeft(2, '0')}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await DailyCashAccountsApi.getAccounts(
        token: widget.token,
        date: _dateText,
        branchId: widget.allowBranchSelection ? null : widget.branchId,
      );
      if (result['branches'] is! List || result['tellers'] is! List) {
        throw const FormatException('Invalid daily cash accounts response.');
      }
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _branches = _rows(result['branches']);
        _tellers = _rows(result['tellers']);
        _loading = false;
      });
    } catch (error) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(error);
        _loading = false;
      });
    }
  }

  Future<void> _selectDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (selected != null && mounted) {
      setState(() => _date = selected);
      await _load();
    }
  }

  Future<void> _openBranch(Map<String, dynamic> branch) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DailyCashAccountsScreen(
          token: widget.token,
          branchId: branch['id'].toString(),
          branchName: branch['name'].toString(),
          allowBranchSelection: false,
          initialDate: _date,
        ),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _openTeller(Map<String, dynamic> teller) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _TellerCashAccountDetail(
          token: widget.token,
          tellerId: teller['teller_id'].toString(),
          date: _dateText,
          branchId: widget.branchId,
        ),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final showBranches = widget.allowBranchSelection;
    final items = showBranches ? _branches : _tellers;
    final branchName = widget.branchName.isNotEmpty
        ? widget.branchName
        : (_branches.isNotEmpty
              ? _branches.first['name']?.toString() ?? ''
              : '');
    return Scaffold(
      appBar: AppBar(
        title: Text(
          showBranches
              ? 'Daily cash accounts'
              : (branchName.isEmpty ? 'Branch cash accounts' : branchName),
        ),
        actions: [
          IconButton(
            tooltip: 'Select date',
            icon: const Icon(Icons.calendar_month_outlined),
            onPressed: _selectDate,
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(16),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            OutlinedButton.icon(
              onPressed: _selectDate,
              icon: const Icon(Icons.calendar_today_outlined),
              label: Text(_dateText),
            ),
            const SizedBox(height: 16),
            Text(
              showBranches ? 'Cash sales by branch' : 'Cash sales by teller',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              showBranches
                  ? 'Cash sales less expenses and drawings, including all staff.'
                  : 'Cash sales less expenses and drawings recorded by each teller.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Center(child: CircularProgressIndicator())
            else if (_error != null)
              Card(
                child: ListTile(
                  title: Text(_error!),
                  trailing: IconButton(
                    tooltip: 'Retry',
                    onPressed: _load,
                    icon: const Icon(Icons.refresh),
                  ),
                ),
              )
            else if (items.isEmpty)
              Text(
                showBranches
                    ? 'No active branches found.'
                    : 'No tellers found for this day.',
              )
            else
              ...items.map(
                (item) => Card(
                  child: ListTile(
                    title: Text(item['name']?.toString() ?? ''),
                    subtitle: Text(
                      showBranches
                          ? 'Net cash sales: ${_amount(item['net_cash_sales'])}'
                          : 'Net cash sales: ${_amount(item['net_cash_sales'])}\n'
                                'Cashbox: ${_amount(item['cashbox'])} · Credit sales: ${_amount(item['credit_sales'])}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () =>
                        showBranches ? _openBranch(item) : _openTeller(item),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TellerCashAccountDetail extends StatefulWidget {
  final String token;
  final String tellerId;
  final String date;
  final String branchId;

  const _TellerCashAccountDetail({
    required this.token,
    required this.tellerId,
    required this.date,
    required this.branchId,
  });

  @override
  State<_TellerCashAccountDetail> createState() =>
      _TellerCashAccountDetailState();
}

class _TellerCashAccountDetailState extends State<_TellerCashAccountDetail> {
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await DailyCashAccountsApi.getTeller(
        token: widget.token,
        tellerId: widget.tellerId,
        date: widget.date,
        branchId: widget.branchId,
      );
      if (!mounted) return;
      setState(() {
        _data = result;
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

  void _openRecords(String category, List<Map<String, dynamic>> records) {
    final filtered = records
        .where((item) => item['category'] == category)
        .toList();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: Text(category == 'Expense' ? 'Expenses' : 'Drawings'),
          ),
          body: filtered.isEmpty
              ? const Center(child: Text('No records for this day.'))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: filtered
                      .map(
                        (record) => Card(
                          child: ListTile(
                            title: Text(
                              record['reason']?.toString() ?? category,
                            ),
                            subtitle: Text(
                              [
                                if (record['server_accepted_at'] != null)
                                  'Accepted by server: ${record['server_accepted_at']}',
                                if (record['client_created_at'] != null)
                                  'Device time (unverified): ${record['client_created_at']}',
                                if (record['server_accepted_at'] == null &&
                                    record['client_created_at'] == null)
                                  'Legacy recorded time (source unknown): ${record['time'] ?? ''}',
                                if ((record['description']?.toString() ?? '')
                                    .isNotEmpty)
                                  record['description'].toString(),
                              ].join('\n'),
                            ),
                            trailing: Text(_amount(record['amount'])),
                          ),
                        ),
                      )
                      .toList(),
                ),
        ),
      ),
    );
  }

  Widget _tile(
    String title,
    String value,
    IconData icon, {
    String? subtitle,
    VoidCallback? onTap,
  }) {
    return Material(
      color: context.appColors.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            border: Border.all(color: context.appColors.border),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: context.appColors.primary),
              const Spacer(),
              Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              if (subtitle != null)
                Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final teller = _data?['teller'] is Map
        ? Map<String, dynamic>.from(_data!['teller'] as Map)
        : <String, dynamic>{};
    final summary = _data?['summary'] is Map
        ? Map<String, dynamic>.from(_data!['summary'] as Map)
        : <String, dynamic>{};
    final records = _rows(_data?['cash_out_breakdown']);
    return Scaffold(
      appBar: AppBar(
        title: Text(teller['name']?.toString() ?? 'Teller account'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_error!),
                  TextButton(onPressed: _load, child: const Text('Retry')),
                ],
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final tileWidth = (constraints.maxWidth - 32 - 12) / 2;
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      Text('${teller['branch_name'] ?? ''} · ${widget.date}'),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          SizedBox(
                            width: tileWidth,
                            height: 156,
                            child: _tile(
                              'Cash sales',
                              _amount(summary['net_cash_sales']),
                              Icons.point_of_sale,
                              subtitle: 'After expenses and drawings',
                            ),
                          ),
                          const SizedBox(width: 12),
                          SizedBox(
                            width: tileWidth,
                            height: 156,
                            child: _tile(
                              'Drawings',
                              _amount(summary['drawings']),
                              Icons.money_off,
                              onTap: () => _openRecords('Drawing', records),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Center(
                        child: SizedBox(
                          width: tileWidth,
                          height: 156,
                          child: _tile(
                            'Expenses',
                            _amount(summary['expenses']),
                            Icons.receipt_long,
                            onTap: () => _openRecords('Expense', records),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Card(
                        child: ExpansionTile(
                          title: const Text('Cashbox details'),
                          children: [
                            for (final row in [
                              ('Gross cash sales', summary['cash_sales']),
                              ('Total cash received', summary['cash_received']),
                              ('Cash repayments', summary['cash_repayments']),
                              (
                                'Other cash received',
                                summary['other_cash_received'],
                              ),
                              ('Other cash out', summary['other_cash_out']),
                              ('Expected cashbox', summary['expected_cashbox']),
                              ('Credit sales', summary['credit_sales']),
                            ])
                              ListTile(
                                title: Text(row.$1),
                                trailing: Text(_amount(row.$2)),
                              ),
                            for (final record in records.where(
                              (item) =>
                                  item['category'] != 'Expense' &&
                                  item['category'] != 'Drawing',
                            ))
                              ListTile(
                                title: Text(
                                  record['reason']?.toString() ??
                                      'Other cash out',
                                ),
                                subtitle: Text(
                                  [
                                    if (record['server_accepted_at'] != null)
                                      'Accepted by server: ${record['server_accepted_at']}',
                                    if (record['client_created_at'] != null)
                                      'Device time (unverified): ${record['client_created_at']}',
                                    if (record['server_accepted_at'] == null &&
                                        record['client_created_at'] == null)
                                      'Legacy recorded time (source unknown): ${record['time'] ?? ''}',
                                    record['description']?.toString() ?? '',
                                  ].where((line) => line.isNotEmpty).join('\n'),
                                ),
                                trailing: Text(_amount(record['amount'])),
                              ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
    );
  }
}
