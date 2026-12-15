import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';
import '../services/platform_admin_api.dart';
import '../services/transaction_sync_service.dart';
import '../utils/clickcircuit_formatters.dart';
import 'product_stock_history_screen.dart';

class ProductManagementScreen extends StatefulWidget {
  final String initialToken;
  final String username;

  const ProductManagementScreen({
    super.key,
    required this.initialToken,
    this.username = '',
  });

  @override
  State<ProductManagementScreen> createState() =>
      _ProductManagementScreenState();
}

class _ProductManagementScreenState extends State<ProductManagementScreen> {
  Color get primaryBlue => context.appColors.primary;
  Color get darkText => context.appColors.ink;

  late final String _token;

  bool _loading = true;
  bool _deactivating = false;
  bool _adjustingStock = false;
  String? _pendingStockAdjustmentEventId;
  Map<String, dynamic>? _pendingStockAdjustmentPayload;

  String? _error;
  String? _stockError;
  String? _valuationError;
  bool _valuationLoading = true;
  Map<String, dynamic>? _valuation;

  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _branches = [];
  List<Map<String, dynamic>> _branchStock = [];
  final _productSearch = TextEditingController();

  @override
  void initState() {
    super.initState();
    _token = widget.initialToken;
    _loadProducts();
    _loadBranchesAndStock();
  }

  @override
  void dispose() {
    _productSearch.dispose();
    super.dispose();
  }

