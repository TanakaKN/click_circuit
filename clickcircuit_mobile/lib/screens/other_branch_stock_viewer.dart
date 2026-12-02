import 'package:flutter/material.dart';

import '../services/app_error_handler.dart';

import '../services/platform_admin_api.dart';
import '../utils/clickcircuit_formatters.dart';

/// Read-only stock viewer. Backend must scope getBranchStock to the user's shop.
class OtherBranchStockViewer extends StatefulWidget {
  final String token;
  final String ownBranchId;
  const OtherBranchStockViewer({
    super.key,
    required this.token,
    required this.ownBranchId,
  });

  @override
  State<OtherBranchStockViewer> createState() => _OtherBranchStockViewerState();
}

class _OtherBranchStockViewerState extends State<OtherBranchStockViewer> {
  bool loading = true;
  String? error;
  String search = '';
  List<Map<String, dynamic>> rows = [];

  String _id(dynamic value) =>
      value is Map ? (value['id'] ?? '').toString() : (value ?? '').toString();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final response = await PlatformAdminApi.getBranchStock(
        token: widget.token,
      );
      final raw = response['results'] ?? response['stock'] ?? [];
      if (raw is! List) throw const FormatException('Invalid stock response');
      final result = raw
          .whereType<Map>()
          .map((r) => Map<String, dynamic>.from(r))
          .where(
            (r) => _id(r['branch_id'] ?? r['branch']) != widget.ownBranchId,
          )
          .toList();
      if (!mounted) return;
      setState(() {
        rows = result;
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = ClickCircuitErrorHandler.message(e);
        loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = rows.where((r) {
      final product = r['product'] is Map ? r['product'] as Map : const {};
      final branch = r['branch'] is Map ? r['branch'] as Map : const {};
      return '${r['product_name'] ?? product['name'] ?? ''} ${r['branch_name'] ?? branch['name'] ?? ''}'
          .toLowerCase()
          .contains(search.toLowerCase());
    }).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Other Branch Stock'),
        actions: [
          IconButton(
            onPressed: loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Row(
                children: [
                  Icon(Icons.lock_outline, size: 17),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text('Read-only · Other branches in your shop'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search product or branch',
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) => setState(() => search = value),
              ),
            ),
            Expanded(
              child: loading
                  ? const Center(child: CircularProgressIndicator())
                  : error != null
                  ? Center(child: Text(error!))
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final row = filtered[index];
                          final product = row['product'] is Map
                              ? row['product'] as Map
                              : const {};
                          final branch = row['branch'] is Map
                              ? row['branch'] as Map
                              : const {};
                          final productName =
                              (row['product_name'] ??
                                      product['name'] ??
                                      'Product')
                                  .toString();
                          final branchName =
                              (row['branch_name'] ?? branch['name'] ?? 'Branch')
                                  .toString();
                          final quantity = ClickCircuitFormatters.stock(
                            row['quantity'],
                          );
                          return Card(
                            margin: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 5,
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 14,
                              ),
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final narrow = constraints.maxWidth < 270;
                                  final details = Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        productName,
                                        softWrap: true,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 14,
                                        ),
                                      ),
                                      const SizedBox(height: 5),
                                      Text(
                                        branchName,
                                        softWrap: true,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  );
                                  final stock = Text(
                                    quantity,
                                    textAlign: TextAlign.end,
                                    softWrap: true,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  );
                                  if (narrow) {
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        details,
                                        const SizedBox(height: 10),
                                        Align(
                                          alignment: Alignment.centerRight,
                                          child: stock,
                                        ),
                                      ],
                                    );
                                  }
                                  return Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      Expanded(child: details),
                                      const SizedBox(width: 12),
                                      Flexible(
                                        flex: 0,
                                        child: ConstrainedBox(
                                          constraints: BoxConstraints(
                                            maxWidth:
                                                constraints.maxWidth * 0.38,
                                          ),
                                          child: stock,
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
