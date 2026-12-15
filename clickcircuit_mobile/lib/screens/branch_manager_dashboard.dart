import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';

import '../services/platform_admin_api.dart';
import '../services/transaction_sync_service.dart';
import 'account_settings_screen.dart';
import 'branch_manager_daily_figures.dart';
import 'branch_manager_pos_screen.dart';
import 'branch_manager_sales_history_screen.dart';
import 'branch_stock_receiving_screen.dart';
import 'cash_out_screen.dart';
import 'creditors_screen.dart';
import 'login_screen.dart';
import 'other_branch_stock_viewer.dart';
import 'product_management_screen.dart';
import 'receipt_configuration_screen.dart';
import 'daily_cash_accounts_screen.dart';

class BranchManagerDashboard extends StatefulWidget {
  final String token;
  final String branchId;
  final String branchName;

  final VoidCallback? onLogout;
  final VoidCallback? onOpenPos;
  final VoidCallback? onOpenInventory;
  final VoidCallback? onOpenCreditors;
  final VoidCallback? onOpenStaff;
  final VoidCallback? onOpenBranchOperations;

  const BranchManagerDashboard({
    super.key,
    required this.token,
    required this.branchId,
    this.branchName = 'My Branch',
    this.onLogout,
    this.onOpenPos,
    this.onOpenInventory,
    this.onOpenCreditors,
    this.onOpenStaff,
    this.onOpenBranchOperations,
  });

  @override
  State<BranchManagerDashboard> createState() => _BranchManagerDashboardState();
}

class _BranchManagerDashboardState extends State<BranchManagerDashboard> {
  int _section = 0;
  int _summaryVersion = 0;

  bool _staffLoading = false;
  bool _staffBusy = false;
  String? _staffError;
  String _syncInterval = 'instant';
  int _pendingSyncCount = 0;
  bool _syncBusy = false;