  Future<void> _loadProducts() async {
    if (!mounted) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final result = await PlatformAdminApi.getProducts(token: _token);
      final rawProducts = result['results'] ?? result['products'];

      if (rawProducts is! List) {
        throw Exception('The server returned an unexpected products format.');
      }

      final products = rawProducts
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();

      if (!mounted) return;

      setState(() {
        _products = products;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _error = ClickCircuitErrorHandler.message(e);
        _loading = false;
      });
    }
  }

  Future<void> _loadBranchesAndStock() async {
    try {
      final branchResult = await PlatformAdminApi.getOwnerBranches(
        token: _token,
      );

      final rawBranches = branchResult['branches'];

      if (rawBranches is! List) {
        throw Exception('The server returned an unexpected branches format.');
      }

      final branches = rawBranches
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .where(
            (branch) => (branch['status']?.toString() ?? 'active') == 'active',
          )
          .toList();

      final stockResult = await PlatformAdminApi.getBranchStock(token: _token);
      final rawStock = stockResult['results'] ?? stockResult['stock'];

      if (rawStock is! List) {
        throw Exception('The server returned an unexpected stock format.');
      }

      final stock = rawStock
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();

      if (!mounted) return;

      setState(() {
        _branches = branches;
        _branchStock = stock;
        _stockError = null;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _stockError = ClickCircuitErrorHandler.message(e);
      });
    }
    await _loadStockValuation();
  }

  Future<void> _loadStockValuation() async {
    if (!mounted) return;
    setState(() {
      _valuationLoading = true;
      _valuationError = null;
    });
    try {
      final result = await PlatformAdminApi.getDailySalesSummary(token: _token);
      if (!mounted) return;
      setState(() {
        _valuation = result;
        _valuationLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _valuation = null;
        _valuationError = ClickCircuitErrorHandler.message(error);
        _valuationLoading = false;
      });
    }
  }

  String _stockValue(String field) {
    if (_valuationLoading) return 'Loading';
    if (_valuationError != null || _valuation == null) return 'Unavailable';
    if (field != 'stock_selling_value' &&
        _valuation!['stock_cost_complete'] == false) {
      return 'Incomplete';
    }
    final value = double.tryParse(_valuation![field]?.toString() ?? '');
    return value == null || !value.isFinite
        ? 'Unavailable'
        : ClickCircuitFormatters.money(value);
  }

  String _quantityFor(String productId, String branchId) {
    for (final record in _branchStock) {
      if (record['product']?.toString() == productId &&
          record['branch']?.toString() == branchId) {
        final rawQuantity = record['quantity']?.toString() ?? '0';
        final parsed = num.tryParse(rawQuantity);
        if (parsed != null &&
            parsed.isFinite &&
            parsed == parsed.roundToDouble()) {
          return parsed.toInt().toString();
        }
        return rawQuantity;
      }
    }
    return '0';
  }

  String _money(dynamic value) {
    final amount = double.tryParse(value?.toString() ?? '') ?? 0;
    return ClickCircuitFormatters.amount(amount);
  }

  Future<void> _showProductDialog({Map<String, dynamic>? product}) async {
    if (_deactivating || _adjustingStock) return;

    if (_branches.isEmpty && _stockError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not load branch stock: $_stockError'),
          backgroundColor: Color(0xFFB42318),
        ),
      );
      return;
    }

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ProductFormDialog(
        token: _token,
        username: widget.username,
        product: product,
        branches: _branches,
      ),
    );

    if (!mounted || result == null || result['saved'] != true) return;

    // Capture the messenger before awaiting further work.
    final messenger = ScaffoldMessenger.of(context);

    await _loadProducts();
    await _loadBranchesAndStock();

    if (!mounted) return;

    final stockError = result['stockError']?.toString();

    messenger.showSnackBar(
      SnackBar(
        content: Text(
          stockError == null || stockError.isEmpty
              ? (product == null
                    ? 'Product created successfully.'
                    : 'Product updated successfully.')
              : stockError.contains('pending sync')
              ? stockError
              : 'Product created, but initial stock could not be confirmed: '
                    '$stockError',
        ),
        backgroundColor: stockError == null || stockError.isEmpty
            ? context.appColors.success
            : context.appColors.danger,
      ),
    );
  }

  Future<void> _adjustBranchStock({
    required Map<String, dynamic> product,
    required Map<String, dynamic> branch,
    required String currentQuantity,
  }) async {
    if (_adjustingStock || _deactivating) return;

    final pendingPayload = _pendingStockAdjustmentPayload;
    final branchId = branch['id'].toString();
    final productId = product['id'].toString();
    if (pendingPayload != null &&
        (pendingPayload['branch_id'] != branchId ||
            pendingPayload['product_id'] != productId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Retry the unconfirmed stock adjustment for its original branch and product first.',
          ),
        ),
      );
      return;
    }

    final Map<String, String>? result = pendingPayload == null
        ? await showDialog<Map<String, String>>(
            context: context,
            builder: (_) => _StockAdjustmentDialog(
              productName: product['name']?.toString() ?? 'Product',
              branchName: branch['name']?.toString() ?? 'Branch',
              currentQuantity: currentQuantity,
            ),
          )
        : {
            'quantity': pendingPayload['quantity'] as String,
            'reference': pendingPayload['reference'] as String,
            'notes': pendingPayload['notes'] as String,
          };

    if (result == null || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    setState(() => _adjustingStock = true);
    final eventId =
        _pendingStockAdjustmentEventId ?? TransactionSyncService.newEventId();
    final payload =
        _pendingStockAdjustmentPayload ??
        <String, dynamic>{
          'branch_id': branchId,
          'product_id': productId,
          'quantity': result['quantity']!,
          'reference': result['reference'] ?? '',
          'notes': result['notes'] ?? '',
        };
    _pendingStockAdjustmentEventId = eventId;
    _pendingStockAdjustmentPayload = payload;
    var queuedOffline = false;

    try {
      await PlatformAdminApi.adjustStock(
        token: _token,
        clientEventId: eventId,
        branchId: payload['branch_id'] as String,
        productId: payload['product_id'] as String,
        quantity: payload['quantity'] as String,
        reference: payload['reference'] as String,
        notes: payload['notes'] as String,
      );

      await _loadBranchesAndStock();

      if (!mounted) return;
      _pendingStockAdjustmentEventId = null;
      _pendingStockAdjustmentPayload = null;
      messenger.showSnackBar(
        SnackBar(
          content: Text('Branch stock quantity updated successfully.'),
          backgroundColor: Color(0xFF067647),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      if (ClickCircuitErrorHandler.isTransactionOutcomeUnknown(error) &&
          widget.username.trim().isNotEmpty) {
        try {
          await TransactionSyncService.enqueue(
            eventType: 'stock_adjust',
            actorUsername: widget.username,
            payload: payload,
            eventId: eventId,
          );
          queuedOffline = true;
          _pendingStockAdjustmentEventId = null;
          _pendingStockAdjustmentPayload = null;
          await _loadBranchesAndStock();
        } catch (queueError, stackTrace) {
          if (!mounted) return;
          ClickCircuitErrorHandler.log(
            'stock adjustment retry could not be queued',
            queueError,
            stackTrace: stackTrace,
          );
          messenger.showSnackBar(
            SnackBar(
              content: Text(
                '${ClickCircuitErrorHandler.transactionUnknownMessage}\n'
                'Request ID: $eventId. Retry this same adjustment before '
                'recording another one.\n'
                '${ClickCircuitErrorHandler.message(queueError)}',
              ),
              backgroundColor: Color(0xFFB42318),
            ),
          );
          return;
        }
        if (!mounted) return;
        if (queuedOffline) {
          messenger.showSnackBar(
            SnackBar(
              content: Text('Stock adjustment saved offline and pending sync.'),
              backgroundColor: Color(0xFFB54708),
            ),
          );
        }
      } else {
        if (!ClickCircuitErrorHandler.isTransactionOutcomeUnknown(error)) {
          _pendingStockAdjustmentEventId = null;
          _pendingStockAdjustmentPayload = null;
        }
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              ClickCircuitErrorHandler.isTransactionOutcomeUnknown(error)
                  ? ClickCircuitErrorHandler.transactionUnknownMessage
                  : ClickCircuitErrorHandler.message(error),
            ),
            backgroundColor: Color(0xFFB42318),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _adjustingStock = false);
      }
    }
  }

  Future<void> _deactivateProduct(Map<String, dynamic> product) async {
    if (_deactivating) return;

    final name = product['name']?.toString() ?? 'this product';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Deactivate product?'),
        content: Text(
          'Are you sure you want to deactivate "$name"? '
          'It will no longer appear in the active product list. '
          'This does not delete the product record.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Color(0xFFB42318),
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Deactivate'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);

    setState(() => _deactivating = true);

    try {
      await PlatformAdminApi.deactivateProduct(
        token: _token,
        productId: product['id'].toString(),
      );

      if (!mounted) return;

      messenger.showSnackBar(
        SnackBar(
          content: Text('Product deactivated successfully.'),
          backgroundColor: Color(0xFF067647),
        ),
      );

      await _loadProducts();
      await _loadBranchesAndStock();
    } catch (e) {
      if (!mounted) return;

      messenger.showSnackBar(
        SnackBar(
          content: Text(ClickCircuitErrorHandler.message(e)),
          backgroundColor: Color(0xFFB42318),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _deactivating = false);
      }
    }
  }

  Widget _buildProductCard(Map<String, dynamic> product) {
    final name = product['name']?.toString() ?? 'Unnamed product';
    final sku = product['sku']?.toString() ?? 'N/A';
    final barcode = product['barcode']?.toString() ?? '';
    final category = product['category']?.toString() ?? '';
    final price = _money(product['standard_price']);

    return Card(
      elevation: 0,
      color: context.appColors.surface,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: context.appColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: context.appColors.blueTint,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.inventory_2_outlined,
                    color: primaryBlue,
                    size: 25,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: darkText,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'SKU: $sku',
                        style: TextStyle(
                          color: context.appColors.muted,
                          fontSize: 12,
                        ),
                      ),
                      if (barcode.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          'Barcode: $barcode',
                          style: TextStyle(
                            color: context.appColors.muted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      if (category.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: context.appColors.surfaceAlt,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            category,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '\$$price',
                  style: TextStyle(
                    color: primaryBlue,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
            const Divider(height: 24),
            if (_branches.isEmpty)
              Text(
                'Branch stock: no active branches found.',
                style: TextStyle(color: context.appColors.muted, fontSize: 12),
              )
            else
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Stock by branch',
                    style: TextStyle(
                      color: context.appColors.muted,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ..._branches.map((branch) {
                    final branchId = branch['id']?.toString() ?? '';
                    final branchName = branch['name']?.toString() ?? 'Branch';
                    final quantity = _quantityFor(
                      product['id']?.toString() ?? '',
                      branchId,
                    );

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              branchName,
                              style: TextStyle(
                                color: context.appColors.muted,
                                fontSize: 12,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            ClickCircuitFormatters.stock(quantity),
                            style: TextStyle(
                              color: darkText,
                              fontWeight: FontWeight.w600,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: 'Edit $branchName stock quantity',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 36,
                              minHeight: 36,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: _adjustingStock || _deactivating
                                ? null
                                : () => _adjustBranchStock(
                                    product: product,
                                    branch: branch,
                                    currentQuantity: quantity,
                                  ),
                            icon: const Icon(Icons.edit_outlined, size: 17),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            _ProductCardActions(
              onStockHistory: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ProductStockHistoryScreen(
                    token: _token,
                    productId: product['id'].toString(),
                    productName: name,
                  ),
                ),
              ),
              onEdit: _deactivating || _adjustingStock
                  ? null
                  : () => _showProductDialog(product: product),
              onDeactivate: _deactivating || _adjustingStock
                  ? null
                  : () => _deactivateProduct(product),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _products.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null && _products.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off_outlined,
                size: 46,
                color: context.appColors.danger,
              ),
              const SizedBox(height: 12),
              const Text(
                'Could not load products',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _loadProducts,
                icon: const Icon(Icons.refresh),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }

    final search = _productSearch.text.trim().toLowerCase();
    final matchingProducts = _products.where(
      (product) =>
          (product['name']?.toString() ?? '').toLowerCase().contains(search),
    );
    return RefreshIndicator(
      onRefresh: () async {
        await _loadProducts();
        await _loadBranchesAndStock();
      },
      child: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Card(
            elevation: 0,
            color: context.appColors.blueTint,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                runSpacing: 12,
                spacing: 12,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.inventory_2_outlined,
                        color: primaryBlue,
                        size: 30,
                      ),
                      const SizedBox(width: 12),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Active products',
                              style: TextStyle(
                                color: context.appColors.muted,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${_products.length}',
                              style: TextStyle(
                                color: darkText,
                                fontWeight: FontWeight.bold,
                                fontSize: 25,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  FilledButton.icon(
                    onPressed: _deactivating || _adjustingStock
                        ? null
                        : () => _showProductDialog(),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add product'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              const gap = 8.0;
              final columns = constraints.maxWidth >= 600 ? 3 : 2;
              final width =
                  (constraints.maxWidth - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final item in [
                    ('Stock at cost', 'stock_cost_value'),
                    ('Stock at selling price', 'stock_selling_value'),
                    ('Potential gross profit', 'stock_gross_profit'),
                  ])
                    SizedBox(
                      width: width,
                      child: Card(
                        margin: EdgeInsets.zero,
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.$1,
                                style: TextStyle(
                                  color: context.appColors.muted,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _stockValue(item.$2),
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: darkText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          if (_valuationError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Stock values unavailable: $_valuationError',
                style: TextStyle(color: context.appColors.danger),
              ),
            )
          else if (!_valuationLoading &&
              _valuation?['stock_cost_complete'] == false)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Add cost prices for stocked products to complete cost and profit values.',
              ),
            ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              'Refresh warning: $_error',
              style: TextStyle(color: context.appColors.danger),
            ),
          ],
          if (_stockError != null) ...[
            const SizedBox(height: 8),
            Text(
              'Stock/branch warning: $_stockError',
              style: TextStyle(color: context.appColors.danger),
            ),
          ],
          const SizedBox(height: 18),
          TextField(
            controller: _productSearch,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Search products by name',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: search.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      onPressed: () => setState(_productSearch.clear),
                      icon: const Icon(Icons.clear),
                    ),
            ),
          ),
          const SizedBox(height: 12),
          if (_products.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 50),
              child: Column(
                children: [
                  Icon(
                    Icons.inventory_2_outlined,
                    size: 48,
                    color: context.appColors.muted,
                  ),
                  SizedBox(height: 12),
                  Text(
                    'No active products yet',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: 6),
                  Text(
                    'Select Add product to create your first product.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: context.appColors.muted),
                  ),
                ],
              ),
            )
          else if (matchingProducts.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text('No products match your search.'),
            )
          else
            ...matchingProducts.map(_buildProductCard),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Product Management',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh products',
            onPressed: _loading
                ? null
                : () async {
                    await _loadProducts();
                    await _loadBranchesAndStock();
                  },
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _buildBody(),
    );
  }
}

/// Product card actions. A [Wrap] lets the buttons flow onto a second line on
/// narrow screens or large text instead of overflowing a fixed-width [Row].
class _ProductCardActions extends StatelessWidget {
  final VoidCallback onStockHistory;
  final VoidCallback? onEdit;
  final VoidCallback? onDeactivate;

  const _ProductCardActions({
    required this.onStockHistory,
    required this.onEdit,
    required this.onDeactivate,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 4,
      children: [
        TextButton.icon(
          onPressed: onStockHistory,
          icon: const Icon(Icons.history, size: 18),
          label: const Text('Stock history'),
        ),
        TextButton.icon(
          onPressed: onEdit,
          icon: const Icon(Icons.edit_outlined, size: 18),
          label: const Text('Edit'),
        ),
        TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: context.appColors.danger),
          onPressed: onDeactivate,
          icon: const Icon(Icons.archive_outlined, size: 18),
          label: const Text('Deactivate'),
        ),
      ],
    );
  }
}

class _StockAdjustmentDialog extends StatefulWidget {
  final String productName;
  final String branchName;
  final String currentQuantity;

  const _StockAdjustmentDialog({
    required this.productName,
    required this.branchName,
    required this.currentQuantity,
  });

  @override
  State<_StockAdjustmentDialog> createState() => _StockAdjustmentDialogState();
}

class _StockAdjustmentDialogState extends State<_StockAdjustmentDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _quantityController;
  late final TextEditingController _referenceController;
  late final TextEditingController _notesController;

  @override
  void initState() {
    super.initState();
    _quantityController = TextEditingController(text: widget.currentQuantity);
    _referenceController = TextEditingController();
    _notesController = TextEditingController();
  }

  @override
  void dispose() {
    _quantityController.dispose();
    _referenceController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;

    Navigator.of(context).pop({
      'quantity': _quantityController.text.trim(),
      'reference': _referenceController.text.trim(),
      'notes': _notesController.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: const Text('Adjust branch stock'),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 460,
          maxHeight: screenSize.height * 0.65,
        ),
        child: SizedBox(
          width: screenSize.width < 520 ? screenSize.width - 64 : 460,
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Product: ${widget.productName}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Text('Branch: ${widget.branchName}'),
                  const SizedBox(height: 8),
                  Text(
                    'Current quantity: ${ClickCircuitFormatters.stock(widget.currentQuantity)}',
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _quantityController,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'New target quantity *',
                      helperText:
                          'Enter the total quantity this branch should have. '
                          'Enter 0 if there is no stock.',
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.number,
                    validator: (value) {
                      final input = value?.trim() ?? '';
                      final quantity = int.tryParse(input);

                      if (input.isEmpty) {
                        return 'Enter a target quantity.';
                      }
                      if (quantity == null || quantity < 0) {
                        return 'Enter a whole number of 0 or more.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _referenceController,
                    maxLength: 150,
                    decoration: const InputDecoration(
                      labelText: 'Reference (optional)',
                      hintText: 'e.g. Stock count',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  TextFormField(
                    controller: _notesController,
                    minLines: 2,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'Reason / notes (optional)',
                      border: OutlineInputBorder(),
                      alignLabelWithHint: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: _save,
          icon: const Icon(Icons.save_outlined),
          label: const Text('Save quantity'),
        ),
      ],
    );
  }
}

class _ProductFormDialog extends StatefulWidget {
  final String token;
  final String username;
  final Map<String, dynamic>? product;
  final List<Map<String, dynamic>> branches;

  const _ProductFormDialog({
    required this.token,
    required this.username,
    required this.product,
    required this.branches,
  });

  @override
  State<_ProductFormDialog> createState() => _ProductFormDialogState();
}

class _ProductFormDialogState extends State<_ProductFormDialog> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _skuController;
  late final TextEditingController _nameController;
  late final TextEditingController _barcodeController;
  late final TextEditingController _categoryController;
  late final TextEditingController _descriptionController;
  late final TextEditingController _costPriceController;
  late final TextEditingController _priceController;
  late final TextEditingController _quantityController;

  String? _selectedBranchId;
  bool _saving = false;
  String? _formError;
  bool _productWasCreated = false;

  bool get _isEditing => widget.product != null;

  @override
  void initState() {
    super.initState();

    final product = widget.product;

    _skuController = TextEditingController(
      text: product?['sku']?.toString() ?? '',
    );
    _nameController = TextEditingController(
      text: product?['name']?.toString() ?? '',
    );
    _barcodeController = TextEditingController(
      text: product?['barcode']?.toString() ?? '',
    );
    _categoryController = TextEditingController(
      text: product?['category']?.toString() ?? '',
    );
    _descriptionController = TextEditingController(
      text: product?['description']?.toString() ?? '',
    );
    _costPriceController = TextEditingController(
      text: product?['cost_price']?.toString() ?? '',
    );
    _priceController = TextEditingController(
      text: product?['standard_price']?.toString() ?? '',
    );
    _quantityController = TextEditingController(text: '0');

    if (widget.branches.length == 1) {
      _selectedBranchId = widget.branches.first['id']?.toString();
    }
  }

  @override
  void dispose() {
    _skuController.dispose();
    _nameController.dispose();
    _barcodeController.dispose();
    _categoryController.dispose();
    _descriptionController.dispose();
    _costPriceController.dispose();
    _priceController.dispose();
    _quantityController.dispose();
    super.dispose();
  }

  Future<void> _saveProduct() async {
    if (_saving || !_formKey.currentState!.validate()) return;

    final initialQuantity = int.tryParse(_quantityController.text.trim()) ?? 0;

    if (!_isEditing && initialQuantity > 0 && _selectedBranchId == null) {
      setState(() {
        _formError = 'Choose the branch that will receive the initial stock.';
      });
      return;
    }

    setState(() {
      _saving = true;
      _formError = null;
    });

    try {
      if (_isEditing) {
        await PlatformAdminApi.updateProduct(
          token: widget.token,
          productId: widget.product!['id'].toString(),
          sku: _skuController.text.trim(),
          barcode: _barcodeController.text.trim(),
          name: _nameController.text.trim(),
          category: _categoryController.text.trim(),
          description: _descriptionController.text.trim(),
          costPrice: _costPriceController.text.trim(),
          standardPrice: _priceController.text.trim(),
        );

        if (!mounted) return;

        Navigator.of(context).pop({'saved': true});
        return;
      }

      final created = await PlatformAdminApi.createProduct(
        token: widget.token,
        sku: _skuController.text.trim(),
        name: _nameController.text.trim(),
        costPrice: _costPriceController.text.trim(),
        standardPrice: _priceController.text.trim(),
        barcode: _barcodeController.text.trim(),
        category: _categoryController.text.trim(),
        description: _descriptionController.text.trim(),
      );

      _productWasCreated = true;
      String? stockError;

      if (initialQuantity > 0) {
        final productId = created['id']?.toString();

        if (productId == null || productId.isEmpty) {
          stockError =
              'The server created the product but did not return its ID.';
        } else {
          final eventId = TransactionSyncService.newEventId();
          final payload = {
            'branch_id': _selectedBranchId!,
            'product_id': productId,
            'quantity': _quantityController.text.trim(),
            'reference': 'Initial stock for ${_skuController.text.trim()}',
            'notes': 'Initial quantity entered during product creation.',
          };
          try {
            await PlatformAdminApi.receiveStock(
              token: widget.token,
              clientEventId: eventId,
              branchId: _selectedBranchId!,
              productId: productId,
              quantity: _quantityController.text.trim(),
              reference: payload['reference']!,
              notes: payload['notes']!,
            );
          } catch (e) {
            if (ClickCircuitErrorHandler.isTransactionOutcomeUnknown(e) &&
                widget.username.trim().isNotEmpty) {
              try {
                await TransactionSyncService.enqueue(
                  eventType: 'stock_receive',
                  actorUsername: widget.username,
                  payload: payload,
                  eventId: eventId,
                );
                stockError = 'Initial stock saved offline and pending sync.';
              } catch (queueError, stackTrace) {
                ClickCircuitErrorHandler.log(
                  'initial stock retry could not be queued',
                  queueError,
                  stackTrace: stackTrace,
                );
                stockError =
                    '${ClickCircuitErrorHandler.transactionUnknownMessage} '
                    '${ClickCircuitErrorHandler.message(queueError)}';
              }
            } else {
              stockError = ClickCircuitErrorHandler.message(e);
            }
          }
        }
      }

      if (!mounted) return;

      Navigator.of(context).pop({'saved': true, 'stockError': ?stockError});
    } catch (e) {
      if (!mounted) return;

      final message = ClickCircuitErrorHandler.message(e);

      if (_productWasCreated) {
        Navigator.of(context).pop({'saved': true, 'stockError': message});
        return;
      }

      setState(() {
        _formError = message;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isNewProduct = !_isEditing;
    final screenSize = MediaQuery.sizeOf(context);

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: Text(_isEditing ? 'Edit product' : 'Add product'),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 460,
          maxHeight: screenSize.height * 0.72,
        ),
        child: SizedBox(
          width: screenSize.width < 520 ? screenSize.width - 64 : 460,
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: _skuController,
                    decoration: const InputDecoration(
                      labelText: 'SKU *',
                      hintText: 'e.g. ITEM-001',
                      border: OutlineInputBorder(),
                    ),
                    maxLength: 100,
                    textCapitalization: TextCapitalization.characters,
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Enter a SKU.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _nameController,
                    decoration: const InputDecoration(
                      labelText: 'Product name *',
                      hintText: 'e.g. Rice, T-shirt or soap',
                      border: OutlineInputBorder(),
                    ),
                    maxLength: 200,
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Enter a product name.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _barcodeController,
                    decoration: const InputDecoration(
                      labelText: 'Barcode (optional)',
                      border: OutlineInputBorder(),
                    ),
                    maxLength: 100,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _categoryController,
                    decoration: const InputDecoration(
                      labelText: 'Category (optional)',
                      hintText: 'e.g. Groceries or clothing',
                      border: OutlineInputBorder(),
                    ),
                    maxLength: 100,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _priceController,
                    decoration: const InputDecoration(
                      labelText: 'Standard selling price *',
                      prefixText: r'$ ',
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    validator: (value) {
                      final input = value?.trim() ?? '';
                      final price = double.tryParse(input);

                      if (input.isEmpty) {
                        return 'Enter a selling price.';
                      }

                      if (price == null || !price.isFinite || price < 0) {
                        return 'Enter a valid non-negative price.';
                      }

                      final parts = input.split('.');
                      if (parts.length > 2 ||
                          (parts.length == 2 && parts[1].length > 2)) {
                        return 'Use no more than 2 decimal places.';
                      }

                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _costPriceController,
                    decoration: const InputDecoration(
                      labelText: 'Cost price *',
                      prefixText: r'$ ',
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    validator: (value) {
                      final input = value?.trim() ?? '';
                      final price = double.tryParse(input);
                      if (input.isEmpty) return 'Enter a cost price.';
                      if (price == null || !price.isFinite || price < 0) {
                        return 'Enter a valid non-negative cost price.';
                      }
                      final parts = input.split('.');
                      if (parts.length > 2 ||
                          (parts.length == 2 && parts[1].length > 2)) {
                        return 'Use no more than 2 decimal places.';
                      }
                      return null;
                    },
                  ),
                  if (isNewProduct) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: _selectedBranchId,
                      isExpanded: true,
                      menuMaxHeight: MediaQuery.sizeOf(context).height * 0.40,
                      decoration: const InputDecoration(
                        labelText: 'Branch for initial stock',
                        border: OutlineInputBorder(),
                      ),
                      items: widget.branches.map((branch) {
                        final id = branch['id']?.toString() ?? '';
                        final name = branch['name']?.toString() ?? 'Branch';
                        final code = branch['code']?.toString() ?? '';

                        return DropdownMenuItem<String>(
                          value: id,
                          child: Text(
                            code.isEmpty ? name : '$name ($code)',
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                        );
                      }).toList(),
                      onChanged: _saving
                          ? null
                          : (value) {
                              setState(() {
                                _selectedBranchId = value;
                                _formError = null;
                              });
                            },
                      hint: const Text('Select a branch'),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _quantityController,
                      decoration: const InputDecoration(
                        labelText: 'Initial quantity',
                        helperText:
                            'Enter 0 if no stock is being received yet.',
                        border: OutlineInputBorder(),
                      ),
                      keyboardType: TextInputType.number,
                      validator: (value) {
                        final input = value?.trim() ?? '';
                        final quantity = int.tryParse(input);

                        if (input.isEmpty) {
                          return 'Enter an initial quantity.';
                        }

                        if (quantity == null ||
                            !quantity.isFinite ||
                            quantity < 0) {
                          return 'Enter a whole number of 0 or more.';
                        }

                        return null;
                      },
                    ),
                  ] else ...[
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Stock quantities are managed separately by branch. '
                        'Editing product details will not change stock.',
                        style: TextStyle(
                          color: context.appColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _descriptionController,
                    decoration: const InputDecoration(
                      labelText: 'Description (optional)',
                      border: OutlineInputBorder(),
                      alignLabelWithHint: true,
                    ),
                    maxLines: 3,
                  ),
                  ...?(_formError == null
                      ? null
                      : <Widget>[
                          const SizedBox(height: 12),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              _formError!,
                              style: TextStyle(
                                color: context.appColors.danger,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ]),
                ],
              ),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: _saving ? null : _saveProduct,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.save_outlined),
          label: Text(_saving ? 'Saving...' : 'Save product'),
        ),
      ],
    );
  }
}
