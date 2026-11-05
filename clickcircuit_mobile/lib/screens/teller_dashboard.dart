import 'package:flutter/material.dart';

import '../services/local_auth_service.dart';
import '../services/offline_store.dart';
import '../services/platform_admin_api.dart';
import '../services/transaction_sync_service.dart';
import '../utils/clickcircuit_formatters.dart';
import 'branch_manager_pos_screen.dart';
import 'cash_out_screen.dart';
import 'creditors_screen.dart';
import 'login_screen.dart';
import 'other_branch_stock_viewer.dart';
import 'printer_settings_screen.dart';

class TellerDashboard extends StatefulWidget {
  final String token;
  final String branchId;
  final String branchName;
  final VoidCallback? onLogout;

  const TellerDashboard({
    super.key,
    required this.token,
    required this.branchId,
    required this.branchName,
    this.onLogout,
  });

  @override
  State<TellerDashboard> createState() => _TellerDashboardState();
}

class _TellerDashboardState extends State<TellerDashboard> {
  static const _ink = Color(0xFF172033);
  static const _blue = Color(0xFF155EEF);
  static const _orange = Color(0xFFB54708);

  int _section = 0;
  bool _passwordBusy = false;
  String _syncInterval = 'instant';
  int _pendingSyncCount = 0;
  bool _syncBusy = false;

  @override
  void initState() {
    super.initState();
    _loadSyncPolicy();
  }

  Future<void> _loadSyncPolicy() async {
    var interval = 'instant';
    try {
      final result = await PlatformAdminApi.getSyncSettings(
        token: widget.token,
      );
      interval = result['sync_interval']?.toString() ?? interval;
    } catch (_) {
      interval = await TransactionSyncService.readPolicy() ?? interval;
    }
    if (!mounted) return;
    setState(() => _syncInterval = interval);
    await TransactionSyncService.configure(
      token: widget.token,
      interval: interval,
    );
    await _refreshPendingCount();
  }

  Future<void> _refreshPendingCount() async {
    final count = await TransactionSyncService.pendingCount();
    if (mounted) setState(() => _pendingSyncCount = count);
  }

