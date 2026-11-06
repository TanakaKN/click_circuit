import 'package:flutter/material.dart';

import '../services/local_auth_service.dart';
import '../services/offline_store.dart';
import '../services/platform_admin_api.dart';
import '../services/transaction_sync_service.dart';

class CashOutScreen extends StatefulWidget {
  final String token;
  final String branchId;
  final bool manageCategoriesOnly;

  const CashOutScreen({
    super.key,
    required this.token,
    this.branchId = '',
    this.manageCategoriesOnly = false,
  });

  @override
  State<CashOutScreen> createState() => _CashOutScreenState();
}

class _CashOutScreenState extends State<CashOutScreen> {
  static const _ink = Color(0xFF172033);
  static const _red = Color(0xFFB42318);
  static const _orange = Color(0xFFB54708);

  final _amountController = TextEditingController();
  final _notesController = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  String _kind = 'expense';
  String? _selectedCategoryId;
  String? _error;
  List<Map<String, dynamic>> _categories = [];

  List<Map<String, dynamic>> get _visibleCategories => _categories
      .where((category) => category['kind']?.toString() == _kind)
      .toList();

  @override
  void initState() {
    super.initState();
    _loadCategories();
  }

  @override
  void dispose() {
    _amountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _loadCategories() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await PlatformAdminApi.getCashOutCategories(
        token: widget.token,
      );
      final raw = result['categories'];
      if (raw is! List) throw Exception('Invalid category response.');
      final categories = raw
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      await OfflineStore.saveSnapshot('cash-out-categories', {
        'categories': categories,
      });
      if (!mounted) return;
      setState(() {
        _categories = categories;
        _selectedCategoryId = _visibleCategories.firstOrNull?['id']?.toString();
        _loading = false;
      });
    } catch (error) {
      final cached = await OfflineStore.readSnapshot('cash-out-categories');
      final raw = cached?['categories'];
      if (!mounted) return;
      if (raw is List) {
        final categories = raw
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
        setState(() {
          _categories = categories;
          _selectedCategoryId = _visibleCategories.firstOrNull?['id']
              ?.toString();
          _loading = false;
        });
      } else {
        setState(() {
          _error = error.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  Future<void> _addCategory() async {
    if (_saving) return;

    // The dialog owns its text controller so it is disposed only after the
    // dialog widget is removed, not while its closing animation is running.
    final values = await showDialog<List<String>>(
      context: context,
      builder: (_) => const _AddCashOutCategoryDialog(),
    );

    if (!mounted || values == null) return;

    setState(() => _saving = true);
    try {
      await PlatformAdminApi.createCashOutCategory(
        token: widget.token,
        kind: values[0],
        name: values[1],
      );
      if (!mounted) return;

      await _loadCategories();
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cash-out category created.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.toString().replaceFirst('Exception: ', '')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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

  Future<void> _submit() async {
    if (_saving) return;
    final amount = double.tryParse(_amountController.text.trim());
    if (amount == null || !amount.isFinite || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter an amount greater than zero.')),
      );
      return;
    }
    if (_selectedCategoryId == null || widget.branchId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a category and active branch.')),
      );
      return;
    }

    setState(() => _saving = true);
    final eventId = TransactionSyncService.newEventId();
    final payload = <String, dynamic>{
      'client_event_id': eventId,
      'client_created_at': DateTime.now().toUtc().toIso8601String(),
      'branch_id': widget.branchId,
      'category_id': _selectedCategoryId,
      'amount': amount.toStringAsFixed(2),
      'notes': _notesController.text.trim(),
    };
    var queuedOffline = false;
    try {
      try {
        await PlatformAdminApi.createCashOutEntry(
          token: widget.token,
          clientEventId: eventId,
          clientCreatedAt: payload['client_created_at']!.toString(),
          branchId: widget.branchId,
          categoryId: _selectedCategoryId!,
          amount: amount.toStringAsFixed(2),
          notes: _notesController.text.trim(),
        );
      } catch (error) {
        if (!_isNetworkError(error)) rethrow;
        queuedOffline = true;
        await TransactionSyncService.enqueue(
          eventType: 'cash_out',
          actorUsername: await LocalAuthService.activeUsername() ?? '',
          eventId: eventId,
          payload: payload,
        );
      }
      if (!mounted) return;
      _amountController.clear();
      _notesController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            queuedOffline
                ? 'Saved offline and pending sync.'
                : '${_kind == 'expense' ? 'Expense' : 'Drawing'} recorded.',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.toString().replaceFirst('Exception: ', '')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.manageCategoriesOnly
        ? 'Cash-out categories'
        : 'Expenses and drawings';
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        automaticallyImplyLeading: false,
        actions: [
          if (widget.manageCategoriesOnly)
            IconButton(
              tooltip: 'Add category',
              onPressed: _saving ? null : _addCategory,
              icon: const Icon(Icons.add),
            ),
          IconButton(
            tooltip: 'Refresh categories',
            onPressed: _loading ? null : _loadCategories,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null && _categories.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(_error!, textAlign: TextAlign.center),
                ),
              )
            : widget.manageCategoriesOnly
            ? _categoryList()
            : _entryForm(),
      ),
    );
  }

  Widget _categoryList() {
    if (_categories.isEmpty) {
      return const Center(
        child: Text(
          'No categories configured. Add an expense or drawing category.',
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final kind in ['expense', 'drawing']) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 8),
            child: Text(
              kind == 'expense' ? 'Expenses' : 'Drawings',
              style: const TextStyle(
                color: _ink,
                fontWeight: FontWeight.w700,
                fontSize: 17,
              ),
            ),
          ),
          ..._categories
              .where((item) => item['kind'] == kind)
              .map(
                (item) => Card(
                  elevation: 0,
                  child: ListTile(
                    leading: Icon(
                      kind == 'expense'
                          ? Icons.receipt_long_outlined
                          : Icons.account_balance_wallet_outlined,
                      color: kind == 'expense' ? _orange : _red,
                    ),
                    title: Text(item['name']?.toString() ?? 'Category'),
                  ),
                ),
              ),
        ],
      ],
    );
  }

