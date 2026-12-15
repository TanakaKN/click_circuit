import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';
import '../services/creditors_api.dart';
import '../services/offline_store.dart';
import '../services/platform_admin_api.dart';
import '../services/stock_transfers_api.dart';
import '../services/transaction_sync_service.dart';
import '../utils/clickcircuit_formatters.dart';

class StockTransfersScreen extends StatefulWidget {
  final String token;

  const StockTransfersScreen({super.key, required this.token});

  @override
  State<StockTransfersScreen> createState() => _StockTransfersScreenState();
}

class _StockTransfersScreenState extends State<StockTransfersScreen> {
  final _referenceController = TextEditingController();
  DateTime? _startDate;
  DateTime? _endDate;
  String _sourceBranchId = '';
  String _destinationBranchId = '';
  String _creditorId = '';
  String _transferType = '';
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _branches = [];
  List<Map<String, dynamic>> _creditors = [];
  List<Map<String, dynamic>> _transfers = [];

  @override
  void initState() {
    super.initState();
    _loadFilters();
  }

  @override
  void dispose() {
    _referenceController.dispose();
    super.dispose();
  }

  String _date(DateTime? date) => date == null
      ? ''
      : '${date.year.toString().padLeft(4, '0')}-'
            '${date.month.toString().padLeft(2, '0')}-'
            '${date.day.toString().padLeft(2, '0')}';

  String _id(dynamic value) {
    if (value is Map) return (value['id'] ?? '').toString();
    return value?.toString() ?? '';
  }

  List<Map<String, dynamic>> _maps(dynamic value) => value is List
      ? value.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
      : [];

