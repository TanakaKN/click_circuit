import 'package:flutter/material.dart';

import '../services/creditors_api.dart';
import '../services/offline_store.dart';
import 'creditor_details_screen.dart';

class CreditorsScreen extends StatefulWidget {
  final String initialToken;

  /// Account administration is enabled only for the shop owner.
  final bool canManageAccounts;
  final bool readOnly;
  final String? cacheKey;

  const CreditorsScreen({
    super.key,
    required this.initialToken,
    this.canManageAccounts = false,
    this.readOnly = false,
    this.cacheKey,
  });

  @override
  State<CreditorsScreen> createState() => _CreditorsScreenState();
}

class _CreditorsScreenState extends State<CreditorsScreen> {
  static const Color _primaryBlue = Color(0xFF155EEF);
  static const Color _darkText = Color(0xFF172033);

  late final String _token;

  bool _loading = true;
  bool _creating = false;
  String? _error;

  List<Map<String, dynamic>> _creditors = [];

  @override
  void initState() {
    super.initState();
    _token = widget.initialToken;
    _loadCreditors();
  }

  Future<void> _loadCreditors() async {
    if (!mounted) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      try {
        final result = await CreditorsApi.getCreditors(token: _token);

        final rawCreditors = result['creditors'];

        if (rawCreditors is! List) {
          throw Exception(
            'The server returned an unexpected creditor list format.',
          );
        }

        final creditors = rawCreditors
            .whereType<Map>()
            .map((creditor) => Map<String, dynamic>.from(creditor))
            .toList();
        if (widget.cacheKey != null) {
          await OfflineStore.saveSnapshot(
            widget.cacheKey!,
            {'creditors': creditors},
          );
        }

        if (!mounted) return;

        setState(() {
          _creditors = creditors;
          _loading = false;
        });
      } catch (error) {
        final cached = widget.cacheKey == null
            ? null
            : await OfflineStore.readSnapshot(widget.cacheKey!);
        final rawCreditors = cached?['creditors'];
        if (rawCreditors is! List) rethrow;
        if (!mounted) return;
        setState(() {
          _creditors = rawCreditors
              .whereType<Map>()
              .map((creditor) => Map<String, dynamic>.from(creditor))
              .toList();
          _loading = false;
          _error = 'Showing saved creditor balances';
        });
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }


  Future<void> _showCreateCreditorDialog() async {
    if (!widget.canManageAccounts || _creating) return;

    final values = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => const _CreateCreditorDialog(),
    );

    if (values == null || !mounted) return;

    setState(() {
      _creating = true;
    });

    try {
      await CreditorsApi.createCreditor(
        token: _token,
        name: values['name']!,
        phone: values['phone'] ?? '',
        email: values['email'] ?? '',
        address: values['address'] ?? '',
        creditLimit: values['credit_limit']!,
      );

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Creditor account created successfully.'),
          backgroundColor: Color(0xFF067647),
        ),
      );