  Widget _entryForm() {
    final categories = _visibleCategories;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(
              value: 'expense',
              label: Text('Expense'),
              icon: Icon(Icons.receipt_long_outlined),
            ),
            ButtonSegment(
              value: 'drawing',
              label: Text('Drawing'),
              icon: Icon(Icons.account_balance_wallet_outlined),
            ),
          ],
          selected: {_kind},
          onSelectionChanged: (selection) {
            setState(() {
              _kind = selection.first;
              _selectedCategoryId = _visibleCategories.firstOrNull?['id']
                  ?.toString();
            });
          },
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue:
              categories.any(
                (item) => item['id']?.toString() == _selectedCategoryId,
              )
              ? _selectedCategoryId
              : null,
          decoration: InputDecoration(
            labelText: 'Category',
            suffixIcon: categories.isEmpty
                ? null
                : const Icon(Icons.expand_more),
          ),
          items: categories
              .map(
                (item) => DropdownMenuItem(
                  value: item['id']?.toString(),
                  child: Text(item['name']?.toString() ?? 'Category'),
                ),
              )
              .toList(),
          onChanged: (value) => setState(() => _selectedCategoryId = value),
        ),
        if (categories.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'The shop owner must configure categories before cash-outs can be recorded.',
            ),
          ),
        const SizedBox(height: 14),
        TextField(
          controller: _amountController,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Amount',
            prefixText: 'USD ',
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _notesController,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'Notes (optional)'),
        ),
        const SizedBox(height: 18),
        FilledButton.icon(
          onPressed: _saving || categories.isEmpty ? null : _submit,
          icon: _saving
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check),
          label: Text(
            _saving
                ? 'Saving'
                : 'Record ${_kind == 'expense' ? 'expense' : 'drawing'}',
          ),
        ),
      ],
    );
  }
}

// Keeping the input controller inside the dialog fixes the Flutter error that
// can happen when showDialog completes before its exit animation has finished.
class _AddCashOutCategoryDialog extends StatefulWidget {
  const _AddCashOutCategoryDialog();

  @override
  State<_AddCashOutCategoryDialog> createState() =>
      _AddCashOutCategoryDialogState();
}

class _AddCashOutCategoryDialogState extends State<_AddCashOutCategoryDialog> {
  final _nameController = TextEditingController();
  String _kind = 'expense';
  bool _closing = false;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _close([List<String>? result]) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context, rootNavigator: true).pop(result);
  }

  void _add() {
    final name = _nameController.text.trim();
    if (name.isEmpty) return;
    _close([_kind, name]);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add cash-out category'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'expense', label: Text('Expense')),
                  ButtonSegment(value: 'drawing', label: Text('Drawing')),
                ],
                selected: {_kind},
                onSelectionChanged: (value) {
                  setState(() => _kind = value.first);
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _nameController,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _add(),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'Category name'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => _close(), child: const Text('Cancel')),
        FilledButton(
          onPressed: _nameController.text.trim().isEmpty ? null : _add,
          child: const Text('Add category'),
        ),
      ],
    );
  }
}