  Future<void> _loadFilters() async {
    try {
      final results = await Future.wait([
        PlatformAdminApi.getOwnerBranches(token: widget.token),
        CreditorsApi.getCreditors(token: widget.token),
      ]);
      if (!mounted) return;
      final branchResponse = results[0];
      final creditorResponse = results[1];
      setState(() {
        _branches =
            _maps(branchResponse['branches'] ?? branchResponse['results'])
                .where(
                  (row) =>
                      (row['status']?.toString().toLowerCase() ?? 'active') ==
                      'active',
                )
                .toList();
        _creditors = _maps(
          creditorResponse['creditors'],
        ).where((row) => row['active'] != false).toList();
      });
      await _loadHistory();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(error);
        _loading = false;
      });
    }
  }

  Future<void> _loadHistory({String? clientEventId}) async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await StockTransfersApi.list(
        token: widget.token,
        startDate: _date(_startDate),
        endDate: _date(_endDate),
        sourceBranchId: _sourceBranchId,
        destinationBranchId: _destinationBranchId,
        creditorId: _creditorId,
        transferType: _transferType,
        reference: _referenceController.text.trim(),
        clientEventId: clientEventId,
      );
      if (!mounted) return;
      setState(() {
        _transfers = _maps(result['results']);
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

  Future<void> _chooseDate({required bool start}) async {
    final selected = await showDatePicker(
      context: context,
      initialDate: (start ? _startDate : _endDate) ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (selected == null || !mounted) return;
    setState(() {
      if (start) {
        _startDate = selected;
        if (_endDate != null && _endDate!.isBefore(selected)) {
          _endDate = selected;
        }
      } else {
        _endDate = selected;
        if (_startDate != null && _startDate!.isAfter(selected)) {
          _startDate = selected;
        }
      }
    });
    await _loadHistory();
  }

  String _money(dynamic value) => '\$${ClickCircuitFormatters.amount(value)}';

  String _when(dynamic value) {
    final date = DateTime.tryParse(value?.toString() ?? '')?.toLocal();
    if (date == null) return '';
    return '${date.day.toString().padLeft(2, '0')}/'
        '${date.month.toString().padLeft(2, '0')}/${date.year} '
        '${date.hour.toString().padLeft(2, '0')}:'
        '${date.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _showDetails(Map<String, dynamic> transfer) async {
    final items = _maps(transfer['items']);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(transfer['reference']?.toString() ?? 'Stock transfer'),
        content: SizedBox(
          width: 600,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(transfer['transfer_type_display']?.toString() ?? ''),
                Text('From: ${transfer['source_branch'] ?? ''}'),
                if (transfer['destination_branch'] != null)
                  Text('To branch: ${transfer['destination_branch']}'),
                if (transfer['creditor'] != null)
                  Text('Creditor: ${transfer['creditor']}'),
                Text('Date: ${_when(transfer['occurred_at'])}'),
                Text('Responsible: ${transfer['performed_by'] ?? ''}'),
                if (transfer['reason']?.toString().isNotEmpty == true)
                  Text('Reason: ${transfer['reason']}'),
                const SizedBox(height: 12),
                const Divider(),
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        Expanded(child: Text(item['product_name'].toString())),
                        Text(
                          '${ClickCircuitFormatters.stock(item['quantity'])} × '
                          '${_money(item['unit_cost_price'])} = '
                          '${_money(item['total_cost'])}',
                        ),
                      ],
                    ),
                  ),
                const Divider(),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    'Total ${_money(transfer['total_cost'])}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _branchFilter({
    required String label,
    required String value,
    required ValueChanged<String?> onChanged,
  }) => SizedBox(
    width: 220,
    child: DropdownButtonFormField<String>(
      initialValue: value.isEmpty ? '' : value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        DropdownMenuItem(value: '', child: Text('All $label')),
        ..._branches.map(
          (branch) => DropdownMenuItem(
            value: _id(branch['id']),
            child: Text(branch['name']?.toString() ?? 'Branch'),
          ),
        ),
      ],
      onChanged: onChanged,
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('STOCK TRANSFER'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: _branches.isEmpty
                  ? null
                  : () async {
                      final changed = await Navigator.of(context).push<bool>(
                        MaterialPageRoute(
                          builder: (_) => NewStockTransferScreen(
                            token: widget.token,
                            branches: _branches,
                            creditors: _creditors,
                          ),
                        ),
                      );
                      if (changed == true) await _loadHistory();
                    },
              icon: const Icon(Icons.add),
              label: const Text('New Transfer'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _loadHistory,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'Transfer History',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton(
                    onPressed: () => _chooseDate(start: true),
                    child: Text(
                      'From ${_date(_startDate).isEmpty ? 'any date' : _date(_startDate)}',
                    ),
                  ),
                  OutlinedButton(
                    onPressed: () => _chooseDate(start: false),
                    child: Text(
                      'To ${_date(_endDate).isEmpty ? 'today' : _date(_endDate)}',
                    ),
                  ),
                  _branchFilter(
                    label: 'source branch',
                    value: _sourceBranchId,
                    onChanged: (value) {
                      setState(() => _sourceBranchId = value ?? '');
                      _loadHistory();
                    },
                  ),
                  _branchFilter(
                    label: 'destination branch',
                    value: _destinationBranchId,
                    onChanged: (value) {
                      setState(() => _destinationBranchId = value ?? '');
                      _loadHistory();
                    },
                  ),
                  SizedBox(
                    width: 220,
                    child: DropdownButtonFormField<String>(
                      initialValue: _creditorId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Creditor'),
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('All creditors'),
                        ),
                        ..._creditors.map(
                          (creditor) => DropdownMenuItem(
                            value: _id(creditor['id']),
                            child: Text(creditor['name'].toString()),
                          ),
                        ),
                      ],
                      onChanged: (value) {
                        setState(() => _creditorId = value ?? '');
                        _loadHistory();
                      },
                    ),
                  ),
                  SizedBox(
                    width: 210,
                    child: DropdownButtonFormField<String>(
                      initialValue: _transferType,
                      decoration: const InputDecoration(
                        labelText: 'Transfer type',
                      ),
                      items: const [
                        DropdownMenuItem(value: '', child: Text('All types')),
                        DropdownMenuItem(
                          value: 'branch_to_branch',
                          child: Text('Branch to Branch'),
                        ),
                        DropdownMenuItem(
                          value: 'branch_to_creditor',
                          child: Text('Branch to Creditor'),
                        ),
                      ],
                      onChanged: (value) {
                        setState(() => _transferType = value ?? '');
                        _loadHistory();
                      },
                    ),
                  ),
                  SizedBox(
                    width: 200,
                    child: TextField(
                      controller: _referenceController,
                      decoration: const InputDecoration(
                        labelText: 'Transfer reference',
                        suffixIcon: Icon(Icons.search),
                      ),
                      onSubmitted: (_) => _loadHistory(),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      setState(() {
                        _startDate = null;
                        _endDate = null;
                        _sourceBranchId = '';
                        _destinationBranchId = '';
                        _creditorId = '';
                        _transferType = '';
                        _referenceController.clear();
                      });
                      _loadHistory();
                    },
                    icon: const Icon(Icons.filter_alt_off_outlined),
                    label: const Text('Clear filters'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (_loading)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.all(28),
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
              else if (_transfers.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('No stock transfers match these filters.'),
                  ),
                )
              else
                ..._transfers.map(
                  (transfer) => Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: ListTile(
                      onTap: () => _showDetails(transfer),
                      leading: const CircleAvatar(
                        child: Icon(Icons.swap_horiz_rounded),
                      ),
                      title: Text(
                        '${transfer['reference']} · '
                        '${transfer['transfer_type_display']}',
                      ),
                      subtitle: Text(
                        '${transfer['source_branch']} → '
                        '${transfer['destination_branch'] ?? transfer['creditor']}'
                        ' · ${_when(transfer['occurred_at'])}'
                        ' · ${transfer['product_count']} products'
                        ' · ${transfer['performed_by']}',
                      ),
                      trailing: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            _money(transfer['total_cost']),
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            transfer['status']?.toString() ?? '',
                            style: TextStyle(color: context.appColors.success),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DraftTransferItem {
  final Map<String, dynamic> product;
  final String quantity;

  const _DraftTransferItem(this.product, this.quantity);

  double get unitCost =>
      double.tryParse(product['cost_price']?.toString() ?? '') ?? 0;
  double get numericQuantity => double.tryParse(quantity) ?? 0;
  double get total => unitCost * numericQuantity;
}

class NewStockTransferScreen extends StatefulWidget {
  final String token;
  final List<Map<String, dynamic>> branches;
  final List<Map<String, dynamic>> creditors;

  const NewStockTransferScreen({
    super.key,
    required this.token,
    required this.branches,
    required this.creditors,
  });

  @override
  State<NewStockTransferScreen> createState() => _NewStockTransferScreenState();
}

class _NewStockTransferScreenState extends State<NewStockTransferScreen> {
  final _quantityController = TextEditingController();
  final _reasonController = TextEditingController();
  final _productSearchController = TextEditingController();
  String _transferType = 'branch_to_branch';
  String? _sourceBranchId;
  String? _destinationBranchId;
  String? _creditorId;
  String? _productId;
  bool _loading = true;
  bool _submitting = false;
  bool _uncertain = false;
  String? _error;
  String? _clientEventId;
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _stock = [];
  final List<_DraftTransferItem> _items = [];

  String _id(dynamic value) {
    if (value is Map) return (value['id'] ?? '').toString();
    return value?.toString() ?? '';
  }

  List<Map<String, dynamic>> _maps(dynamic value) => value is List
      ? value.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
      : [];

  @override
  void initState() {
    super.initState();
    _sourceBranchId = widget.branches.isEmpty
        ? null
        : _id(widget.branches.first['id']);
    _loadData();
  }

  @override
  void dispose() {
    _quantityController.dispose();
    _reasonController.dispose();
    _productSearchController.dispose();
    super.dispose();
  }

  void _selectProduct(String? value) {
    setState(() => _productId = value);
    // _productId holds the selection, so clearing the filter keeps it.
    if (value != null) _productSearchController.clear();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final responses = await Future.wait([
        PlatformAdminApi.getProducts(token: widget.token),
        PlatformAdminApi.getBranchStock(token: widget.token),
      ]);
      if (!mounted) return;
      setState(() {
        _products = _maps(
          responses[0]['products'] ?? responses[0]['results'],
        ).where((product) => product['active'] != false).toList();
        _stock = _maps(responses[1]['stock'] ?? responses[1]['results']);
        _loading = false;
        _productId = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(error);
        _loading = false;
      });
    }
  }

  Map<String, dynamic>? _product(String? productId) {
    for (final product in _products) {
      if (_id(product['id']) == productId) return product;
    }
    return null;
  }

  Map<String, dynamic>? _stockFor(String? productId) {
    for (final row in _stock) {
      if (_id(row['branch_id'] ?? row['branch']) == _sourceBranchId &&
          _id(row['product_id'] ?? row['product']) == productId) {
        return row;
      }
    }
    return null;
  }

  List<Map<String, dynamic>> get _availableProducts => _products.where((item) {
    final stock = _stockFor(_id(item['id']));
    final quantity = double.tryParse(stock?['quantity']?.toString() ?? '') ?? 0;
    return quantity > 0 && item['cost_price'] != null;
  }).toList();

  String _branchName(String? id) {
    for (final branch in widget.branches) {
      if (_id(branch['id']) == id) return branch['name']?.toString() ?? '';
    }
    return '';
  }

  String _creditorName(String? id) {
    for (final creditor in widget.creditors) {
      if (_id(creditor['id']) == id) return creditor['name']?.toString() ?? '';
    }
    return '';
  }

  double get _totalCost =>
      _items.fold<double>(0, (total, item) => total + item.total);

  String _money(double value) => '\$${ClickCircuitFormatters.amount(value)}';

  Future<void> _addItem() async {
    final product = _product(_productId);
    final quantity = double.tryParse(_quantityController.text.trim());
    if (product == null || quantity == null || quantity <= 0) {
      setState(
        () => _error = 'Choose a product and enter a positive quantity.',
      );
      return;
    }
    if (_items.any((item) => _id(item.product['id']) == _productId)) {
      setState(() => _error = 'Each product may only be added once.');
      return;
    }
    final available =
        double.tryParse(_stockFor(_productId)?['quantity']?.toString() ?? '') ??
        0;
    if (quantity > available) {
      setState(() => _error = 'Quantity exceeds available source stock.');
      return;
    }
    setState(() {
      _error = null;
      _items.add(_DraftTransferItem(product, _quantityController.text.trim()));
      _productId = null;
      _quantityController.clear();
    });
  }

  Future<bool> _confirmTransfer() async {
    final destination = _transferType == 'branch_to_branch'
        ? _branchName(_destinationBranchId)
        : _creditorName(_creditorId);
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Confirm stock transfer'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Source: ${_branchName(_sourceBranchId)}'),
                    Text(
                      '${_transferType == 'branch_to_branch' ? 'Destination branch' : 'Creditor'}: $destination',
                    ),
                    const SizedBox(height: 12),
                    for (final item in _items)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${item.product['name']} · ${item.quantity}',
                              ),
                            ),
                            Text(
                              '${_money(item.unitCost)} × '
                              '${item.quantity} = ${_money(item.total)}',
                            ),
                          ],
                        ),
                      ),
                    const Divider(),
                    Text('Transfer value: ${_money(_totalCost)}'),
                    Text(
                      'Source stock will decrease by the listed quantities.',
                    ),
                    if (_transferType == 'branch_to_branch')
                      const Text(
                        'Destination stock will increase by the same quantities.',
                      )
                    else
                      Text(
                        'Creditor balance will increase by ${_money(_totalCost)}.',
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Confirm Transfer'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (_sourceBranchId == null ||
        _items.isEmpty ||
        (_transferType == 'branch_to_branch' &&
            (_destinationBranchId == null ||
                _destinationBranchId == _sourceBranchId)) ||
        (_transferType == 'branch_to_creditor' && _creditorId == null)) {
      setState(
        () => _error = 'Complete the transfer details before continuing.',
      );
      return;
    }
    if (!await _confirmTransfer() || !mounted) return;

    final eventId = _clientEventId ??= TransactionSyncService.newEventId();
    final payload = <String, dynamic>{
      'client_event_id': eventId,
      'transfer_type': _transferType,
      'source_branch_id': _sourceBranchId,
      if (_transferType == 'branch_to_branch')
        'destination_branch_id': _destinationBranchId,
      if (_transferType == 'branch_to_creditor') 'creditor_id': _creditorId,
      'reason': _reasonController.text.trim(),
      'items': _items
          .map(
            (item) => {
              'product_id': _id(item.product['id']),
              'quantity': item.quantity,
            },
          )
          .toList(),
    };

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final response = await StockTransfersApi.create(
        token: widget.token,
        body: payload,
      );
      final transfer = response['transfer'];
      if (transfer is! Map) {
        throw const FormatException(
          'The server did not return transfer details.',
        );
      }
      await _invalidateSnapshots(Map<String, dynamic>.from(transfer));
      if (!mounted) return;
      final reference = transfer['reference']?.toString() ?? 'Completed';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Transfer completed: $reference')));
      Navigator.of(context).pop(true);
    } on StockTransferApiException catch (error) {
      if (error.statusCode >= 400 && error.statusCode < 500) {
        if (mounted) {
          setState(() {
            _clientEventId = null;
            _uncertain = false;
            _error = ClickCircuitErrorHandler.message(error);
          });
        }
        return;
      }
      await _verifyAfterError(error, eventId);
    } catch (error) {
      await _verifyAfterError(error, eventId);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _verifyAfterError(Object error, String eventId) async {
    Map<String, dynamic>? confirmed;
    try {
      final result = await StockTransfersApi.list(
        token: widget.token,
        clientEventId: eventId,
      );
      final records = _maps(result['results']);
      if (records.isNotEmpty) confirmed = records.first;
    } catch (_) {
      // Keep the request identifier so the owner can safely retry if status
      // remains uncertain; the server idempotency key prevents a duplicate.
    }
    if (confirmed != null) {
      await _invalidateSnapshots(confirmed);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Transfer completed: ${confirmed['reference']}.'),
          ),
        );
        Navigator.of(context).pop(true);
      }
    } else if (mounted) {
      setState(() {
        _uncertain = true;
        _error =
            '${ClickCircuitErrorHandler.transactionUnknownMessage} '
            'Request ID: $eventId. Use Retry / verify transfer to check '
            'the same request safely.';
      });
    }
  }

  Future<void> _invalidateSnapshots(Map<String, dynamic> transfer) async {
    final source = transfer['source_branch_id']?.toString() ?? '';
    final destination = transfer['destination_branch_id']?.toString() ?? '';
    if (source.isNotEmpty) {
      await OfflineStore.removeSnapshot('catalogue:$source');
    }
    if (destination.isNotEmpty) {
      await OfflineStore.removeSnapshot('catalogue:$destination');
    }
    final creditorId = transfer['creditor_id']?.toString() ?? '';
    if (creditorId.isNotEmpty) {
      await OfflineStore.removeSnapshot('creditor-detail:$creditorId');
      await OfflineStore.removeSnapshot('creditors:owner');
    }
  }

  Widget _formField({
    required String label,
    required String value,
    required List<DropdownMenuItem<String>> items,
    required ValueChanged<String?>? onChanged,
  }) => DropdownButtonFormField<String>(
    initialValue: value.isEmpty ? null : value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: items,
    onChanged: _submitting || _uncertain ? null : onChanged,
  );

  @override
  Widget build(BuildContext context) {
    final sourceRows = widget.branches
        .map(
          (branch) => DropdownMenuItem(
            value: _id(branch['id']),
            child: Text(branch['name']?.toString() ?? 'Branch'),
          ),
        )
        .toList();
    final filteredDestinations = widget.branches
        .where((branch) => _id(branch['id']) != _sourceBranchId)
        .map(
          (branch) => DropdownMenuItem(
            value: _id(branch['id']),
            child: Text(branch['name']?.toString() ?? 'Branch'),
          ),
        )
        .toList();
    final productQuery = _productSearchController.text.trim().toLowerCase();
    final productRows = _availableProducts
        .where((product) {
          if (_id(product['id']) == _productId) return true;
          final text =
              '${product['name'] ?? ''} ${product['sku'] ?? ''} '
                      '${product['barcode'] ?? ''}'
                  .toLowerCase();
          return text.contains(productQuery);
        })
        .map((product) {
          final stock = _stockFor(_id(product['id']));
          return DropdownMenuItem(
            value: _id(product['id']),
            child: Text(
              '${product['name']} · ${ClickCircuitFormatters.stock(stock?['quantity'])} available',
              overflow: TextOverflow.ellipsis,
            ),
          );
        })
        .toList();
    final creditorRows = widget.creditors
        .map(
          (creditor) => DropdownMenuItem(
            value: _id(creditor['id']),
            child: Text(creditor['name']?.toString() ?? 'Creditor'),
          ),
        )
        .toList();

    return Scaffold(
      appBar: AppBar(title: const Text('New Stock Transfer')),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _loadData,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    if (_error != null) ...[
                      Card(
                        color: context.appColors.amberTint,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(_error!),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final width = constraints.maxWidth >= 700
                            ? (constraints.maxWidth - 12) / 2
                            : constraints.maxWidth;
                        return Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          children: [
                            SizedBox(
                              width: width,
                              child: _formField(
                                label: 'Source branch',
                                value: _sourceBranchId ?? '',
                                items: sourceRows,
                                onChanged: (value) => setState(() {
                                  _sourceBranchId = value;
                                  _destinationBranchId = null;
                                  _items.clear();
                                  _productId = null;
                                  _productSearchController.clear();
                                }),
                              ),
                            ),
                            SizedBox(
                              width: width,
                              child: _formField(
                                label: 'Transfer type',
                                value: _transferType,
                                items: const [
                                  DropdownMenuItem(
                                    value: 'branch_to_branch',
                                    child: Text('Branch to Branch'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'branch_to_creditor',
                                    child: Text('Branch to Creditor'),
                                  ),
                                ],
                                onChanged: (value) => setState(() {
                                  _transferType = value ?? 'branch_to_branch';
                                  _destinationBranchId = null;
                                  _creditorId = null;
                                }),
                              ),
                            ),
                            if (_transferType == 'branch_to_branch')
                              SizedBox(
                                width: width,
                                child: _formField(
                                  label: 'Destination branch',
                                  value: _destinationBranchId ?? '',
                                  items: filteredDestinations,
                                  onChanged: (value) => setState(
                                    () => _destinationBranchId = value,
                                  ),
                                ),
                              )
                            else
                              SizedBox(
                                width: width,
                                child: _formField(
                                  label: 'Registered creditor',
                                  value: _creditorId ?? '',
                                  items: creditorRows,
                                  onChanged: (value) =>
                                      setState(() => _creditorId = value),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'Products',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _productSearchController,
                      enabled: !_submitting && !_uncertain,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Search products by name, SKU or barcode',
                        prefixIcon: Icon(Icons.search),
                      ),
                    ),
                    const SizedBox(height: 8),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final compact = constraints.maxWidth < 620;
                        final productField = DropdownButtonFormField<String>(
                          initialValue: _productId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Product',
                          ),
                          items: productRows,
                          onChanged: _submitting || _uncertain
                              ? null
                              : _selectProduct,
                        );
                        final quantityField = TextField(
                          controller: _quantityController,
                          enabled: !_submitting && !_uncertain,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Quantity',
                            helperText: _productId == null
                                ? null
                                : 'Available: ${ClickCircuitFormatters.stock(_stockFor(_productId)?['quantity'])}',
                          ),
                          onChanged: (_) => setState(() {}),
                        );
                        return compact
                            ? Column(
                                children: [
                                  productField,
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(child: quantityField),
                                      const SizedBox(width: 8),
                                      FilledButton.icon(
                                        onPressed: _submitting || _uncertain
                                            ? null
                                            : _addItem,
                                        icon: const Icon(Icons.add),
                                        label: const Text('Add product'),
                                      ),
                                    ],
                                  ),
                                ],
                              )
                            : Row(
                                children: [
                                  Expanded(flex: 3, child: productField),
                                  const SizedBox(width: 12),
                                  Expanded(child: quantityField),
                                  const SizedBox(width: 12),
                                  FilledButton.icon(
                                    onPressed: _submitting || _uncertain
                                        ? null
                                        : _addItem,
                                    icon: const Icon(Icons.add),
                                    label: const Text('Add product'),
                                  ),
                                ],
                              );
                      },
                    ),
                    if (_availableProducts.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 10),
                        child: Text(
                          'No products with available stock and a cost price were found at this branch.',
                        ),
                      ),
                    const SizedBox(height: 12),
                    for (final item in _items)
                      Card(
                        child: ListTile(
                          title: Text(item.product['name'].toString()),
                          subtitle: Text(
                            'Qty ${item.quantity} · Unit cost '
                            '${_money(item.unitCost)} · Total ${_money(item.total)}',
                          ),
                          trailing: IconButton(
                            tooltip: 'Remove product',
                            onPressed: _submitting || _uncertain
                                ? null
                                : () => setState(() => _items.remove(item)),
                            icon: const Icon(Icons.close),
                          ),
                        ),
                      ),
                    if (_items.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          'Transfer value: ${_money(_totalCost)}',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    TextField(
                      controller: _reasonController,
                      enabled: !_submitting && !_uncertain,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        labelText: 'Reason or notes (optional)',
                        alignLabelWithHint: true,
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: _submitting ? null : _submit,
                      icon: _submitting
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.check_circle_outline),
                      label: Text(
                        _submitting
                            ? 'Processing transfer…'
                            : _uncertain
                            ? 'Retry / verify transfer'
                            : 'Review and transfer',
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
