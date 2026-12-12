import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../services/app_error_handler.dart';
import '../services/platform_admin_api.dart';
import '../utils/clickcircuit_formatters.dart';

class BranchManagerSalesHistoryScreen extends StatefulWidget {
  final String token;
  final String branchId;

  const BranchManagerSalesHistoryScreen({
    super.key,
    required this.token,
    required this.branchId,
  });

  @override
  State<BranchManagerSalesHistoryScreen> createState() =>
      _BranchManagerSalesHistoryScreenState();
}

class _BranchManagerSalesHistoryScreenState
    extends State<BranchManagerSalesHistoryScreen> {
  bool _loading = true;
  String? _error;

  List<Map<String, dynamic>> _sales = [];
  DateTime _selectedDate = DateTime.now();

  @override
  void initState() {
    super.initState();
    _loadSales();
  }

  Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return value;
    }

    if (value is Map) {
      return value.map((key, value) => MapEntry(key.toString(), value));
    }

    return {};
  }

  double _amount(dynamic value) {
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  String _money(dynamic value) {
    return ClickCircuitFormatters.money(value);
  }

  DateTime? _parseDate(dynamic value) {
    return DateTime.tryParse(value?.toString() ?? '')?.toLocal();
  }

  bool _sameDate(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  String _dateText(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/'
        '${date.month.toString().padLeft(2, '0')}/'
        '${date.year}';
  }

  String _timeText(DateTime? date) {
    if (date == null) return '-';

    return '${date.hour.toString().padLeft(2, '0')}:'
        '${date.minute.toString().padLeft(2, '0')}';
  }

  String _paymentLabel(dynamic value) {
    switch (value?.toString().toLowerCase()) {
      case 'credit':
        return 'CREDIT SALE';
      case 'cash':
        return 'CASH SALE';
      default:
        return value?.toString().toUpperCase() ?? 'UNKNOWN';
    }
  }

  Future<void> _loadSales() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final uri = Uri.parse(
        '${PlatformAdminApi.baseUrl}/api/sales/history/',
      ).replace(queryParameters: {'branch_id': widget.branchId});

      final response = await http
          .get(
            uri,
            headers: {
              'Authorization': 'Token ${widget.token}',
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 20));

      final decoded = ClickCircuitErrorHandler.decodeResponse(response);

      dynamic records = decoded;

      if (decoded is Map) {
        records =
            decoded['sales'] ?? decoded['results'] ?? decoded['data'] ?? [];
      }

      if (records is! List) {
        throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
      }

      final sales = records
          .map((item) => _asMap(item))
          .where((item) => item.isNotEmpty)
          .toList();

      sales.sort((a, b) {
        final first = _parseDate(a['server_accepted_at'] ?? a['created_at']);
        final second = _parseDate(b['server_accepted_at'] ?? b['created_at']);

        return (second ?? DateTime(1970)).compareTo(first ?? DateTime(1970));
      });

      if (!mounted) return;

      setState(() {
        _sales = sales;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _loading = false;
        _error = ClickCircuitErrorHandler.message(error);
      });
    }
  }

  List<Map<String, dynamic>> get _filteredSales {
    return _sales.where((sale) {
      final date = _parseDate(sale['server_accepted_at'] ?? sale['created_at']);

      if (date == null || !_sameDate(date, _selectedDate)) {
        return false;
      }

      final status = sale['status']?.toString().toLowerCase() ?? 'completed';

      return status == 'completed';
    }).toList();
  }

  double get _dailyTotal {
    return _filteredSales.fold<double>(
      0,
      (total, sale) => total + _amount(sale['total']),
    );
  }

  Future<void> _chooseDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );

    if (selected != null && mounted) {
      setState(() {
        _selectedDate = selected;
      });
    }
  }

  void _showReceipt(Map<String, dynamic> sale) {
    final rawItems = sale['items'];
    final items = rawItems is List ? rawItems : [];

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Sale Receipt',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    'Receipt: ${sale['receipt_number'] ?? sale['id'] ?? '-'}',
                  ),
                  const SizedBox(height: 8),
                  if (sale['client_created_at'] != null)
                    Text(
                      'Device time (unverified): '
                      '${_timeText(_parseDate(sale['client_created_at']))}',
                    ),
                  if (sale['server_accepted_at'] != null)
                    Text(
                      'Accepted by server: '
                      '${_timeText(_parseDate(sale['server_accepted_at']))}',
                    ),
                  if (sale['client_created_at'] == null &&
                      sale['server_accepted_at'] == null)
                    Text(
                      'Legacy recorded time (source unknown): '
                      '${_timeText(_parseDate(sale['created_at']))}',
                    ),
                  Text('Payment: ${_paymentLabel(sale['payment_method'])}'),
                  Text(
                    'Cashier: ${sale['cashier_name'] ?? sale['cashier'] ?? '-'}',
                  ),
                  const Divider(height: 28),
                  ...items.map((rawItem) {
                    final item = _asMap(rawItem);

                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('${item['product_name'] ?? 'Product'}'),
                      subtitle: Text(
                        'Quantity: ${item['quantity'] == null ? '-' : ClickCircuitFormatters.stock(item['quantity'])}'
                        ' × ${_money(item['unit_price'])}',
                      ),
                      trailing: Text(_money(item['line_total'])),
                    );
                  }),
                  const Divider(),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      'Total: ${_money(sale['total'])}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final sales = _filteredSales;

    return RefreshIndicator(
      onRefresh: _loadSales,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Daily Sales Records',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                tooltip: 'Refresh',
                onPressed: _loading ? null : _loadSales,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _chooseDate,
            icon: const Icon(Icons.calendar_today),
            label: Text(_dateText(_selectedDate)),
          ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Sales total for selected day'),
                  const SizedBox(height: 8),
                  Text(
                    _money(_dailyTotal),
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 6),
                  Text('${sales.length} completed transactions'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(30),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: _loadSales,
                    child: const Text('Try again'),
                  ),
                ],
              ),
            )
          else if (sales.isEmpty)
            const Padding(
              padding: EdgeInsets.all(30),
              child: Center(child: Text('No sales recorded for this date.')),
            )
          else
            ...sales.map((sale) {
              return Card(
                child: ListTile(
                  title: Text(sale['receipt_number']?.toString() ?? 'Sale'),
                  subtitle: Text(
                    '${_timeText(_parseDate(sale['server_accepted_at'] ?? sale['created_at']))}'
                    '${sale['client_created_at'] == null ? '' : ' · device claimed ${_timeText(_parseDate(sale['client_created_at']))} (unverified)'}'
                    ' • ${_paymentLabel(sale['payment_method'])}',
                  ),
                  trailing: Text(
                    _money(sale['total']),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  onTap: () => _showReceipt(sale),
                ),
              );
            }),
        ],
      ),
    );
  }
}