      await _loadCreditors();
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Could not create creditor: '
            '${e.toString().replaceFirst('Exception: ', '')}',
          ),
          backgroundColor: const Color(0xFFB42318),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _creating = false;
        });
      }
    }
  }

  String _money(dynamic value) {
    final amount = double.tryParse(value?.toString() ?? '') ?? 0;
    return '\$${amount.toStringAsFixed(2)}';
  }

  Widget _buildSummaryCard({
    required String title,
    required String value,
    required IconData icon,
    Color? valueColor,
  }) {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFEAF0FF),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                icon,
                color: _primaryBlue,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: Colors.grey.shade600,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    value,
                    style: const TextStyle(
                      color: _darkText,
                      fontSize: 19,
                      fontWeight: FontWeight.bold,
                    ).copyWith(color: valueColor),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCreditorCard(Map<String, dynamic> creditor) {
    final name = creditor['name']?.toString() ?? 'Unnamed creditor';
    final phone = creditor['phone']?.toString() ?? '';
    final balance =
      double.tryParse(creditor['outstanding_balance']?.toString() ?? '') ??
        0;
    final available = creditor['available_credit'];
    final limit = creditor['credit_limit'];
    final active = creditor['active'] == true;

    return Card(
      elevation: 0,
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () async {
          final creditorId = creditor['id']?.toString();
          if (creditorId == null || creditorId.isEmpty) return;
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => CreditorDetailsScreen(
                token: _token,
                creditorId: creditorId,
                readOnly: widget.readOnly,
              ),
            ),
          );
          if (mounted) _loadCreditors();
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const CircleAvatar(
                  backgroundColor: Color(0xFFEAF0FF),
                  child: Icon(
                    Icons.person_outline_rounded,
                    color: _primaryBlue,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: const TextStyle(
                          color: _darkText,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (phone.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          phone,
                          style: TextStyle(
                            color: Colors.grey.shade600,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: active
                        ? const Color(0xFFECFDF3)
                        : const Color(0xFFFEF3F2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    active ? 'ACTIVE' : 'INACTIVE',
                    style: TextStyle(
                      color: active
                          ? const Color(0xFF067647)
                          : const Color(0xFFB42318),
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _amountColumn(
                    balance > 0
                      ? 'Owes shop'
                      : balance < 0
                        ? 'Credit balance'
                        : 'Settled',
                    _money(balance.abs()),
                    balance > 0
                      ? const Color(0xFFB42318)
                      : const Color(0xFF067647),
                  ),
                ),
                Expanded(
                  child: _amountColumn(
                    'Available credit',
                    _money(available),
                    const Color(0xFF067647),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'Credit limit: ${_money(limit)}',
              style: TextStyle(
                color: Colors.grey.shade700,
                fontSize: 12,
              ),
            ),
          ],
          ),
        ),
      ),
    );
  }

  Widget _amountColumn(
    String label,
    String amount,
    Color color,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.grey.shade600,
            fontSize: 12,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          amount,
          style: TextStyle(
            color: color,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _buildContent() {
    if (_loading && _creditors.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    }

    if (_error != null && _creditors.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_outlined,
                size: 48,
                color: Colors.grey,
              ),
              const SizedBox(height: 14),
              Text(
                _error!,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _loadCreditors,
                icon: const Icon(Icons.refresh),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }

    if (_creditors.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: const [
          SizedBox(height: 70),
          Icon(
            Icons.people_outline_rounded,
            size: 64,
            color: Colors.grey,
          ),
          SizedBox(height: 16),
          Text(
            'No creditor accounts found.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: 8),
          Text(
            'Creditor accounts will appear here when they are available.',
            textAlign: TextAlign.center,
          ),
        ],
      );
    }

    final totalOutstanding = _creditors.fold<double>(
      0,
      (total, creditor) =>
          total +
          (double.tryParse(
                creditor['outstanding_balance']?.toString() ?? '',
              ) ??
              0),
    );

    return RefreshIndicator(
      onRefresh: _loadCreditors,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Credit overview',
            style: TextStyle(
              color: _darkText,
              fontSize: 19,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 10),
          _buildSummaryCard(
            title: 'Creditor accounts',
            value: _creditors.length.toString(),
            icon: Icons.people_outline_rounded,
          ),
          _buildSummaryCard(
            title: totalOutstanding < 0
                ? 'Net creditor credit'
                : 'Total outstanding',
            value: _money(totalOutstanding),
            icon: Icons.account_balance_wallet_outlined,
            valueColor: totalOutstanding > 0
                ? const Color(0xFFB42318)
                : totalOutstanding < 0
                    ? const Color(0xFF067647)
                    : null,
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Creditor accounts',
                  style: TextStyle(
                    color: _darkText,
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Refresh creditors',
                onPressed: _loading ? null : _loadCreditors,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          if (_error != null) ...[
            Text(
              'Refresh failed: $_error',
              style: const TextStyle(
                color: Color(0xFFB42318),
              ),
            ),
            const SizedBox(height: 10),
          ],
          ..._creditors.map(_buildCreditorCard),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FB),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: _darkText,
        elevation: 0,
        title: const Text(
          'Creditor Accounts',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (widget.canManageAccounts)
            IconButton(
              tooltip: 'Add creditor',
              onPressed: _creating ? null : _showCreateCreditorDialog,
              icon: const Icon(Icons.person_add_alt_1_rounded),
            ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _loadCreditors,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: _buildContent(),
      ),
    );
  }
}


class _CreateCreditorDialog extends StatefulWidget {
  const _CreateCreditorDialog();

  @override
  State<_CreateCreditorDialog> createState() => _CreateCreditorDialogState();
}

class _CreateCreditorDialogState extends State<_CreateCreditorDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _addressController = TextEditingController();
  final _creditLimitController = TextEditingController(text: '0.00');

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _addressController.dispose();
    _creditLimitController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add creditor account'),
      content: SizedBox(
        width: 440,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _nameController,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Creditor name *',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    final name = value?.trim() ?? '';
                    if (name.isEmpty) return 'Enter the creditor name.';
                    if (name.length > 200) {
                      return 'Name must be 200 characters or fewer.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Phone (optional)',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) =>
                      (value?.trim().length ?? 0) > 30
                          ? 'Phone must be 30 characters or fewer.'
                          : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _emailController,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Email (optional)',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    final email = value?.trim() ?? '';
                    if (email.isNotEmpty &&
                        !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                            .hasMatch(email)) {
                      return 'Enter a valid email address.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _addressController,
                  maxLines: 2,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Address (optional)',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _creditLimitController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Credit limit *',
                    prefixText: '\$ ',
                    helperText: 'Enter 0 if this creditor has no credit facility yet.',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    final raw = value?.trim() ?? '';
                    final amount = double.tryParse(raw);
                    if (raw.isEmpty || amount == null) {
                      return 'Enter a valid credit limit.';
                    }
                    if (!amount.isFinite || amount < 0) {
                      return 'Credit limit cannot be negative.';
                    }
                    if (amount > 999999999) {
                      return 'Credit limit is too large.';
                    }
                    return null;
                  },
                ),
              ],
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
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;

            Navigator.of(context).pop(<String, String>{
              'name': _nameController.text.trim(),
              'phone': _phoneController.text.trim(),
              'email': _emailController.text.trim(),
              'address': _addressController.text.trim(),
              'credit_limit':
                  double.parse(_creditLimitController.text.trim())
                      .toStringAsFixed(2),
            });
          },
          icon: const Icon(Icons.person_add_alt_1_rounded),
          label: const Text('Create creditor'),
        ),
      ],
    );
  }
}
