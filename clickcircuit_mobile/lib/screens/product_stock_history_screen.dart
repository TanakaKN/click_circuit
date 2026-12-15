import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';
import '../services/platform_admin_api.dart';
import '../utils/clickcircuit_formatters.dart';

class ProductStockHistoryScreen extends StatefulWidget {
  final String token;
  final String productId;
  final String productName;

  const ProductStockHistoryScreen({
    super.key,
    required this.token,
    required this.productId,
    required this.productName,
  });

  @override
  State<ProductStockHistoryScreen> createState() =>
      _ProductStockHistoryScreenState();
}

class _ProductStockHistoryScreenState extends State<ProductStockHistoryScreen> {
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  String? _historyLimitation;
  List<Map<String, dynamic>> _movements = [];
  int _count = 0;
  int? _nextOffset;

  @override
  void initState() {
    super.initState();
    _load();
  }

  List<Map<String, dynamic>> _rows(dynamic value) => value is List
      ? value.whereType<Map>().map(Map<String, dynamic>.from).toList()
      : <Map<String, dynamic>>[];

  Future<void> _load({bool loadMore = false}) async {
    if (loadMore && _nextOffset == null) return;
    setState(() {
      if (loadMore) {
        _loadingMore = true;
      } else {
        _loading = true;
        _error = null;
        _nextOffset = null;
      }
    });
    try {
      final result = await PlatformAdminApi.getProductStockHistory(
        token: widget.token,
        productId: widget.productId,
        offset: loadMore ? _nextOffset! : 0,
      );
      final rows = _rows(result['results']);
      if (!mounted) return;
      setState(() {
        if (loadMore) {
          _movements = [..._movements, ...rows];
        } else {
          _movements = rows;
        }
        _count = int.tryParse(result['count']?.toString() ?? '') ?? rows.length;
        _nextOffset = int.tryParse(result['next_offset']?.toString() ?? '');
        _historyLimitation = result['history_complete'] == true
            ? null
            : result['opening_balance_limitation']?.toString() ??
                  'The movement history cannot be verified as complete.';
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(error);
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  String _date(dynamic value) {
    final date = DateTime.tryParse(value?.toString() ?? '')?.toLocal();
    if (date == null) return value?.toString() ?? 'Unknown date';
    return '${date.day.toString().padLeft(2, '0')} '
        '${_month(date.month)} ${date.year}, '
        '${date.hour.toString().padLeft(2, '0')}:'
        '${date.minute.toString().padLeft(2, '0')}';
  }

  String _month(int month) => const [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ][month - 1];

  Widget _movementTile(Map<String, dynamic> movement) {
    final change =
        double.tryParse(movement['quantity_change']?.toString() ?? '') ?? 0;
    final balance = movement['quantity_after']?.toString() ?? '—';
    final color = change >= 0
        ? context.appColors.success
        : context.appColors.danger;
    final details = <String>[
      movement['movement_type_display']?.toString() ?? '',
      movement['branch_name']?.toString() ?? '',
      if ((movement['responsible_user']?.toString() ?? '').isNotEmpty)
        'By ${movement['responsible_user']}',
      if ((movement['reference']?.toString() ?? '').isNotEmpty)
        'Ref ${movement['reference']}',
      if ((movement['notes']?.toString() ?? '').isNotEmpty)
        movement['notes'].toString(),
    ].where((part) => part.isNotEmpty).toList();
    final claimedAt = movement['client_created_at'];
    final acceptedAt = movement['server_accepted_at'];
    final timeDetails = claimedAt != null
        ? 'Device time claimed: ${_date(claimedAt)}\n'
              'Accepted by server: ${_date(acceptedAt)}'
        : acceptedAt != null
        ? 'Accepted by server: ${_date(acceptedAt)}'
        : _date(movement['created_at']);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        title: Text(
          movement['description']?.toString() ?? 'Stock movement',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Text('$timeDetails\n${details.join(' · ')}'),
        ),
        isThreeLine: true,
        trailing: SizedBox(
          width: 76,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${change > 0 ? '+' : ''}${ClickCircuitFormatters.stock(change)}',
                style: TextStyle(color: color, fontWeight: FontWeight.w700),
              ),
              const Text('Balance', style: TextStyle(fontSize: 10)),
              Text(
                ClickCircuitFormatters.stock(balance),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${widget.productName} · Stock History')),
      body: _loading && _movements.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _movements.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    '$_count recorded movements · newest first',
                    style: TextStyle(color: context.appColors.muted),
                  ),
                  if (_historyLimitation != null)
                    Card(
                      color: context.appColors.amberTint,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          'History is incomplete: $_historyLimitation '
                          'Recorded balances are shown without inventing older movements.',
                        ),
                      ),
                    ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'Could not load additional history: $_error',
                        style: TextStyle(color: context.appColors.danger),
                      ),
                    ),
                  if (_movements.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'No stock movements have been recorded for this product.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ..._movements.map(_movementTile),
                  if (_nextOffset != null)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: OutlinedButton.icon(
                          onPressed: _loadingMore
                              ? null
                              : () => _load(loadMore: true),
                          icon: _loadingMore
                              ? const SizedBox.square(
                                  dimension: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.expand_more),
                          label: Text(
                            _loadingMore ? 'Loading' : 'Load older movements',
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}
