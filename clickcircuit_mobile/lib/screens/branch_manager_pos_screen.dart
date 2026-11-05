import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../services/branch_manager_pos_catalogue.dart';
import '../services/local_auth_service.dart';
import '../services/offline_store.dart';
import '../services/platform_admin_api.dart';
import '../services/pos_formatters.dart';
import '../services/printer_service.dart';
import '../services/transaction_sync_service.dart';

class BranchManagerPosScreen extends StatefulWidget {
  final String token;
  final String branchId;
  final String branchName;

  const BranchManagerPosScreen({
    super.key,
    required this.token,
    required this.branchId,
    this.branchName = 'Branch',
  });

  @override
  State<BranchManagerPosScreen> createState() => _BranchManagerPosScreenState();
}

class _BranchManagerPosScreenState extends State<BranchManagerPosScreen> {
  final TextEditingController _searchController = TextEditingController();

  final TextEditingController _amountController = TextEditingController();

  final TextEditingController _notesController = TextEditingController();

  final TextEditingController _referenceController = TextEditingController();

  List<PosCatalogueItem> _catalogue = [];

  final Map<String, int> _cart = {};

  bool _loading = true;
  bool _processing = false;

  String? _error;
  String _search = '';
  String _paymentMethod = 'cash';

  Map<String, dynamic>? _selectedCreditor;
  List<Map<String, dynamic>> _creditors = [];

  @override
  void initState() {
    super.initState();
    _loadCatalogue();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _amountController.dispose();
    _notesController.dispose();
    _referenceController.dispose();
    super.dispose();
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

  List<Map<String, dynamic>> _extractList(dynamic response, String key) {
    dynamic raw = response;

    if (response is Map) {
      raw = response[key] ?? response['results'] ?? response['data'] ?? [];
    }

    if (raw is! List) return [];

    return raw
        .map((item) => _asMap(item))
        .where((item) => item.isNotEmpty)
        .toList();
  }

  String _id(dynamic value) {
    if (value is Map) {
      return (value['id'] ?? value['creditor_id'] ?? value['product_id'] ?? '')
          .toString();
    }

    return value?.toString() ?? '';
  }

  String _errorMessage(Object error) {
    return error.toString().replaceFirst('Exception: ', '');
  }

  bool _isNetworkError(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('socketexception') ||
        message.contains('clientexception') ||
        message.contains('connection refused') ||
        message.contains('failed host lookup') ||
        message.contains('timeoutexception') ||
        message.contains('network is unreachable');
  }

  void _message(String text) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    final response = await http
        .post(
          Uri.parse('${PlatformAdminApi.baseUrl}$path'),
          headers: {
            'Authorization': 'Token ${widget.token}',
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 30));

    dynamic decoded;

    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      throw Exception(
        'Invalid server response '
        '(HTTP ${response.statusCode}).',
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (decoded is Map) {
        final message =
            decoded['detail'] ??
            decoded['error'] ??
            decoded['message'] ??
            decoded.toString();

        throw Exception(message.toString());
      }

      throw Exception('Request failed (HTTP ${response.statusCode}).');
    }

    if (decoded is Map) {
      return _asMap(decoded);
    }

    return {'data': decoded};
  }

  Future<Map<String, dynamic>> _get(String path) async {
    final response = await http
        .get(
          Uri.parse('${PlatformAdminApi.baseUrl}$path'),
          headers: {
            'Authorization': 'Token ${widget.token}',
            'Accept': 'application/json',
          },
        )
        .timeout(const Duration(seconds: 20));

    dynamic decoded;

    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      throw Exception(
        'Invalid server response '
        '(HTTP ${response.statusCode}).',
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        decoded is Map
            ? (decoded['detail'] ?? decoded['error'] ?? 'Request failed')
                  .toString()
            : 'Request failed (HTTP ${response.statusCode}).',
      );
    }

    if (decoded is Map) {
      return _asMap(decoded);
    }

