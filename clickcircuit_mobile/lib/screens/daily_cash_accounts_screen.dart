import 'package:flutter/material.dart';

import '../services/app_error_handler.dart';

import '../services/daily_cash_accounts_api.dart';

class DailyCashAccountsScreen extends StatefulWidget {
  final String token;
  final String branchId;
  final bool allowBranchSelection;

  const DailyCashAccountsScreen({
    super.key,
    required this.token,
    this.branchId = '',
    this.allowBranchSelection = true,
  });

  @override
  State<DailyCashAccountsScreen> createState() =>
      _DailyCashAccountsScreenState();
}

class _DailyCashAccountsScreenState extends State<DailyCashAccountsScreen> {
  late DateTime _date = DateTime.now();
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _tellers = [];
  List<Map<String, dynamic>> _branches = [];
  Map<String, dynamic> _totals = const {};
  String _branchId = '';

  @override
  void initState() {
    super.initState();
    _branchId = widget.branchId;
    _load();
  }

  String get _dateText =>
      '${_date.year.toString().padLeft(4, '0')}-'
      '${_date.month.toString().padLeft(2, '0')}-'
      '${_date.day.toString().padLeft(2, '0')}';

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await DailyCashAccountsApi.getAccounts(
        token: widget.token,
        date: _dateText,
        branchId: widget.allowBranchSelection ? _branchId : widget.branchId,
      );
      if (!mounted) return;
      setState(() {
        _branches = result['branches'] is List
            ? (result['branches'] as List)
                  .whereType<Map>()
                  .map((item) => Map<String, dynamic>.from(item))
                  .toList()
            : [];
        _tellers = result['tellers'] is List
            ? (result['tellers'] as List)
                  .whereType<Map>()
                  .map((item) => Map<String, dynamic>.from(item))
                  .toList()
            : [];
        _totals = result['totals'] is Map
            ? Map<String, dynamic>.from(result['totals'] as Map)
            : const {};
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

  Future<void> _selectDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (selected != null) {
      setState(() => _date = selected);
      await _load();
    }
  }

  String _money(dynamic value) =>
      'USD ${(double.tryParse(value?.toString() ?? '') ?? 0).toStringAsFixed(2)}';

  Future<void> _openDetail(Map<String, dynamic> teller) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _TellerCashAccountDetail(
          token: widget.token,
          tellerId: teller['teller_id'].toString(),
          date: _dateText,
          branchId: widget.allowBranchSelection ? _branchId : widget.branchId,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('DAILY CASH ACCOUNTS'),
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
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.all(16),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  OutlinedButton.icon(
                    onPressed: _selectDate,
                    icon: const Icon(Icons.calendar_today_outlined),
                    label: Text(_dateText),
                  ),
                  if (widget.allowBranchSelection)
                    DropdownButtonFormField<String>(
                      initialValue: _branchId.isEmpty ? null : _branchId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Branch',
                        constraints: BoxConstraints(maxWidth: 260),
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('All branches'),
                        ),
                        ..._branches.map(
                          (branch) => DropdownMenuItem(
                            value: branch['id'].toString(),
                            child: Text(branch['name'].toString()),
                          ),
                        ),
                      ],
                      onChanged: (value) {
                        setState(() => _branchId = value ?? '');
                        _load();
                      },
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (_loading)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: CircularProgressIndicator(),
                  ),
                )
              else if (_error != null)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_error!),
                  ),
                )
              else
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      Container(
                        color: const Color(0xFFF1F5F9),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 14,
                        ),
                        child: const Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Name',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            SizedBox(
                              width: 100,
                              child: Text(
                                'Cashbox',
                                textAlign: TextAlign.right,
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            SizedBox(
                              width: 110,
                              child: Text(
                                'Credit Sales',
                                textAlign: TextAlign.right,
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                      ),
                      ..._tellers.map(
                        (teller) => InkWell(
                          onTap: () => _openDetail(teller),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 14,
                            ),
                            decoration: const BoxDecoration(
                              border: Border(
                                top: BorderSide(color: Color(0xFFE4E8EF)),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    teller['name'].toString(),
                                    style: const TextStyle(
                                      color: Color(0xFF155EEF),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: 100,
                                  child: Text(
                                    _money(teller['cashbox']),
                                    textAlign: TextAlign.right,
                                  ),
                                ),
                                SizedBox(
                                  width: 110,
                                  child: Text(
                                    _money(teller['credit_sales']),
                                    textAlign: TextAlign.right,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 14,
                        ),
                        decoration: const BoxDecoration(
                          border: Border(
                            top: BorderSide(color: Color(0xFFE4E8EF)),
                          ),
                          color: Color(0xFFFAFBFC),
                        ),
                        child: Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Total',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            SizedBox(
                              width: 100,
                              child: Text(
                                _money(_totals['cashbox']),
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 110,
                              child: Text(
                                _money(_totals['credit_sales']),
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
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
      if (mounted) {
        setState(() {
          _data = result;
          _loading = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = ClickCircuitErrorHandler.message(error);
          _loading = false;
        });
      }
    }
  }

  String _money(dynamic value) =>
      'USD ${(double.tryParse(value?.toString() ?? '') ?? 0).toStringAsFixed(2)}';

  @override
  Widget build(BuildContext context) {
    final teller = _data?['teller'] is Map
        ? Map<String, dynamic>.from(_data!['teller'] as Map)
        : const <String, dynamic>{};
    final summary = _data?['summary'] is Map
        ? Map<String, dynamic>.from(_data!['summary'] as Map)
        : const <String, dynamic>{};
    final records = _data?['cash_out_breakdown'] is List
        ? (_data!['cash_out_breakdown'] as List)
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList()
        : <Map<String, dynamic>>[];

    return Scaffold(
      appBar: AppBar(
        title: Text(teller['name']?.toString() ?? 'Teller account'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(_error!))
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            teller['name']?.toString() ?? '',
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text('Branch: ${teller['branch_name'] ?? ''}'),
                          const SizedBox(height: 12),
                          for (final row in [
                            ('Total cash received', summary['cash_received']),
                            ('Expenses', summary['expenses']),
                            ('Drawings', summary['drawings']),
                            ('Other cash out', summary['other_cash_out']),
                            (
                              'Total cash paid out',
                              summary['total_cash_paid_out'],
                            ),
                            ('Expected cashbox', summary['expected_cashbox']),
                            ('Credit sales', summary['credit_sales']),
                          ])
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  Expanded(child: Text(row.$1)),
                                  Text(
                                    _money(row.$2),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        Container(
                          color: const Color(0xFFF1F5F9),
                          padding: const EdgeInsets.all(12),
                          child: const Row(
                            children: [
                              SizedBox(width: 65, child: Text('Time')),
                              Expanded(child: Text('Category')),
                              Expanded(child: Text('Reason / Description')),
                              SizedBox(
                                width: 90,
                                child: Text(
                                  'Amount',
                                  textAlign: TextAlign.right,
                                ),
                              ),
                            ],
                          ),
                        ),
                        ...records.map(
                          (record) => Container(
                            padding: const EdgeInsets.all(12),
                            decoration: const BoxDecoration(
                              border: Border(
                                top: BorderSide(color: Color(0xFFE4E8EF)),
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: 65,
                                  child: Text(record['time'].toString()),
                                ),
                                Expanded(
                                  child: Text(record['category'].toString()),
                                ),
                                Expanded(
                                  child: Text(
                                    (record['description']
                                                ?.toString()
                                                .isNotEmpty ==
                                            true)
                                        ? record['description'].toString()
                                        : record['reason'].toString(),
                                  ),
                                ),
                                SizedBox(
                                  width: 90,
                                  child: Text(
                                    _money(record['amount']),
                                    textAlign: TextAlign.right,
                                  ),
                                ),
                              ],
                            ),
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
}