  Future<void> _syncNow() async {
    if (_syncInterval != 'manual' || _syncBusy) return;
    setState(() => _syncBusy = true);
    await TransactionSyncService.syncPending();
    await _refreshPendingCount();
    if (!mounted) return;
    setState(() => _syncBusy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          TransactionSyncService.lastError == null
              ? 'Sync complete. $_pendingSyncCount events remain pending.'
              : 'Sync paused: ${TransactionSyncService.lastError}',
        ),
      ),
    );
  }

  Future<void> _openPos() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => BranchManagerPosScreen(
        token: widget.token,
        branchId: widget.branchId,
        branchName: widget.branchName,
      ),
    ),
  );

  Future<void> _openCreditors() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => CreditorsScreen(
        initialToken: widget.token,
        canManageAccounts: false,
        readOnly: true,
        cacheKey: 'creditors:${widget.branchId}',
      ),
    ),
  );

  Future<void> _openPrinterSettings() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const PrinterSettingsScreen()),
  );

  Future<void> _changePassword() async {
    if (_passwordBusy) return;
    final values = await showDialog<List<String>>(
      context: context,
      builder: (_) => const _TellerPasswordDialog(),
    );
    if (values == null || !mounted) return;
    setState(() => _passwordBusy = true);
    try {
      await PlatformAdminApi.changePassword(
        token: widget.token,
        currentPassword: values[0],
        newPassword: values[1],
        confirmPassword: values[2],
      );
      final username = await LocalAuthService.activeUsername();
      if (username != null) {
        await LocalAuthService.updateLocalPassword(
          username: username,
          newPassword: values[1],
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Password changed successfully.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.toString().replaceFirst('Exception: ', '')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _passwordBusy = false);
    }
  }

  Future<void> _confirmSignOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Leave the teller dashboard and return to sign in?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Stay'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // Allow the parent to clear its session, then ensure the user reaches
    // the login screen even when this dashboard is the root route.
    widget.onLogout?.call();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  Future<void> _handleBack() async {
    if (_section != 0) {
      setState(() => _section = 0);
      return;
    }
    await _confirmSignOut();
  }

  Widget _tile({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFFE7EBF3)),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: accent, size: 28),
              const Spacer(),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _ink,
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFF667085), fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dashboard() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 900
            ? 4
            : constraints.maxWidth >= 560
            ? 2
            : 2;
        return ListView(
          padding: const EdgeInsets.all(18),
          children: [
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: const Color(0xFF155EEF),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'TELLER WORKSPACE',
                    style: TextStyle(
                      color: Color(0xFFDDE7FF),
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    widget.branchName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 5),
                  const Text(
                    'Ready for checkout',
                    style: TextStyle(color: Color(0xFFE5EEFF)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _syncInterval == 'manual' && !_syncBusy
                    ? _syncNow
                    : null,
                icon: _syncBusy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync),
                label: Text(
                  _syncInterval == 'manual'
                      ? 'Sync now ($_pendingSyncCount pending)'
                      : 'Automatic sync • ${TransactionSyncService.intervalLabels[_syncInterval] ?? _syncInterval}',
                ),
              ),
            ),
            const SizedBox(height: 12),
            GridView.count(
              crossAxisCount: columns,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              mainAxisExtent: 156,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _tile(
                  title: 'Point of Sale',
                  subtitle: 'Create cash or creditor sales',
                  icon: Icons.point_of_sale_outlined,
                  accent: _blue,
                  onTap: _openPos,
                ),
                _tile(
                  title: 'Creditors',
                  subtitle: 'View balances and account history',
                  icon: Icons.account_balance_wallet_outlined,
                  accent: _orange,
                  onTap: _openCreditors,
                ),
                _tile(
                  title: 'Expenses & drawings',
                  subtitle: 'Record branch cash-outs',
                  icon: Icons.money_off,
                  accent: _orange,
                  onTap: () => setState(() => _section = 3),
                ),
                _tile(
                  title: 'Available stock',
                  subtitle: 'Check stock at this branch',
                  icon: Icons.inventory_2_outlined,
                  accent: _blue,
                  onTap: () => setState(() => _section = 1),
                ),
                _tile(
                  title: 'Other Branch Stock',
                  subtitle: 'View other branches, read-only',
                  icon: Icons.visibility_outlined,
                  accent: _blue,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => OtherBranchStockViewer(
                        token: widget.token,
                        ownBranchId: widget.branchId,
                      ),
                    ),
                  ),
                ),
                _tile(
                  title: 'Settings',
                  subtitle: 'Password, printer and sign out',
                  icon: Icons.settings_outlined,
                  accent: _orange,
                  onTap: () => setState(() => _section = 2),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _settings() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          elevation: 0,
          child: ListTile(
            leading: const Icon(Icons.lock_outline, color: _blue),
            title: const Text('Change password'),
            subtitle: const Text('Update your account password'),
            trailing: _passwordBusy
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.chevron_right),
            onTap: _passwordBusy ? null : _changePassword,
          ),
        ),
        Card(
          elevation: 0,
          child: ListTile(
            leading: const Icon(Icons.print_outlined, color: _orange),
            title: const Text('Bluetooth printer'),
            subtitle: const Text('Search, connect and test a receipt printer'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openPrinterSettings,
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _confirmSignOut,
          icon: const Icon(Icons.logout),
          label: const Text('Sign out'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = switch (_section) {
      1 => 'Available stock',
      2 => 'Settings',
      3 => 'Expenses & drawings',
      _ => 'Teller dashboard',
    };
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _handleBack();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F7FB),
        appBar: AppBar(
          backgroundColor: Colors.white,
          foregroundColor: _ink,
          title: Text(title),
        ),
        body: SafeArea(
          child: switch (_section) {
            1 => _TellerStockScreen(
              token: widget.token,
              branchId: widget.branchId,
            ),
            2 => _settings(),
            3 => CashOutScreen(token: widget.token, branchId: widget.branchId),
            _ => _dashboard(),
          },
        ),
      ),
    );
  }
}