    return {'results': decoded};
  }

  Future<void> _loadCatalogue() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final catalogue = await BranchManagerPosCatalogue.load(
        token: widget.token,
        branchId: widget.branchId,
      );

      if (!mounted) return;

      setState(() {
        _catalogue = catalogue;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _loading = false;
        _error = _errorMessage(error);
      });
    }
  }

  PosCatalogueItem? _productById(String id) {
    for (final product in _catalogue) {
      if (product.id == id) return product;
    }

    return null;
  }

  List<PosCatalogueItem> get _visibleProducts {
    return BranchManagerPosCatalogue.search(
      catalogue: _catalogue,
      query: _search,
    );
  }

  int get _cartItemCount {
    return _cart.values.fold<int>(0, (total, quantity) => total + quantity);
  }

  double get _cartTotal {
    double total = 0;

    for (final entry in _cart.entries) {
      final product = _productById(entry.key);

      if (product != null) {
        total += product.unitPrice * entry.value;
      }
    }

    return total;
  }

  void _addToCart(PosCatalogueItem product) {
    final current = _cart[product.id] ?? 0;

    if (!BranchManagerPosCatalogue.canSell(
      product: product,
      cartQuantity: current,
    )) {
      _message('Insufficient stock for ${product.name}.');
      return;
    }

    setState(() {
      _cart[product.id] = current + 1;
    });
  }

  void _removeFromCart(PosCatalogueItem product) {
    final current = _cart[product.id] ?? 0;

    if (current <= 1) {
      setState(() {
        _cart.remove(product.id);
      });
    } else {
      setState(() {
        _cart[product.id] = current - 1;
      });
    }
  }

  void _clearCart() {
    setState(() {
      _cart.clear();
      _selectedCreditor = null;
      _paymentMethod = 'cash';
      _amountController.clear();
      _notesController.clear();
      _referenceController.clear();
    });
  }

  Future<void> _loadCreditors() async {
    try {
      final response = await _get('/api/creditors/accounts/');
      _creditors = _extractList(response, 'creditors');
      if (_creditors.isEmpty) {
        _creditors = _extractList(response, 'accounts');
      }
      await OfflineStore.saveSnapshot('creditors:${widget.branchId}', {
        'accounts': _creditors,
      });
    } catch (_) {
      final snapshot = await OfflineStore.readSnapshot(
        'creditors:${widget.branchId}',
      );
      final accounts = snapshot?['accounts'];
      if (accounts is! List) rethrow;
      _creditors = accounts
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
    }
  }

  Future<Map<String, dynamic>?> _chooseCreditor() async {
    try {
      await _loadCreditors();
    } catch (error) {
      _message(_errorMessage(error));
      return null;
    }

    if (!mounted) return null;

    if (_creditors.isEmpty) {
      _message('No creditor accounts were found.');
      return null;
    }

    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Select creditor'),
          content: SizedBox(
            width: 450,
            height: 350,
            child: ListView.builder(
              itemCount: _creditors.length,
              itemBuilder: (context, index) {
                final creditor = _creditors[index];

                final name =
                    creditor['name'] ??
                    creditor['full_name'] ??
                    creditor['customer_name'] ??
                    creditor['creditor_name'] ??
                    'Creditor';
                final balance = PosFormatters.money(
                  creditor['outstanding_balance'] ??
                      creditor['current_balance'] ??
                      creditor['balance'],
                );

                return ListTile(
                  title: Text(name.toString()),
                  subtitle: Text(
                    balance > 0
                        ? 'Owes shop: ${PosFormatters.formatMoney(balance)}'
                        : balance < 0
                        ? 'Credit balance: ${PosFormatters.formatMoney(balance.abs())}'
                        : 'Settled',
                    style: TextStyle(
                      color: balance > 0
                          ? const Color(0xFFB42318)
                          : balance < 0
                          ? const Color(0xFF067647)
                          : null,
                    ),
                  ),
                  onTap: () {
                    Navigator.of(dialogContext).pop(creditor);
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _selectPaymentMethod(String method) async {
    if (method == 'credit') {
      final creditor = await _chooseCreditor();

      if (creditor == null || !mounted) return;

      setState(() {
        _selectedCreditor = creditor;
        _paymentMethod = 'credit';
      });
    } else {
      setState(() {
        _selectedCreditor = null;
        _paymentMethod = 'cash';
      });
    }
  }

  Future<void> _checkout() async {
    if (_processing || _cart.isEmpty) return;

    for (final entry in _cart.entries) {
      final product = _productById(entry.key);

      if (product == null || entry.value > product.availableQuantity) {
        _message('Cart stock is no longer valid. Refresh products.');
        return;
      }
    }

    if (_paymentMethod == 'credit' && _selectedCreditor == null) {
      _message('Select a creditor first.');
      return;
    }

    if (_paymentMethod == 'credit' &&
        _cartTotal >
            PosFormatters.money(_selectedCreditor?['available_credit'])) {
      _message('This sale exceeds the creditor\'s available credit.');
      return;
    }

    final amountPaid = _paymentMethod == 'cash'
        ? PosFormatters.money(_amountController.text)
        : 0.0;

    if (_paymentMethod == 'cash' && amountPaid + 0.000001 < _cartTotal) {
      _message('Amount paid is less than the sale total.');
      return;
    }

    setState(() => _processing = true);

    try {
      final items = _cart.entries.map((entry) {
        return {'product_id': entry.key, 'quantity': entry.value};
      }).toList();

      final body = <String, dynamic>{
        'client_event_id': TransactionSyncService.newEventId(),
        'client_created_at': DateTime.now().toUtc().toIso8601String(),
        'branch_id': widget.branchId,
        'payment_method': _paymentMethod,
        'items': items,
        'amount_paid': amountPaid.toStringAsFixed(2),
        'notes': _notesController.text.trim(),
      };

      if (_paymentMethod == 'credit') {
        body['creditor_id'] = _id(_selectedCreditor?['id']);
      }

      late Map<String, dynamic> result;
      var queuedOffline = false;
      try {
        result = await _post('/api/sales/checkout/', body);
      } catch (error) {
        if (!_isNetworkError(error)) rethrow;
        queuedOffline = true;
        final eventId = body['client_event_id']!.toString();
        final queuedItems = _cart.entries.map((entry) {
          final product = _productById(entry.key)!;
          return <String, dynamic>{
            'product_id': product.id,
            'product_name': product.name,
            'sku': product.sku,
            'quantity': entry.value,
            'unit_price': product.unitPrice.toStringAsFixed(2),
            'line_total': (product.unitPrice * entry.value).toStringAsFixed(2),
          };
        }).toList();
        await TransactionSyncService.enqueue(
          eventType: 'sale',
          actorUsername: await LocalAuthService.activeUsername() ?? '',
          eventId: eventId,
          payload: body,
        );
        await OfflineStore.decrementCachedStock(
          branchId: widget.branchId,
          quantities: Map<String, int>.from(_cart),
        );
        final receipt = 'OFF-${eventId.substring(0, 8).toUpperCase()}';
        result = {
          'sale': {
            'receipt_number': receipt,
            'total': _cartTotal.toStringAsFixed(2),
            'amount_paid': amountPaid.toStringAsFixed(2),
            'change_given': (amountPaid - _cartTotal).toStringAsFixed(2),
            'items': queuedItems,
          },
        };
      }

      if (!mounted) return;

      final receipt =
          result['receipt_number'] ??
          _asMap(result['sale'])['receipt_number'] ??
          'Generated';

      final completedTotal = _cartTotal;
      final completedMethod = _paymentMethod;
      final completedCreditor = _selectedCreditor == null
          ? ''
          : (_selectedCreditor!['name'] ??
                    _selectedCreditor!['full_name'] ??
                    _selectedCreditor!['customer_name'] ??
                    'Creditor')
                .toString();
      final completedPaid = amountPaid;
      final sale = _asMap(result['sale']);
      final saleItems = sale['items'] is List
          ? (sale['items'] as List)
                .whereType<Map>()
                .map((item) => Map<String, dynamic>.from(item))
                .toList()
          : <Map<String, dynamic>>[];
      String? printError;
      if (await PrinterService.savedDevice() != null) {
        try {
          await PrinterService.printSaleReceipt(
            branchName: widget.branchName,
            branchId: widget.branchId,
            token: widget.token,
            tellerName: await LocalAuthService.activeUsername(),
            updatedOwingBalance: completedMethod == 'credit' && !queuedOffline
                ? _asMap(
                        result['creditor'],
                      )['outstanding_balance']?.toString() ??
                      _asMap(
                        sale['creditor'],
                      )['outstanding_balance']?.toString()
                : null,
            receiptNumber: receipt.toString(),
            paymentMethod: completedMethod,
            total:
                sale['total']?.toString() ?? completedTotal.toStringAsFixed(2),
            items: saleItems,
            customerName: completedCreditor.isEmpty ? null : completedCreditor,
            amountPaid:
                sale['amount_paid']?.toString() ??
                completedPaid.toStringAsFixed(2),
            changeGiven:
                sale['change_given']?.toString() ??
                (completedPaid - completedTotal).toStringAsFixed(2),
          );
        } catch (error) {
          printError = error.toString().replaceFirst('Bad state: ', '');
        }
      }

      _clearCart();

      await _loadCatalogue();

      if (!mounted) return;

      await showDialog<void>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: Text(
              queuedOffline ? 'Sale saved offline' : 'Sale completed',
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Receipt: $receipt'),
                if (queuedOffline)
                  const Text('Pending sync with the shop server.'),
                const SizedBox(height: 8),
                Text(
                  completedMethod == 'credit'
                      ? 'Payment: CREDIT SALE'
                      : 'Payment: CASH SALE',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                if (completedMethod == 'credit') ...[
                  const SizedBox(height: 6),
                  Text('Creditor: $completedCreditor'),
                  const Text('Paid now: USD 0.00'),
                  Text(
                    'Charged to credit: '
                    '${PosFormatters.formatMoney(completedTotal)}',
                  ),
                ] else ...[
                  const SizedBox(height: 6),
                  Text(
                    'Cash received: '
                    '${PosFormatters.formatMoney(completedPaid)}',
                  ),
                  Text(
                    'Change: '
                    '${PosFormatters.formatMoney(completedPaid - completedTotal)}',
                  ),
                ],
                const SizedBox(height: 8),
                Text('Total: ${PosFormatters.formatMoney(completedTotal)}'),
                if (printError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Sale saved, but receipt was not printed: $printError',
                    style: const TextStyle(color: Color(0xFFB42318)),
                  ),
                ],
              ],
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Done'),
              ),
            ],
          );
        },
      );
    } catch (error) {
      _message(_errorMessage(error));
    } finally {
      if (mounted) {
        setState(() => _processing = false);
      }
    }
  }

  Future<void> _recordCreditorRepayment() async {
    if (_processing) return;

    final creditor = await _chooseCreditor();

    if (creditor == null || !mounted) return;

    // The dialog owns its controllers. Do not dispose controllers in the
    // parent while the closing dialog is still animating.
    final details = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => _PosRepaymentDialog(
        creditorName:
            (creditor['name'] ??
                    creditor['full_name'] ??
                    creditor['customer_name'] ??
                    'Selected creditor')
                .toString(),
      ),
    );

    if (details == null || !mounted) return;

    final amount = PosFormatters.money(details['amount']);
    final method = details['method'] ?? 'cash';
    final reference = details['reference'] ?? '';
    final notes = details['notes'] ?? '';

    setState(() => _processing = true);

    try {
      final paymentResult = await _post('/api/creditors/payments/', {
        'creditor_id': _id(creditor['id']),
        'branch_id': widget.branchId,
        'amount': amount.toStringAsFixed(2),
        'payment_method': method,
        'receipt_reference': reference,
        'notes': notes,
      });

      if (await PrinterService.savedDevice() != null) {
        try {
          final updated = _asMap(paymentResult['creditor']);
          await PrinterService.printCreditorPaymentReceipt(
            creditorName: creditor['name']?.toString() ?? 'Creditor',
            receiptReference: reference.isNotEmpty
                ? reference
                : paymentResult['payment_id']?.toString() ?? 'Payment',
            amount: amount.toStringAsFixed(2),
            paymentMethod: method,
            branchName: widget.branchName,
            balance: updated['outstanding_balance']?.toString() ?? '0.00',
            token: widget.token,
            branchId: widget.branchId,
            tellerName: await LocalAuthService.activeUsername(),
          );
        } catch (printError) {
          _message('Payment saved but printing failed: $printError');
        }
      }
      _message(
        'Creditor repayment recorded: '
        '${PosFormatters.formatMoney(amount)}',
      );
    } catch (error) {
      _message(_errorMessage(error));
    } finally {
      if (mounted) {
        setState(() => _processing = false);
      }
    }
  }

  Widget _productCard(PosCatalogueItem product) {
    final cartQuantity = _cart[product.id] ?? 0;

    final canAdd = BranchManagerPosCatalogue.canSell(
      product: product,
      cartQuantity: cartQuantity,
    );

    return Card(
      child: InkWell(
        onTap: canAdd ? () => _addToCart(product) : null,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      product.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      product.sku,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              Text(
                product.priceLabel,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 17,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                product.inStock
                    ? '${product.availableQuantity} available'
                    : 'OUT OF STOCK',
                style: TextStyle(
                  color: product.inStock ? Colors.green : Colors.red,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonal(
                  onPressed: canAdd ? () => _addToCart(product) : null,
                  child: Text(
                    cartQuantity > 0
                        ? 'Add more ($cartQuantity)'
                        : 'Add to cart',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cartPanel() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Current Sale',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                TextButton(
                  onPressed: _cart.isEmpty ? null : _clearCart,
                  child: const Text('Clear'),
                ),
              ],
            ),
            const Divider(),
            if (_cart.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(child: Text('No products in cart.')),
              ),
            ..._cart.entries.map((entry) {
              final product = _productById(entry.key);

              if (product == null) {
                return const SizedBox.shrink();
              }

              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            product.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Text(
                            PosFormatters.formatMoney(
                              product.unitPrice * entry.value,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => _removeFromCart(product),
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                    Text('${entry.value}'),
                    IconButton(
                      onPressed: entry.value < product.availableQuantity
                          ? () => _addToCart(product)
                          : null,
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                  ],
                ),
              );
            }),
            const Divider(),
            Text('Items: $_cartItemCount'),
            const SizedBox(height: 8),
            Text(
              'Total: ${PosFormatters.formatMoney(_cartTotal)}',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'cash',
                  label: Text('Cash'),
                  icon: Icon(Icons.payments_outlined),
                ),
                ButtonSegment(
                  value: 'credit',
                  label: Text('Credit'),
                  icon: Icon(Icons.account_balance_wallet_outlined),
                ),
              ],
              selected: {_paymentMethod},
              onSelectionChanged: _processing
                  ? null
                  : (selection) {
                      _selectPaymentMethod(selection.first);
                    },
            ),
            const SizedBox(height: 14),
            if (_paymentMethod == 'cash')
              TextField(
                controller: _amountController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Amount paid (USD)',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              )
            else
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Creditor'),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      (_selectedCreditor?['name'] ??
                              _selectedCreditor?['full_name'] ??
                              'Select creditor')
                          .toString(),
                    ),
                    if (_selectedCreditor != null) ...[
                      const SizedBox(height: 3),
                      Builder(
                        builder: (context) {
                          final balance = PosFormatters.money(
                            _selectedCreditor?['outstanding_balance'] ??
                                _selectedCreditor?['current_balance'] ??
                                _selectedCreditor?['balance'],
                          );
                          return Text(
                            balance > 0
                                ? 'Owes shop: ${PosFormatters.formatMoney(balance)}'
                                : balance < 0
                                ? 'Credit balance: ${PosFormatters.formatMoney(balance.abs())}'
                                : 'Settled',
                            style: TextStyle(
                              color: balance > 0
                                  ? const Color(0xFFB42318)
                                  : balance < 0
                                  ? const Color(0xFF067647)
                                  : null,
                            ),
                          );
                        },
                      ),
                    ],
                  ],
                ),
                trailing: TextButton(
                  onPressed: () async {
                    final creditor = await _chooseCreditor();

                    if (creditor != null && mounted) {
                      setState(() {
                        _selectedCreditor = creditor;
                      });
                    }
                  },
                  child: const Text('Change'),
                ),
              ),
            if (_paymentMethod == 'cash') ...[
              const SizedBox(height: 8),
              Text(
                'Change: ${PosFormatters.formatMoney((PosFormatters.money(_amountController.text) - _cartTotal).clamp(0.0, double.infinity))}',
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _notesController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Sale notes (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _processing || _cart.isEmpty ? null : _checkout,
              icon: const Icon(Icons.check_circle_outline),
              label: Text(_processing ? 'Processing...' : 'Complete Sale'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cataloguePanel() {
    final products = _visibleProducts;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Search products, SKU or barcode',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _search.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _search = '');
                      },
                    ),
              border: const OutlineInputBorder(),
            ),
            onChanged: (value) => setState(() => _search = value),
          ),
        ),
        Expanded(
          child: products.isEmpty
              ? const Center(child: Text('No products found.'))
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  itemCount: products.length,
                  itemBuilder: (context, index) {
                    final product = products[index];
                    final inCart = _cart[product.id] ?? 0;
                    final canAdd = BranchManagerPosCatalogue.canSell(
                      product: product,
                      cartQuantity: inCart,
                    );
                    return Card(
                      child: ListTile(
                        dense: true,
                        title: Text(
                          product.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${product.priceLabel} · ${product.quantityLabel} in stock',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: IconButton(
                          tooltip: 'Add to cart',
                          icon: const Icon(Icons.add_circle_outline),
                          onPressed: canAdd ? () => _addToCart(product) : null,
                        ),
                        onTap: canAdd ? () => _addToCart(product) : null,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Point of Sale — ${widget.branchName}'),
        actions: [
          IconButton(
            tooltip: 'Refresh products',
            onPressed: _loading || _processing ? null : _loadCatalogue,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Record creditor repayment',
            onPressed: _processing ? null : _recordCreditorRepayment,
            icon: const Icon(Icons.payments_outlined),
          ),
        ],
      ),
      body: SafeArea(
        bottom: true,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(_error!, textAlign: TextAlign.center),
                    ),
                    FilledButton(
                      onPressed: _loadCatalogue,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth >= 850) {
                    return Row(
                      children: [
                        Expanded(flex: 3, child: _cataloguePanel()),
                        SizedBox(
                          width: 350,
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(10),
                            child: _cartPanel(),
                          ),
                        ),
                      ],
                    );
                  }

                  return Column(
                    children: [
                      Expanded(child: _cataloguePanel()),
                      SizedBox(
                        height: constraints.maxHeight * 0.60,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(8),
                          child: _cartPanel(),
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

// Stateful dialog owns text controllers until its route has fully unmounted.
class _PosRepaymentDialog extends StatefulWidget {
  final String creditorName;
  const _PosRepaymentDialog({required this.creditorName});

  @override
  State<_PosRepaymentDialog> createState() => _PosRepaymentDialogState();
}

class _PosRepaymentDialogState extends State<_PosRepaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  final _notes = TextEditingController();
  String _method = 'cash';

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    _notes.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.of(context).pop(<String, String>{
      'amount': _amount.text.trim(),
      'method': _method,
      'reference': _reference.text.trim(),
      'notes': _notes.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Record creditor repayment'),
    content: SizedBox(
      width: 400,
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.creditorName),
              const SizedBox(height: 16),
              TextFormField(
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Amount received (USD)',
                  border: OutlineInputBorder(),
                ),
                validator: (value) => PosFormatters.money(value) > 0
                    ? null
                    : 'Enter an amount greater than zero.',
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _method,
                decoration: const InputDecoration(
                  labelText: 'Payment method',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 'cash', child: Text('Cash')),
                  DropdownMenuItem(
                    value: 'bank_transfer',
                    child: Text('Bank transfer'),
                  ),
                  DropdownMenuItem(
                    value: 'mobile_money',
                    child: Text('Mobile money'),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _method = value);
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _reference,
                decoration: const InputDecoration(
                  labelText: 'Receipt reference',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _notes,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Notes',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Record payment')),
    ],
  );
}