  List<Map<String, dynamic>> _staff = [];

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
    final pendingCount = await TransactionSyncService.pendingCount();
    if (mounted) setState(() => _pendingSyncCount = pendingCount);
  }

  Future<void> _syncNow() async {
    if (_syncInterval != 'manual' || _syncBusy) return;
    setState(() => _syncBusy = true);
    await TransactionSyncService.syncPending();
    final pendingCount = await TransactionSyncService.pendingCount();
    if (!mounted) return;
    setState(() {
      _pendingSyncCount = pendingCount;
      _syncBusy = false;
    });
    _message(
      TransactionSyncService.lastError == null
          ? 'Sync complete. $pendingCount events remain pending.'
          : 'Sync paused: ${TransactionSyncService.lastError}',
    );
  }

  Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;

    if (value is Map) {
      return value.map((key, value) => MapEntry(key.toString(), value));
    }

    return {};
  }

  List<Map<String, dynamic>> _asList(dynamic value) {
    if (value is! List) return [];

    return value
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  String _errorText(Object error) {
    return ClickCircuitErrorHandler.message(error);
  }

  void _message(String text) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _pushScreen(Widget screen) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));

    if (!mounted) return;

    _refreshSummary();
  }

  void _refreshSummary() {
    if (!mounted) return;

    setState(() {
      _summaryVersion++;
    });
  }

  void _backToDashboard() {
    setState(() {
      _section = 0;
      _summaryVersion++;
    });
  }

  void _openPos() {
    if (widget.onOpenPos != null) {
      widget.onOpenPos!();
      return;
    }

    _pushScreen(
      BranchManagerPosScreen(
        token: widget.token,
        branchId: widget.branchId,
        branchName: widget.branchName,
      ),
    );
  }

  void _openCashOut() {
    _pushScreen(CashOutScreen(token: widget.token, branchId: widget.branchId));
  }

  void _openStockReceiving() {
    _pushScreen(
      BranchStockReceivingScreen(
        token: widget.token,
        branchId: widget.branchId,
        branchName: widget.branchName,
      ),
    );
  }

  void _openInventory() {
    if (widget.onOpenInventory != null) {
      widget.onOpenInventory!();
      return;
    }

    _pushScreen(ProductManagementScreen(initialToken: widget.token));
  }

  void _openCreditors() {
    if (widget.onOpenCreditors != null) {
      widget.onOpenCreditors!();
      return;
    }

    _pushScreen(
      CreditorsScreen(
        initialToken: widget.token,
        canManageAccounts: false,
        cacheKey: 'creditors:${widget.branchId}',
      ),
    );
  }

  void _openStaff() {
    if (widget.onOpenStaff != null) {
      widget.onOpenStaff!();
      return;
    }

    setState(() => _section = 2);
    _loadStaff();
  }

  void _openOtherBranchStock() {
    _pushScreen(
      OtherBranchStockViewer(token: widget.token, ownBranchId: widget.branchId),
    );
  }

  Future<void> _signOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Leave the branch dashboard and return to sign in?',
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
    if (widget.onLogout != null) {
      widget.onLogout!();
      return;
    }

    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  Future<void> _handleBack() async {
    if (_section != 0) {
      _backToDashboard();
      return;
    }
    await _signOut();
  }

  void _openSettings() {
    setState(() => _section = 5);
  }

  Future<void> _loadStaff() async {
    if (_staffLoading) return;

    setState(() {
      _staffLoading = true;
      _staffError = null;
    });

    try {
      final result = await PlatformAdminApi.getStaff(token: widget.token);

      final raw =
          result['results'] ??
          result['staff'] ??
          result['users'] ??
          result['data'];

      final items = _asList(raw);

      final branchStaff = items.where((staff) {
        final branch = _asMap(staff['branch']);

        final staffBranchId =
            (staff['branch_id'] ?? branch['id'] ?? staff['assigned_branch_id'])
                ?.toString();

        if (staffBranchId == null || staffBranchId.isEmpty) {
          return true;
        }

        return staffBranchId == widget.branchId;
      }).toList();

      if (!mounted) return;

      setState(() {
        _staff = branchStaff;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _staffError = _errorText(error);
      });
    } finally {
      if (mounted) {
        setState(() => _staffLoading = false);
      }
    }
  }

  Future<void> _createStaff() async {
    if (_staffBusy) return;

    final values = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => const _BranchStaffDialog(),
    );

    if (values == null || !mounted) return;

    setState(() => _staffBusy = true);

    try {
      final result = await PlatformAdminApi.createStaff(
        token: widget.token,
        username: values['username']!,
        role: 'teller',
        branchId: widget.branchId,
        firstName: values['first_name'] ?? '',
        lastName: values['last_name'] ?? '',
        email: values['email'] ?? '',
      );

      if (!mounted) return;

      final password =
          result['temporary_password']?.toString() ?? 'Not returned by server';

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Staff account created'),
          content: SelectableText(
            'Username: ${values['username']}\n'
            'Temporary password: $password\n\n'
            'Share these credentials securely. '
            'The staff member must change their '
            'temporary password at first login.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Done'),
            ),
          ],
        ),
      );

      if (mounted) {
        await _loadStaff();
      }
    } catch (error) {
      _message('Could not create staff: ${_errorText(error)}');
    } finally {
      if (mounted) {
        setState(() => _staffBusy = false);
      }
    }
  }

  Future<void> _resetStaffPassword(Map<String, dynamic> staff) async {
    final id = int.tryParse(staff['id']?.toString() ?? '');

    if (id == null) {
      _message('Staff ID is missing.');
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset password?'),
        content: Text(
          'Generate a new temporary password for '
          '${staff['username'] ?? 'this staff member'}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _staffBusy = true);

    try {
      final result = await PlatformAdminApi.resetStaffPassword(
        token: widget.token,
        userId: id,
      );

      if (!mounted) return;

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Temporary password'),
          content: SelectableText(
            result['temporary_password']?.toString() ??
                'No password returned by server.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    } catch (error) {
      _message(_errorText(error));
    } finally {
      if (mounted) {
        setState(() => _staffBusy = false);
      }
    }
  }

  Future<void> _changeStaffStatus(Map<String, dynamic> staff) async {
    final id = int.tryParse(staff['id']?.toString() ?? '');

    if (id == null) {
      _message('Staff ID is missing.');
      return;
    }

    final active = staff['is_active'] != false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(active ? 'Deactivate staff?' : 'Reactivate staff?'),
        content: Text(
          'Update access for '
          '${staff['username'] ?? 'this staff member'}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _staffBusy = true);

    try {
      await PlatformAdminApi.setStaffStatus(
        token: widget.token,
        userId: id,
        isActive: !active,
      );

      if (!mounted) return;

      _message(
        active ? 'Staff account deactivated.' : 'Staff account reactivated.',
      );

      await _loadStaff();
    } catch (error) {
      _message(_errorText(error));
    } finally {
      if (mounted) {
        setState(() => _staffBusy = false);
      }
    }
  }

  Color get _blue => context.appColors.primary;
  static const _orange = Color(0xFFFF8A00);
  Color get _ink => context.appColors.ink;

  Widget _dashboardTile({
    required String title,
    required String description,
    required IconData icon,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return Material(
      color: context.appColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: context.appColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: accent, size: 25),
              ),
              const SizedBox(height: 12),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _ink,
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.appColors.muted, fontSize: 12),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Icon(
                  Icons.arrow_forward_rounded,
                  color: accent,
                  size: 18,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dashboardHome() {
    final modules = <Widget>[
      _dashboardTile(
        title: 'Point of Sale',
        description: 'Checkout cash and credit sales',
        icon: Icons.point_of_sale_rounded,
        accent: _blue,
        onTap: _openPos,
      ),
      _dashboardTile(
        title: 'Expenses & Drawings',
        description: 'Record authorised branch cash-outs',
        icon: Icons.payments_outlined,
        accent: _orange,
        onTap: _openCashOut,
      ),
      _dashboardTile(
        title: 'Sales Records',
        description: 'Daily transactions and receipts',
        icon: Icons.receipt_long_rounded,
        accent: _orange,
        onTap: () => setState(() => _section = 1),
      ),
      _dashboardTile(
        title: 'Creditors',
        description: 'Accounts, balances and repayments',
        icon: Icons.account_balance_wallet_rounded,
        accent: _blue,
        onTap: _openCreditors,
      ),
      _dashboardTile(
        title: 'Stock Receiving',
        description: 'Record incoming branch deliveries',
        icon: Icons.move_to_inbox_rounded,
        accent: _blue,
        onTap: _openStockReceiving,
      ),
      _dashboardTile(
        title: 'Inventory',
        description: 'Products and branch stock',
        icon: Icons.inventory_2_rounded,
        accent: _orange,
        onTap: _openInventory,
      ),
      _dashboardTile(
        title: 'Staff',
        description: 'Branch team and access',
        icon: Icons.groups_rounded,
        accent: _blue,
        onTap: _openStaff,
      ),
      _dashboardTile(
        title: 'DAILY CASH ACCOUNTS',
        description: 'Teller cashboxes and credit sales',
        icon: Icons.account_balance_wallet_outlined,
        accent: _orange,
        onTap: () => _pushScreen(
          DailyCashAccountsScreen(
            token: widget.token,
            branchId: widget.branchId,
            allowBranchSelection: false,
          ),
        ),
      ),
      _dashboardTile(
        title: 'Other Branch Stock',
        description: 'View stock in other branches (read-only)',
        icon: Icons.visibility_outlined,
        accent: _orange,
        onTap: _openOtherBranchStock,
      ),
      _dashboardTile(
        title: 'Settings',
        description: 'Password and printer setup',
        icon: Icons.settings_outlined,
        accent: _blue,
        onTap: _openSettings,
      ),
    ];

    return ColoredBox(
      color: context.appColors.surfaceAlt,
      child: RefreshIndicator(
        onRefresh: () async => _refreshSummary(),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 900
                ? 4
                : constraints.maxWidth >= 580
                ? 3
                : 2;
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(18),
              children: [
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: const [Color(0xFF155EEF), Color(0xFF0C348D)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'DewLitePOS  •  BRANCH MANAGER',
                        style: const TextStyle(
                          color: Color(0xFFEAF0FF),
                          fontSize: 11,
                          letterSpacing: 1.4,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        widget.branchName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 25,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        'Your branch at a glance',
                        style: const TextStyle(color: Color(0xFFEAF0FF)),
                      ),
                      const SizedBox(height: 15),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          ActionChip(
                            avatar: Icon(
                              Icons.point_of_sale,
                              size: 17,
                              color: _blue,
                            ),
                            label: const Text('New sale'),
                            onPressed: _openPos,
                          ),
                          ActionChip(
                            avatar: const Icon(
                              Icons.receipt_long,
                              size: 17,
                              color: _orange,
                            ),
                            label: const Text('View sales'),
                            onPressed: () => setState(() => _section = 1),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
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
                const SizedBox(height: 24),
                Text(
                  'Today’s performance',
                  style: TextStyle(
                    color: _ink,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                BranchManagerDailyFigures(
                  key: ValueKey('${widget.branchId}-$_summaryVersion'),
                  token: widget.token,
                  branchId: widget.branchId,
                  onSalesTap: () => setState(() => _section = 1),
                ),
                const SizedBox(height: 24),
                Text(
                  'Workspace',
                  style: TextStyle(
                    color: _ink,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Everything you need to run your branch',
                  style: TextStyle(color: context.appColors.muted),
                ),
                const SizedBox(height: 14),
                GridView.count(
                  crossAxisCount: columns,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  mainAxisExtent: 205,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  children: modules,
                ),
                const SizedBox(height: 24),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _staffSection() {
    return RefreshIndicator(
      onRefresh: _loadStaff,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Branch Staff',
                  style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
                ),
              ),
              FilledButton.icon(
                onPressed: _staffBusy ? null : _createStaff,
                icon: const Icon(Icons.person_add),
                label: const Text('Add Staff'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text('Branch: ${widget.branchName}'),
          const SizedBox(height: 16),

          if (_staffLoading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(),
              ),
            ),

          if (_staffError != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Text(
                      _staffError!,
                      style: TextStyle(color: context.appColors.danger),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _loadStaff,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),

          if (!_staffLoading && _staffError == null && _staff.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Text('No staff records returned for this branch.'),
              ),
            ),

          if (!_staffLoading)
            ..._staff.map((staff) {
              final username = staff['username']?.toString() ?? 'Staff member';

              final role = staff['role']?.toString() ?? 'Staff';

              final active = staff['is_active'] != false;

              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: const CircleAvatar(child: Icon(Icons.person)),
                  title: Text(username),
                  subtitle: Text('$role • ${active ? 'Active' : 'Inactive'}'),
                  trailing: PopupMenuButton<String>(
                    enabled: !_staffBusy,
                    onSelected: (action) {
                      if (action == 'reset') {
                        _resetStaffPassword(staff);
                      } else if (action == 'status') {
                        _changeStaffStatus(staff);
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'reset',
                        child: Text('Reset password'),
                      ),
                      PopupMenuItem(
                        value: 'status',
                        child: Text(active ? 'Deactivate' : 'Reactivate'),
                      ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _currentSection() {
    switch (_section) {
      case 1:
        return BranchManagerSalesHistoryScreen(
          token: widget.token,
          branchId: widget.branchId,
        );
      case 2:
        return _staffSection();
      case 5:
        return Column(
          children: [
            Card(
              margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: ListTile(
                leading: const Icon(Icons.receipt_long_outlined),
                title: const Text('Receipt configuration'),
                subtitle: const Text('Edit branch receipt header and footer'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _pushScreen(
                  ReceiptConfigurationScreen(
                    token: widget.token,
                    branchId: widget.branchId,
                  ),
                ),
              ),
            ),
            Expanded(child: AccountSettingsScreen(token: widget.token)),
          ],
        );
      case 6:
        return DailyCashAccountsScreen(
          token: widget.token,
          branchId: widget.branchId,
          allowBranchSelection: false,
        );
      default:
        return _dashboardHome();
    }
  }

  String get _sectionTitle {
    switch (_section) {
      case 1:
        return 'Daily Sales Records';
      case 2:
        return 'Staff Management';
      case 5:
        return 'Settings';
      case 6:
        return 'DAILY CASH ACCOUNTS';
      default:
        return 'DewLitePOS';
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _handleBack();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_sectionTitle),
          actions: [
            IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh),
              onPressed: () {
                if (_section == 2) {
                  _loadStaff();
                } else {
                  _refreshSummary();
                }
              },
            ),
            IconButton(
              tooltip: 'Log out',
              icon: const Icon(Icons.logout),
              onPressed: _signOut,
            ),
          ],
        ),
        body: _currentSection(),
      ),
    );
  }
}

class _BranchStaffDialog extends StatefulWidget {
  const _BranchStaffDialog();

  @override
  State<_BranchStaffDialog> createState() => _BranchStaffDialogState();
}

class _BranchStaffDialogState extends State<_BranchStaffDialog> {
  final _formKey = GlobalKey<FormState>();

  final _username = TextEditingController();
  final _firstName = TextEditingController();
  final _lastName = TextEditingController();
  final _email = TextEditingController();

  String _role = 'teller';

  @override
  void dispose() {
    _username.dispose();
    _firstName.dispose();
    _lastName.dispose();
    _email.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;

    Navigator.of(context).pop(<String, String>{
      'username': _username.text.trim(),
      'first_name': _firstName.text.trim(),
      'last_name': _lastName.text.trim(),
      'email': _email.text.trim(),
      'role': _role,
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create Branch Staff'),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _username,
                  decoration: const InputDecoration(
                    labelText: 'Username',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Username is required.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _firstName,
                  decoration: const InputDecoration(
                    labelText: 'First name',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _lastName,
                  decoration: const InputDecoration(
                    labelText: 'Last name',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Email (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _role,
                  decoration: const InputDecoration(
                    labelText: 'Role',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'teller', child: Text('Teller')),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => _role = value);
                    }
                  },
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
        FilledButton(onPressed: _submit, child: const Text('Create Staff')),
      ],
    );
  }
}