class _TellerStockScreen extends StatefulWidget {
  final String token;
  final String branchId;

  const _TellerStockScreen({required this.token, required this.branchId});

  @override
  State<_TellerStockScreen> createState() => _TellerStockScreenState();
}

class _TellerStockScreenState extends State<_TellerStockScreen> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _stock = [];

  @override
  void initState() {
    super.initState();
    _loadStock();
  }

  String _id(dynamic value) {
    if (value is Map) return (value['id'] ?? '').toString();
    return value?.toString() ?? '';
  }

  Future<void> _loadStock() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await PlatformAdminApi.getBranchStock(token: widget.token);
      final raw = result['results'] ?? result['stock'] ?? [];
      if (raw is! List) throw Exception('Unexpected stock response.');
      final rows = raw.whereType<Map>().map(Map<String, dynamic>.from).where((
        row,
      ) {
        return _id(row['branch_id'] ?? row['branch']) == widget.branchId;
      }).toList();
      await OfflineStore.saveSnapshot('teller-stock:${widget.branchId}', {
        'stock': rows,
      });
      if (!mounted) return;
      setState(() {
        _stock = rows;
        _loading = false;
      });
    } catch (error) {
      final cached = await OfflineStore.readSnapshot(
        'teller-stock:${widget.branchId}',
      );
      final raw = cached?['stock'];
      if (raw is List) {
        if (!mounted) return;
        setState(() {
          _stock = raw
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList();
          _error = null;
          _loading = false;
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        _error = error.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _loadStock,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _loadStock,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '${_stock.length} products at this branch',
            style: const TextStyle(color: Color(0xFF667085)),
          ),
          const SizedBox(height: 8),
          if (_stock.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'No stock records found.',
                textAlign: TextAlign.center,
              ),
            ),
          ..._stock.map((row) {
            final product = row['product'] is Map
                ? Map<String, dynamic>.from(row['product'] as Map)
                : <String, dynamic>{};
            final quantity =
                double.tryParse(row['quantity']?.toString() ?? '') ?? 0;
            final color = quantity > 0
                ? const Color(0xFF067647)
                : const Color(0xFFB42318);
            return Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text(
                  row['product_name']?.toString() ??
                      product['name']?.toString() ??
                      'Product',
                ),
                subtitle: Text(
                  'SKU: ${row['product_sku'] ?? product['sku'] ?? '-'}',
                ),
                trailing: Text(
                  ClickCircuitFormatters.stock(quantity),
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}

class _TellerPasswordDialog extends StatefulWidget {
  const _TellerPasswordDialog();

  @override
  State<_TellerPasswordDialog> createState() => _TellerPasswordDialogState();
}

class _TellerPasswordDialogState extends State<_TellerPasswordDialog> {
  final _formKey = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Change password'),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _current,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Current password',
                ),
                validator: (value) => value == null || value.isEmpty
                    ? 'Enter your current password.'
                    : null,
              ),
              TextFormField(
                controller: _next,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'New password'),
                validator: (value) => (value?.length ?? 0) < 8
                    ? 'Use at least 8 characters.'
                    : null,
              ),
              TextFormField(
                controller: _confirm,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Confirm new password',
                ),
                validator: (value) =>
                    value != _next.text ? 'Passwords do not match.' : null,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (_formKey.currentState!.validate()) {
              Navigator.pop(context, [
                _current.text,
                _next.text,
                _confirm.text,
              ]);
            }
          },
          child: const Text('Update password'),
        ),
      ],
    );
  }
}
