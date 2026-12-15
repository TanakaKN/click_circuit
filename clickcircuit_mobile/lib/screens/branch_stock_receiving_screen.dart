import 'package:flutter/material.dart';

import '../services/app_error_handler.dart';
import '../services/platform_admin_api.dart';
import '../services/transaction_sync_service.dart';

class BranchStockReceivingScreen extends StatefulWidget {
  final String token;
  final String username;
  final String branchId;
  final String branchName;

  const BranchStockReceivingScreen({
    super.key,
    required this.token,
    this.username = '',
    required this.branchId,
    required this.branchName,
  });

  @override
  State<BranchStockReceivingScreen> createState() =>
      _BranchStockReceivingScreenState();
}

class _BranchStockReceivingScreenState
    extends State<BranchStockReceivingScreen> {
  final _formKey = GlobalKey<FormState>();
  final _search = TextEditingController();
  final _quantity = TextEditingController();
  final _supplier = TextEditingController();
  final _reference = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _selectedId;
  String? _pendingReceiveEventId;
  Map<String, dynamic>? _pendingReceivePayload;
  List<Map<String, dynamic>> _products = [];

  @override
  void initState() {
    super.initState();
    _search.addListener(_refreshSearch);
    _load();
  }

  void _refreshSearch() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _search.removeListener(_refreshSearch);
    _search.dispose();
    _quantity.dispose();
    _supplier.dispose();
    _reference.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _items(dynamic response) {
    dynamic raw = response;
    if (raw is Map) raw = raw['results'] ?? raw['products'] ?? raw['data'];
    if (raw is Map) raw = raw['results'] ?? raw['products'];
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final response = await PlatformAdminApi.getProducts(token: widget.token);
      if (!mounted) return;
      setState(() => _products = _items(response));
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ClickCircuitErrorHandler.message(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _selectProduct(String? value) {
    setState(() => _selectedId = value);
    // The selection is stored in _selectedId, so clearing the filter keeps it.
    if (value != null) _search.clear();
  }

  Future<void> _receive() async {
    if (_saving || !_formKey.currentState!.validate()) return;
    final product = _products.where((p) => p['id']?.toString() == _selectedId);
    if (product.isEmpty) return;
    final quantity = double.tryParse(_quantity.text.trim());
    if (quantity == null || quantity <= 0) return;
    final productName = product.first['name']?.toString() ?? 'Product';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm stock receipt'),
        content: Text(
          'Receive ${_quantity.text.trim()} units of $productName into ${widget.branchName} from ${_supplier.text.trim()}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Confirm receipt'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final eventId =
        _pendingReceiveEventId ?? TransactionSyncService.newEventId();
    final payload =
        _pendingReceivePayload ??
        <String, dynamic>{
          'branch_id': widget.branchId,
          'product_id': _selectedId!,
          'quantity': _quantity.text.trim(),
          'reference': _reference.text.trim(),
          'notes': 'Supplier: ${_supplier.text.trim()}',
        };
    _pendingReceiveEventId = eventId;
    _pendingReceivePayload = payload;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await PlatformAdminApi.receiveStock(
        token: widget.token,
        clientEventId: eventId,
        branchId: payload['branch_id'] as String,
        productId: payload['product_id'] as String,
        quantity: payload['quantity'] as String,
        reference: payload['reference'] as String,
        notes: payload['notes'] as String,
      );
      if (!mounted) return;
      _pendingReceiveEventId = null;
      _pendingReceivePayload = null;
      _quantity.clear();
      _reference.clear();
      setState(() => _selectedId = null);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Stock receipt saved and branch inventory updated.'),
        ),
      );
    } catch (e) {
      if (ClickCircuitErrorHandler.isTransactionOutcomeUnknown(e)) {
        if (widget.username.trim().isEmpty) {
          if (mounted) {
            setState(() {
              _error = ClickCircuitErrorHandler.transactionUnknownMessage;
            });
          }
          return;
        }
        try {
          await TransactionSyncService.enqueue(
            eventType: 'stock_receive',
            actorUsername: widget.username,
            payload: payload,
            eventId: eventId,
          );
          if (!mounted) return;
          _pendingReceiveEventId = null;
          _pendingReceivePayload = null;
          _quantity.clear();
          _reference.clear();
          setState(() => _selectedId = null);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Stock receipt saved offline and pending sync.'),
            ),
          );
        } catch (queueError, stackTrace) {
          if (!mounted) return;
          ClickCircuitErrorHandler.log(
            'stock receipt retry could not be queued',
            queueError,
            stackTrace: stackTrace,
          );
          setState(() {
            _error =
                '${ClickCircuitErrorHandler.transactionUnknownMessage} '
                'Request ID: $eventId. Retry this same request before '
                'recording another receipt. '
                '${ClickCircuitErrorHandler.message(queueError)}';
          });
        }
      } else if (mounted) {
        _pendingReceiveEventId = null;
        _pendingReceivePayload = null;
        setState(() => _error = ClickCircuitErrorHandler.message(e));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final filtered = _products.where((p) {
      final text = '${p['name'] ?? ''} ${p['sku'] ?? ''} ${p['barcode'] ?? ''}'
          .toLowerCase();
      return text.contains(query) || p['id']?.toString() == _selectedId;
    }).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Stock Receiving')),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Form(
                key: _formKey,
                child: ListView(
                  padding: const EdgeInsets.all(18),
                  children: [
                    Text(
                      'Receiving into ${widget.branchName}',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Select an existing catalogue product, then record the delivery. This adds to current stock; it does not overwrite the balance.',
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: _search,
                      enabled: !_saving && _pendingReceivePayload == null,
                      decoration: const InputDecoration(
                        labelText: 'Search products by name, SKU or barcode',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_products.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text(
                          'No catalogue products found. Ask the Shop Owner to create products first.',
                        ),
                      ),
                    if (_products.isNotEmpty)
                      DropdownButtonFormField<String>(
                        key: ValueKey(_selectedId),
                        initialValue:
                            filtered.any(
                              (p) => p['id']?.toString() == _selectedId,
                            )
                            ? _selectedId
                            : null,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Product',
                          border: OutlineInputBorder(),
                        ),
                        items: filtered
                            .map(
                              (p) => DropdownMenuItem<String>(
                                value: p['id'].toString(),
                                child: Text(
                                  '${p['name']} (${p['sku'] ?? ''})',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: _saving || _pendingReceivePayload != null
                            ? null
                            : _selectProduct,
                        validator: (value) =>
                            value == null ? 'Select a product.' : null,
                      ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _quantity,
                      enabled: !_saving && _pendingReceivePayload == null,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Quantity received',
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) {
                        final number = double.tryParse(value?.trim() ?? '');
                        if (number == null || number <= 0) {
                          return 'Enter a quantity greater than zero.';
                        }
                        if (RegExp(
                              r'^\d+(\.\d{1,3})?$',
                            ).hasMatch(value!.trim()) ==
                            false) {
                          return 'Use up to three decimal places.';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _supplier,
                      enabled: !_saving && _pendingReceivePayload == null,
                      decoration: const InputDecoration(
                        labelText: 'Supplier name',
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) => (value?.trim().isEmpty ?? true)
                          ? 'Enter the supplier.'
                          : null,
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _reference,
                      enabled: !_saving && _pendingReceivePayload == null,
                      maxLength: 150,
                      decoration: const InputDecoration(
                        labelText:
                            'Delivery note / invoice reference (optional)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                      TextButton(
                        onPressed: _saving ? null : _load,
                        child: const Text('Retry loading products'),
                      ),
                    ],
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: _saving || _products.isEmpty ? null : _receive,
                      icon: _saving
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.inventory),
                      label: Text(
                        _saving ? 'Saving receipt...' : 'Receive Stock',
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
