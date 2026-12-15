import 'dart:async';

import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/cash_book_api.dart';
import '../services/daily_repayments_api.dart';
import '../services/local_auth_service.dart';
import '../services/offline_store.dart';
import '../services/app_error_handler.dart';
import '../services/platform_admin_api.dart';
import '../services/transaction_sync_service.dart';
import '../utils/clickcircuit_formatters.dart';
import 'branch_licensing_screen.dart';
import 'branch_manager_pos_screen.dart';
import 'branch_stock_receiving_screen.dart';
import 'business_reports_screen.dart';
import 'cash_book_screen.dart';
import 'cash_out_screen.dart';
import 'creditors_screen.dart';
import 'daily_cash_accounts_screen.dart';
import 'stock_transfers_screen.dart';
import 'login_screen.dart';
import 'owner_branch_transfers_screen.dart';
import 'printer_settings_screen.dart';
import 'appearance_selector.dart';
import 'product_management_screen.dart';
import 'sales_records_screen.dart';

class ShopOwnerDashboard extends StatefulWidget {
  final String initialToken;

  const ShopOwnerDashboard({super.key, required this.initialToken});

  @override
  State<ShopOwnerDashboard> createState() => _ShopOwnerDashboardState();
}

class _ShopOwnerDashboardState extends State<ShopOwnerDashboard> {
  Color get primaryBlue => context.appColors.primary;
  Color get darkText => context.appColors.ink;

  late final String _token;

  bool _loading = true;
  bool _branchLoading = false;
  bool _creatingBranch = false;
  bool _updatingBranch = false;

  String? _error;
  String? _branchError;
  String _username = '';

  List<Map<String, dynamic>> _shops = [];
  List<Map<String, dynamic>> _branches = [];
  List<Map<String, dynamic>> _staff = [];
  bool _staffLoading = false;
  bool _staffActionBusy = false;
  bool _todaySalesLoading = true;
  Map<String, dynamic>? _todaySales;
  Map<String, dynamic>? _todayRepayments;
  String? _repaymentsError;
  String? _todaySalesError;
  String? _cashCountBranchId;
  int _cashCountRequest = 0;
  Map<String, dynamic>? _cashCountPosition;
  bool _cashCountLoading = true;
  bool _cashCountFailed = false;
  String _syncInterval = 'instant';
  bool _syncSettingsSaving = false;
  bool _syncNowBusy = false;
  bool _operatingHoursSaving = false;
  bool _closureActionBusy = false;
  bool _shopResetBusy = false;
  String? _shopResetRequestId;
  int _pendingSyncCount = 0;
  bool _operatingHoursEnabled = false;
  String _openingTime = '08:00';
  String _closingTime = '18:00';
  String _businessTimezone = 'UTC';
  Set<int> _operatingDays = {0, 1, 2, 3, 4};
  Map<String, dynamic>? _closureRequest;
  final TextEditingController _closureReasonController =
      TextEditingController();
  Timer? _financialRefreshTimer;
  bool _financialRefreshInProgress = false;

  Map<String, dynamic>? _mainShop;

  // 0 = dashboard landing page; other values open dedicated sections.
  int _selectedSection = 0;

  @override
  void initState() {
    super.initState();
    _token = widget.initialToken;
    _loadDashboard();
    _loadClosureRequest();
    _financialRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        _loadTodaySales();
      }
    });
  }

  @override
  void dispose() {
    _financialRefreshTimer?.cancel();
    _closureReasonController.dispose();
    super.dispose();
  }

  Future<void> _loadDashboard() async {
    if (!mounted) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final result = await PlatformAdminApi.getShopOwnerDashboard(
        token: _token,
      );
      await OfflineStore.saveSnapshot('owner-dashboard', result);

      final rawShops = result['shops'];

      if (rawShops is! List) {
        throw Exception('The server returned an unexpected shops format.');
      }

      final shops = rawShops
          .whereType<Map>()
          .map((shop) => Map<String, dynamic>.from(shop))
          .toList();

      if (!mounted) return;

      setState(() {
        _username = result['username']?.toString() ?? '';
        _shops = shops;
        _loading = false;
      });

      _loadTodaySales();
      _loadTodayRepayments();
      _loadSyncSettings();
      await _loadBranches(refreshCashCount: false);
      await _loadPhysicalCashCount();
    } catch (e) {
      final cached = await OfflineStore.readSnapshot('owner-dashboard');
      final cachedShops = cached?['shops'];
      if (cached != null && cachedShops is List) {
        if (!mounted) return;
        setState(() {
          _username = cached['username']?.toString() ?? '';
          _shops = cachedShops
              .whereType<Map>()
              .map((shop) => Map<String, dynamic>.from(shop))
              .toList();
          _loading = false;
          _error = null;
        });
        await _loadBranches(refreshCashCount: false);
        await _loadPhysicalCashCount();
        return;
      }
      if (!mounted) return;

      setState(() {
        _error = ClickCircuitErrorHandler.message(e);
        _loading = false;
      });
    }
  }

  Future<void> _loadSyncSettings() async {
    try {
      final result = await PlatformAdminApi.getSyncSettings(token: _token);
      final interval = result['sync_interval']?.toString() ?? 'instant';
      if (!mounted) return;
      final days = result['operating_days'];
      setState(() {
        _syncInterval = interval;
        _operatingHoursEnabled = result['operating_hours_enabled'] == true;
        _openingTime = result['opening_time']?.toString() ?? '08:00';
        _closingTime = result['closing_time']?.toString() ?? '18:00';
        _businessTimezone = result['business_timezone']?.toString() ?? 'UTC';
        if (days is List) {
          _operatingDays = days
              .whereType<num>()
              .map((day) => day.toInt())
              .where((day) => day >= 0 && day <= 6)
              .toSet();
        }
      });
      await TransactionSyncService.configure(token: _token, interval: interval);
      _refreshPendingSyncCount();
    } catch (_) {
      final interval = await TransactionSyncService.readPolicy() ?? 'instant';
      if (!mounted) return;
      setState(() => _syncInterval = interval);
      await TransactionSyncService.configure(token: _token, interval: interval);
      _refreshPendingSyncCount();
    }
  }

  Future<void> _chooseOperatingTime({required bool opening}) async {
    final parts = (opening ? _openingTime : _closingTime).split(':');
    final initial = TimeOfDay(
      hour: int.tryParse(parts.first) ?? (opening ? 8 : 18),
      minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
    );
    final selected = await showTimePicker(
      context: context,
      initialTime: initial,
    );
    if (selected == null || !mounted) return;
    final value =
        '${selected.hour.toString().padLeft(2, '0')}:'
        '${selected.minute.toString().padLeft(2, '0')}';
    setState(() {
      if (opening) {
        _openingTime = value;
      } else {
        _closingTime = value;
      }
    });
  }

  Future<void> _saveOperatingHours() async {
    setState(() => _operatingHoursSaving = true);
    try {
      final result = await PlatformAdminApi.updateOperatingHours(
        token: _token,
        enabled: _operatingHoursEnabled,
        openingTime: _openingTime,
        closingTime: _closingTime,
        operatingDays: _operatingDays.toList()..sort(),
        businessTimezone: _businessTimezone.trim(),
      );
      if (!mounted) return;
      setState(() {
        _operatingHoursEnabled = result['operating_hours_enabled'] == true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Operating hours saved for all branches.'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
      );
    } finally {
      if (mounted) setState(() => _operatingHoursSaving = false);
    }
  }

  Future<void> _loadClosureRequest() async {
    try {
      final result = await PlatformAdminApi.getOwnerClosureRequest(
        token: _token,
      );
      final request = result['request'];
      if (!mounted) return;
      setState(() {
        _closureRequest = request is Map
            ? Map<String, dynamic>.from(request)
            : null;
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
      );
    }
  }

  Future<void> _submitClosureRequest() async {
    final reason = _closureReasonController.text.trim();
    if (reason.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a reason for closing the shop.')),
      );
      return;
    }
    setState(() => _closureActionBusy = true);
    try {
      final result = await PlatformAdminApi.createOwnerClosureRequest(
        token: _token,
        reason: reason,
      );
      if (!mounted) return;
      setState(() => _closureRequest = result);
      _closureReasonController.clear();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
      );
    } finally {
      if (mounted) setState(() => _closureActionBusy = false);
    }
  }

  Future<void> _cancelClosureRequest() async {
    setState(() => _closureActionBusy = true);
    try {
      final result = await PlatformAdminApi.cancelOwnerClosureRequest(
        token: _token,
      );
      if (!mounted) return;
      setState(() => _closureRequest = result);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
      );
    } finally {
      if (mounted) setState(() => _closureActionBusy = false);
    }
  }

  Future<void> _confirmShopReset() async {
    final shop = _shops.isNotEmpty ? _shops.first : null;
    final shopCode = shop?['code']?.toString();
    if (shopCode == null || shopCode.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('The registered shop could not be found.'),
        ),
      );
      return;
    }

    final passwordController = TextEditingController();
    final confirmationController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset shop data?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This permanently deletes shop users, products, stock, '
                'sales, creditor transactions, cashbook records, transfers, '
                'and other operational data. The shop registration, branches, '
                'owner account, and reset audit record will be preserved.',
              ),
              const SizedBox(height: 14),
              TextField(
                controller: passwordController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Confirm your password',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: confirmationController,
                decoration: InputDecoration(
                  labelText: 'Type RESET $shopCode to confirm',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            child: const Text('Reset shop'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      passwordController.dispose();
      confirmationController.dispose();
      return;
    }

    setState(() => _shopResetBusy = true);
    try {
      final requestId = _shopResetRequestId ??=
          TransactionSyncService.newEventId();
      await PlatformAdminApi.resetShopOperationalData(
        token: _token,
        currentPassword: passwordController.text,
        confirmation: confirmationController.text,
        requestId: requestId,
      );
      _shopResetRequestId = null;
      if (!mounted) return;
      setState(() {
        _staff = [];
        _staffLoading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Shop operational data was reset successfully.'),
        ),
      );
      await _loadDashboard();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
      );
    } finally {
      passwordController.dispose();
      confirmationController.dispose();
      if (mounted) setState(() => _shopResetBusy = false);
    }
  }

  Future<void> _refreshPendingSyncCount() async {
    final count = await TransactionSyncService.pendingCount();
    if (mounted) setState(() => _pendingSyncCount = count);
  }

  Future<void> _syncOwnerNow() async {
    if (_syncInterval != 'manual' || _syncNowBusy) return;
    setState(() => _syncNowBusy = true);
    await TransactionSyncService.syncPending();
    await _refreshPendingSyncCount();
    if (!mounted) return;
    setState(() => _syncNowBusy = false);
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

  Future<void> _saveSyncInterval(String interval) async {
    setState(() => _syncSettingsSaving = true);
    try {
      final result = await PlatformAdminApi.updateSyncSettings(
        token: _token,
        interval: interval,
      );
      final saved = result['sync_interval']?.toString() ?? interval;
      if (!mounted) return;
      setState(() => _syncInterval = saved);
      await TransactionSyncService.configure(token: _token, interval: saved);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Sync schedule set to ${TransactionSyncService.intervalLabels[saved]}.',
          ),
        ),
      );
    } catch (error) {
      final message = error.toString().toLowerCase();
      final networkUnavailable =
          message.contains('socketexception') ||
          message.contains('clientexception') ||
          message.contains('connection refused') ||
          message.contains('failed host lookup') ||
          message.contains('timeoutexception') ||
          message.contains('network is unreachable');
      if (networkUnavailable) {
        await OfflineStore.saveSnapshot('sync_interval', {'value': interval});
        await TransactionSyncService.enqueue(
          eventType: 'sync_settings',
          actorUsername: await LocalAuthService.activeUsername() ?? '',
          payload: {'sync_interval': interval},
        );
        if (!mounted) return;
        setState(() => _syncInterval = interval);
        await TransactionSyncService.configure(
          token: _token,
          interval: interval,
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Saved on this device. The shop setting will update when online.',
            ),
          ),
        );
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
        );
      }
    } finally {
      if (mounted) setState(() => _syncSettingsSaving = false);
    }
  }

  Future<void> _loadTodayRepayments() async {
    try {
      final data = await DailyRepaymentsApi.getSummary(
        token: _token,
        branchId: '',
      );
      if (!mounted) return;
      setState(() {
        _todayRepayments = data;
        _repaymentsError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _todayRepayments = null;
        _repaymentsError = ClickCircuitErrorHandler.message(error);
      });
    }
  }

  Future<Map<String, dynamic>?> _chooseOperationalBranch() async {
    if (_branches.isEmpty) await _loadBranches();
    if (!mounted) return null;
    final active = _branches
        .where(
          (b) =>
              b['status']?.toString().toLowerCase() == 'active' &&
              (b['id']?.toString() ?? '').isNotEmpty,
        )
        .toList();
    if (active.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No active branch available.')),
      );
      return null;
    }
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Select operating branch'),
        children: active
            .map(
              (branch) => SimpleDialogOption(
                onPressed: () => Navigator.pop(dialogContext, branch),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(branch['name']?.toString() ?? 'Branch'),
                ),
              ),
            )
            .toList(),
      ),
    );
  }

  Future<void> _openOwnerPos() async {
    final branch = await _chooseOperationalBranch();
    if (branch == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BranchManagerPosScreen(
          token: _token,
          branchId: branch['id'].toString(),
          branchName: branch['name']?.toString() ?? 'Branch',
        ),
      ),
    );
    if (mounted) {
      _loadTodaySales();
      _loadTodayRepayments();
    }
  }

  Future<void> _openOwnerStockReceiving() async {
    final branch = await _chooseOperationalBranch();
    if (branch == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BranchStockReceivingScreen(
          token: _token,
          username: _username,
          branchId: branch['id'].toString(),
          branchName: branch['name']?.toString() ?? 'Branch',
        ),
      ),
    );
    if (mounted) _loadTodaySales();
  }

  Future<void> _openOwnerCashOut() async {
    final branch = await _chooseOperationalBranch();
    if (branch == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            CashOutScreen(token: _token, branchId: branch['id'].toString()),
      ),
    );
    if (mounted) _loadTodaySales();
  }

  Future<void> _openOwnerCashBook() async {
    final branch = await _chooseOperationalBranch();
    if (branch == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CashBookScreen(
          token: _token,
          username: _username,
          branchId: branch['id'].toString(),
          branchName: branch['name']?.toString() ?? 'Branch',
        ),
      ),
    );
    if (mounted) {
      _loadTodaySales();
      _loadPhysicalCashCount();
    }
  }

  List<Map<String, dynamic>> get _activeBranches => _branches
      .where(
        (b) =>
            b['status']?.toString().toLowerCase() == 'active' &&
            (b['id']?.toString() ?? '').isNotEmpty,
      )
      .toList();

  // Keeps the selection within the active branches, in the same state update
  // as the branch list. Returns true when a different branch must be loaded.
  bool _reconcileCashCountBranch() {
    final active = _activeBranches;
    if (active.any((b) => b['id'].toString() == _cashCountBranchId)) {
      return false;
    }
    _cashCountRequest++;
    _cashCountBranchId = active.isEmpty ? null : active.first['id'].toString();
    _cashCountPosition = null;
    _cashCountFailed = false;
    _cashCountLoading = _cashCountBranchId != null;
    return _cashCountBranchId != null;
  }

  // Reads the recorded count for exactly one branch; counts are never combined.
  Future<void> _loadPhysicalCashCount({String? branchId}) async {
    final active = _activeBranches;
    var selected = branchId ?? _cashCountBranchId;
    if (!active.any((b) => b['id'].toString() == selected)) {
      selected = active.isEmpty ? null : active.first['id'].toString();
    }
    if (!mounted) return;
    final request = ++_cashCountRequest;
    setState(() {
      _cashCountBranchId = selected;
      _cashCountPosition = null;
      _cashCountFailed = false;
      _cashCountLoading = selected != null;
    });
    if (selected == null) return;
    try {
      final data = await CashBookApi.getBranch(
        token: _token,
        branchId: selected,
      );
      if (!mounted || request != _cashCountRequest) return;
      final rows = data['cash_available_branches'];
      final matches = rows is List
          ? rows.whereType<Map>().where(
              (row) => row['branch_id'] == null
                  ? true
                  : row['branch_id'].toString() == selected,
            )
          : const <Map>[];
      setState(() {
        _cashCountPosition = matches.length == 1
            ? Map<String, dynamic>.from(matches.first)
            : null;
        _cashCountFailed = matches.length != 1;
        _cashCountLoading = false;
      });
    } catch (_) {
      if (!mounted || request != _cashCountRequest) return;
      setState(() {
        _cashCountFailed = true;
        _cashCountLoading = false;
      });
    }
  }

  String _cashCountValue() {
    if (_cashCountLoading) return 'Loading';
    final position = _cashCountPosition;
    if (_cashCountFailed || position == null) return 'Unavailable';
    switch (position['status']) {
      case 'tracked':
        final counted = double.tryParse(
          position['counted_cash']?.toString() ?? '',
        );
        return counted == null || !counted.isFinite
            ? 'Unavailable'
            : ClickCircuitFormatters.money(counted);
      case 'not_counted':
        return 'No count recorded';
      default:
        return 'Unavailable';
    }
  }

  String? _cashCountTimestamp() {
    final position = _cashCountPosition;
    if (position == null || position['status'] != 'tracked') return null;
    final raw =
        position['last_cash_count_at'] ??
        position['last_cash_count_server_accepted_at'];
    final parsed = DateTime.tryParse(raw?.toString() ?? '')?.toLocal();
    if (parsed == null) return null;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(parsed.day)}/${two(parsed.month)}/${parsed.year} '
        '${two(parsed.hour)}:${two(parsed.minute)}';
  }

  Widget _buildPhysicalCashCount() {
    final active = _activeBranches;
    final timestamp = _cashCountTimestamp();
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: context.appColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: context.appColors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.savings_outlined, color: primaryBlue, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Physical Cash Count',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: darkText,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Last recorded count from Cash Book',
              style: TextStyle(fontSize: 11, color: context.appColors.muted),
            ),
            if (active.length > 1)
              DropdownButton<String>(
                isExpanded: true,
                value: _cashCountBranchId,
                items: [
                  for (final branch in active)
                    DropdownMenuItem(
                      value: branch['id'].toString(),
                      child: Text(
                        branch['name']?.toString() ?? 'Branch',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (id) {
                  if (id != null) _loadPhysicalCashCount(branchId: id);
                },
              )
            else if (active.length == 1)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  active.first['name']?.toString() ?? 'Branch',
                  style: TextStyle(fontSize: 12, color: darkText),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              _cashCountValue(),
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: darkText,
              ),
            ),
            if (timestamp != null) ...[
              const SizedBox(height: 3),
              Text(
                'Counted $timestamp',
                style: TextStyle(fontSize: 11, color: context.appColors.muted),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _loadTodaySales() async {
    if (_financialRefreshInProgress) return;
    _financialRefreshInProgress = true;
    try {
      final result = await PlatformAdminApi.getDailySalesSummary(token: _token);
      await OfflineStore.saveSnapshot('owner-daily-sales', result);
      if (!mounted) return;
      setState(() {
        _todaySales = result;
        _todaySalesError = null;
        _todaySalesLoading = false;
      });
    } catch (error) {
      final cached = await OfflineStore.readSnapshot('owner-daily-sales');
      final today = DateTime.now();
      final todayKey =
          '${today.year.toString().padLeft(4, '0')}-'
          '${today.month.toString().padLeft(2, '0')}-'
          '${today.day.toString().padLeft(2, '0')}';
      if (cached != null && cached['date']?.toString() == todayKey) {
        if (!mounted) return;
        setState(() {
          _todaySales = cached;
          _todaySalesError = 'Showing saved daily totals';
          _todaySalesLoading = false;
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        _todaySales = null;
        _todaySalesError = ClickCircuitErrorHandler.message(error);
        _todaySalesLoading = false;
      });
    } finally {
      _financialRefreshInProgress = false;
    }
  }

  Future<void> _loadBranches({bool refreshCashCount = true}) async {
    if (!mounted) return;

    setState(() {
      _branchLoading = true;
      _branchError = null;
    });

    try {
      final result = await PlatformAdminApi.getOwnerBranches(token: _token);
      await OfflineStore.saveSnapshot('owner-branches', result);

      final rawBranches = result['branches'];

      if (rawBranches is! List) {
        throw Exception('The server returned an unexpected branches format.');
      }

      final branches = rawBranches
          .whereType<Map>()
          .map((branch) => Map<String, dynamic>.from(branch))
          .toList();

      final rawShop = result['shop'];

      if (!mounted) return;

      var cashCountNeedsLoad = false;
      setState(() {
        _mainShop = rawShop is Map ? Map<String, dynamic>.from(rawShop) : null;
        _branches = branches;
        _branchLoading = false;
        cashCountNeedsLoad = _reconcileCashCountBranch();
      });
      if (cashCountNeedsLoad && refreshCashCount) _loadPhysicalCashCount();
    } catch (e) {
      final cached = await OfflineStore.readSnapshot('owner-branches');
      final cachedBranches = cached?['branches'];
      if (cached != null && cachedBranches is List) {
        if (!mounted) return;
        var cashCountNeedsLoad = false;
        setState(() {
          _mainShop = cached['shop'] is Map
              ? Map<String, dynamic>.from(cached['shop'] as Map)
              : null;
          _branches = cachedBranches
              .whereType<Map>()
              .map((branch) => Map<String, dynamic>.from(branch))
              .toList();
          _branchLoading = false;
          _branchError = 'Showing saved branch information';
          cashCountNeedsLoad = _reconcileCashCountBranch();
        });
        if (cashCountNeedsLoad && refreshCashCount) _loadPhysicalCashCount();
        return;
      }
      if (!mounted) return;

      setState(() {
        _branchError = ClickCircuitErrorHandler.message(e);
        _branchLoading = false;
      });
    }
  }

  Future<void> _openBranchTransfers() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OwnerBranchTransfersScreen(initialToken: _token),
      ),
    );
    if (mounted) _loadTodaySales();
  }

  Future<void> _openProducts() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ProductManagementScreen(initialToken: _token, username: _username),
      ),
    );
    if (mounted) _loadTodaySales();
  }

  Future<void> _openCreditors() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CreditorsScreen(
          initialToken: _token,
          canManageAccounts: true,
          cacheKey: 'creditors:owner',
        ),
      ),
    );
    if (mounted) _loadTodaySales();
  }

  Color _statusColor(String status) {
    switch (status.toLowerCase()) {
      case 'active':
        return context.appColors.success;
      case 'suspended':
        return context.appColors.warning;
      case 'closed':
        return context.appColors.danger;
      default:
        return context.appColors.muted;
    }
  }

  Widget _statusBadge(String status) {
    final color = _statusColor(status);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.bold,
          fontSize: 10,
        ),
      ),
    );
  }

  Widget _buildShopCard(Map<String, dynamic> shop) {
    final name = shop['name']?.toString() ?? 'Unnamed shop';
    final code = shop['code']?.toString() ?? 'N/A';
    final status = shop['status']?.toString() ?? 'unknown';
    final phone = shop['phone']?.toString() ?? '';
    final email = shop['email']?.toString() ?? '';
    final address = shop['address']?.toString() ?? '';

    return Card(
      elevation: 0,
      color: context.appColors.surface,
      margin: const EdgeInsets.only(bottom: 14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.appColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: context.appColors.blueTint,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.storefront_rounded,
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
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: darkText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Code: $code',
                        style: TextStyle(
                          color: context.appColors.muted,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _statusBadge(status),
              ],
            ),
            if (phone.isNotEmpty || email.isNotEmpty || address.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Divider(height: 1),
              const SizedBox(height: 12),
              if (phone.isNotEmpty) _detailRow(Icons.phone_outlined, phone),
              if (email.isNotEmpty) _detailRow(Icons.email_outlined, email),
              if (address.isNotEmpty)
                _detailRow(Icons.location_on_outlined, address),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBranchCard(Map<String, dynamic> branch) {
    final name = branch['name']?.toString() ?? 'Unnamed branch';
    final code = branch['code']?.toString() ?? 'N/A';
    final status = branch['status']?.toString() ?? 'unknown';
    final phone = branch['phone']?.toString() ?? '';
    final email = branch['email']?.toString() ?? '';
    final address = branch['address']?.toString() ?? '';

    return Card(
      elevation: 0,
      color: context.appColors.surface,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.appColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: context.appColors.amberTint,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.store_rounded,
                    color: Color(0xFFFF8A00),
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: darkText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Code: $code',
                        style: TextStyle(
                          color: context.appColors.muted,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                if (status.toLowerCase() != 'closed')
                  IconButton(
                    tooltip: 'Edit branch',
                    onPressed: _updatingBranch
                        ? null
                        : () => _showEditBranchDialog(branch),
                    icon: Icon(Icons.edit_outlined, color: primaryBlue),
                  ),
                _statusBadge(status),
                const SizedBox(width: 4),
                PopupMenuButton<String>(
                  tooltip: 'Branch actions',
                  enabled: !_updatingBranch,
                  onSelected: (action) {
                    if (action == 'delete') {
                      _confirmDeleteBranch(branch);
                    } else if (action == 'suspend') {
                      _setBranchStatus(branch, 'suspended');
                    } else if (action == 'reactivate') {
                      _setBranchStatus(branch, 'active');
                    } else if (action == 'close') {
                      _setBranchStatus(branch, 'closed');
                    }
                  },
                  itemBuilder: (context) => [
                    if (status.toLowerCase() == 'active')
                      const PopupMenuItem(
                        value: 'suspend',
                        child: Text('Suspend branch'),
                      ),
                    if (status.toLowerCase() == 'suspended')
                      const PopupMenuItem(
                        value: 'reactivate',
                        child: Text('Reactivate branch'),
                      ),
                    if (status.toLowerCase() != 'closed')
                      const PopupMenuItem(
                        value: 'close',
                        child: Text('Close branch'),
                      ),
                    const PopupMenuDivider(),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(
                        'Permanently delete',
                        style: TextStyle(color: context.appColors.danger),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            if (phone.isNotEmpty || email.isNotEmpty || address.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Divider(height: 1),
              const SizedBox(height: 12),
              if (phone.isNotEmpty) _detailRow(Icons.phone_outlined, phone),
              if (email.isNotEmpty) _detailRow(Icons.email_outlined, email),
              if (address.isNotEmpty)
                _detailRow(Icons.location_on_outlined, address),
            ],
          ],
        ),
      ),
    );
  }

  Widget _detailRow(IconData icon, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: context.appColors.muted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              value,
              style: TextStyle(color: context.appColors.muted, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showAddBranchDialog() async {
    final formValues = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => const _AddBranchDialog(),
    );

    if (formValues == null || !mounted) return;

    await _createBranch(formValues);
  }

  bool _isBranchAllowanceError(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('branch_limit') ||
        message.contains('branch limit') ||
        message.contains('branch allowance') ||
        message.contains('maximum number of branches') ||
        message.contains('additional branch') ||
        message.contains('more branches') ||
        message.contains('limit reached') ||
        message.contains('upgrade your plan');
  }

  Future<void> _openBranchLicensing() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BranchLicensingScreen(token: _token),
      ),
    );
    if (mounted) await _loadBranches();
  }

  Future<void> _showBranchLimitDialog() async {
    // Refresh the allowance before showing it; never trust a stale local count
    // as the authority for creating branches.
    await _loadBranches();
    if (!mounted) return;
    final rawLimit =
        _mainShop?['branch_limit'] ??
        _mainShop?['max_branches'] ??
        _mainShop?['allowed_branches'];
    final limit = int.tryParse(rawLimit?.toString() ?? '') ?? 2;
    final count = _branches.length;
    final requestExpansion = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.store_mall_directory_outlined, color: context.appColors.primary),
            SizedBox(width: 10),
            Expanded(child: Text('Branch Limit Reached')),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Your current DewLitePOS branch allowance has been reached. '
                'To open another location, request additional branches from '
                'the Platform Administrator.',
                style: TextStyle(height: 1.45),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: context.appColors.blueTint,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Current branches: $count',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Approved allowance: $limit',
                      style: TextStyle(color: context.appColors.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Close'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(dialogContext, true),
            icon: const Icon(Icons.add_business_outlined, size: 18),
            label: const Text('Request More Branches'),
          ),
        ],
      ),
    );
    if (requestExpansion == true && mounted) {
      await _openBranchLicensing();
    }
  }

  Future<void> _createBranch(Map<String, String> values) async {
    setState(() {
      _creatingBranch = true;
      _branchError = null;
    });

    try {
      await PlatformAdminApi.createOwnerBranch(
        token: _token,
        code: values['code']!,
        name: values['name']!,
        phone: values['phone'] ?? '',
        email: values['email'] ?? '',
        address: values['address'] ?? '',
      );

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Branch created successfully.'),
          backgroundColor: Color(0xFF067647),
        ),
      );

      await _loadBranches();
    } catch (e) {
      if (!mounted) return;

      if (_isBranchAllowanceError(e)) {
        // Keep the backend rejection authoritative; do not display its raw
        // HTTP/JSON error in the branch list or a snackbar.
        setState(() => _branchError = null);
        await _showBranchLimitDialog();
      } else {
        final message = ClickCircuitErrorHandler.message(e);
        setState(() => _branchError = message);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not create branch: $message'),
            backgroundColor: Color(0xFFB42318),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _creatingBranch = false;
        });
      }
    }
  }

  Future<void> _showEditBranchDialog(Map<String, dynamic> branch) async {
    final formValues = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => _EditBranchDialog(branch: branch),
    );

    if (formValues == null || !mounted) return;

    await _updateBranch(branch['id']?.toString() ?? '', formValues);
  }

  Future<void> _updateBranch(
    String branchId,
    Map<String, String> values,
  ) async {
    if (branchId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Cannot edit this branch: its ID is missing.'),
          backgroundColor: Color(0xFFB42318),
        ),
      );
      return;
    }

    setState(() {
      _updatingBranch = true;
      _branchError = null;
    });

    try {
      await PlatformAdminApi.updateOwnerBranch(
        token: _token,
        branchId: branchId,
        code: values['code'],
        name: values['name'],
        phone: values['phone'],
        email: values['email'],
        address: values['address'],
      );

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Branch details updated successfully.'),
          backgroundColor: Color(0xFF067647),
        ),
      );

      await _loadBranches();
    } catch (e) {
      if (!mounted) return;

      final message = ClickCircuitErrorHandler.message(e);

      setState(() => _branchError = message);

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not update branch: $message'),
          backgroundColor: Color(0xFFB42318),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _updatingBranch = false);
      }
    }
  }

  Future<void> _confirmDeleteBranch(Map<String, dynamic> branch) async {
    final branchName = branch['name']?.toString() ?? 'this branch';

    // The dialog owns its controller. It disposes the controller only when
    // its own widget is removed, avoiding use-after-dispose during route
    // transition animations.
    final confirmedReason = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DeleteBranchDialog(branchName: branchName),
    );

    if (confirmedReason == null || !mounted) return;

    final branchId = branch['id']?.toString() ?? '';
    if (branchId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Branch ID is missing; cannot delete.')),
      );
      return;
    }

    setState(() {
      _updatingBranch = true;
      _branchError = null;
    });

    try {
      final result = await PlatformAdminApi.deleteOwnerBranch(
        token: _token,
        branchId: branchId,
        reason: confirmedReason,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result['message']?.toString() ?? 'Branch deleted and archived.',
          ),
          backgroundColor: Color(0xFF067647),
        ),
      );
      await _loadBranches();
    } catch (e) {
      if (!mounted) return;
      final message = ClickCircuitErrorHandler.message(e);
      setState(() => _branchError = message);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not delete branch: $message'),
          backgroundColor: Color(0xFFB42318),
        ),
      );
    } finally {
      if (mounted) setState(() => _updatingBranch = false);
    }
  }

  Future<void> _setBranchStatus(
    Map<String, dynamic> branch,
    String status,
  ) async {
    final branchId = branch['id']?.toString() ?? '';
    if (branchId.isEmpty) return;

    setState(() {
      _updatingBranch = true;
      _branchError = null;
    });

    try {
      final result = await PlatformAdminApi.setOwnerBranchStatus(
        token: _token,
        branchId: branchId,
        status: status,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result['message']?.toString() ?? 'Branch status updated.',
          ),
          backgroundColor: Color(0xFF067647),
        ),
      );
      await _loadBranches();
    } catch (e) {
      if (!mounted) return;
      final message = ClickCircuitErrorHandler.message(e);
      setState(() => _branchError = message);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _updatingBranch = false);
    }
  }

  Widget _buildBranchesSection() {
    final mainShopName =
        _mainShop?['name']?.toString() ??
        (_shops.isNotEmpty
            ? _shops.first['name']?.toString() ?? 'Main shop'
            : 'Main shop');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'My Branches',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: darkText,
                    ),
                  ),
                  SizedBox(height: 6),
                  Text(
                    'Manage the locations belonging to your main shop.',
                    style: TextStyle(color: context.appColors.muted, fontSize: 13),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _creatingBranch ? null : _showAddBranchDialog,
              icon: const Icon(Icons.add, size: 19),
              label: const Text('Add'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Card(
          elevation: 0,
          color: context.appColors.blueTint,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Icon(
                  Icons.account_balance_outlined,
                  color: primaryBlue,
                  size: 25,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Main shop',
                        style: TextStyle(
                          fontSize: 12,
                          color: context.appColors.muted,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        mainShopName,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: darkText,
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '${_branches.length}',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 21,
                        color: primaryBlue,
                      ),
                    ),
                    Text(
                      'Branches',
                      style: TextStyle(color: context.appColors.muted, fontSize: 11),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (_branchLoading)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_branchError != null && _branches.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Column(
              children: [
                Text(
                  _branchError!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.appColors.danger),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _loadBranches,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry loading branches'),
                ),
              ],
            ),
          )
        else if (_branches.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Column(
              children: [
                Icon(Icons.store_outlined, size: 48, color: context.appColors.muted),
                SizedBox(height: 10),
                Text(
                  'No branches yet.',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: darkText,
                  ),
                ),
                SizedBox(height: 5),
                Text(
                  'Use Add to register your first branch.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.appColors.muted),
                ),
              ],
            ),
          )
        else ...[
          const SizedBox(height: 8),
          ..._branches.map(_buildBranchCard),
          if (_branchError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                'Refresh warning: $_branchError',
                style: TextStyle(color: context.appColors.danger),
              ),
            ),
        ],
        if (_creatingBranch)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Center(child: CircularProgressIndicator()),
          ),
      ],
    );
  }

  Future<void> _handleBackNavigation() async {
    if (_selectedSection != 0) {
      setState(() => _selectedSection = 0);
      return;
    }

    await _confirmSignOut();
  }

  Future<void> _confirmSignOut() async {
    final shouldSignOut = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Are you sure you want to leave the Shop Owner dashboard?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );

    if (shouldSignOut == true && mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const LoginScreen()),
        (route) => false,
      );
    }
  }

  Widget _buildFeatureCard({
    required IconData icon,
    required String title,
    required String description,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Card(
      elevation: 0,
      color: context.appColors.surface,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.appColors.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: color, size: 25),
              ),
              const SizedBox(height: 9),
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: darkText,
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.25,
                    color: context.appColors.muted,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.bottomRight,
                child: Icon(
                  Icons.arrow_forward_rounded,
                  size: 19,
                  color: primaryBlue,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _netProfitDisplay() {
    if (_todaySalesLoading) return 'Loading';
    final summary = _todaySales;
    if (summary == null) return 'Unavailable';
    final raw = summary['net_profit'];
    if (raw == null) return 'Incomplete';
    final amount = double.tryParse(raw.toString());
    if (amount == null || !amount.isFinite) return 'Unavailable';
    if (summary['profit_data_complete'] == false) return 'Incomplete';
    return ClickCircuitFormatters.money(amount);
  }

  String _netProfitExplanation() {
    if (_todaySalesLoading) return 'Loading financial figures';
    if (_todaySales == null) return 'Daily summary is unavailable';
    if (_todaySales!['net_profit'] == null ||
        _todaySales!['profit_data_complete'] == false) {
      return 'Product cost data is missing; check cost prices on sold items';
    }
    return 'Sales less cost of goods sold and expenses';
  }

  // The daily summary endpoint returns cash_sales_total and total_sales.
  // Credit sales are the remaining completed sales, not creditor repayments.
  // Work in cents to avoid floating-point subtraction errors in money totals.
  int? _salesAmountInCents(dynamic value) {
    final text = value?.toString().trim() ?? '';
    final match = RegExp(r'^(-?)(\d+)(?:\.(\d{1,2}))?$').firstMatch(text);
    if (match == null) return null;

    final units = int.tryParse(match.group(2)!);
    final decimals = int.tryParse((match.group(3) ?? '').padRight(2, '0'));
    if (units == null || decimals == null) return null;
    final cents = units * 100 + decimals;
    return match.group(1) == '-' ? -cents : cents;
  }

  String _cashSalesTodayDisplay() {
    final sales = _todaySales;
    if (_todaySalesLoading) return 'Loading';
    if (sales == null) return 'Unavailable';
    final cashCents = _salesAmountInCents(sales['cash_sales_total']);
    if (cashCents == null) return 'Unavailable';
    return ClickCircuitFormatters.money(cashCents / 100);
  }

  String _creditSalesTodayDisplay() {
    final sales = _todaySales;
    if (_todaySalesLoading) return 'Loading';
    if (sales == null) return 'Unavailable';
    final totalCents = _salesAmountInCents(sales['total_sales']);
    final cashCents = _salesAmountInCents(sales['cash_sales_total']);
    if (totalCents == null || cashCents == null) return 'Unavailable';
    return ClickCircuitFormatters.money((totalCents - cashCents) / 100);
  }

  String _businessValueDisplay([String field = 'business_value']) {
    if (_todaySalesLoading) return 'Loading';
    if (_todaySalesError == 'Showing saved daily totals') return 'Offline';
    if (_todaySales == null) return 'Unavailable';
    if (field != 'creditor_net_balance' &&
        _todaySales?['stock_cost_complete'] == false) {
      return 'Incomplete';
    }
    final cents = _salesAmountInCents(_todaySales?[field]);
    return cents == null
        ? 'Unavailable'
        : ClickCircuitFormatters.money(cents / 100);
  }

  Widget _buildTodayFinancialOverview() {
    final now = DateTime.now();
    final today =
        '${now.day.toString().padLeft(2, '0')}/'
        '${now.month.toString().padLeft(2, '0')}/${now.year}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                "Today's Financial Overview",
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                  color: darkText,
                ),
              ),
            ),
            Text(
              today,
              style: TextStyle(color: context.appColors.muted, fontSize: 12),
            ),
          ],
        ),
        const SizedBox(height: 5),
        Text(
          'Combined totals for all your shops and branches. Historical figures belong under Reports.',
          style: TextStyle(color: context.appColors.muted, fontSize: 12),
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 720 ? 4 : 2;
            const spacing = 12.0;
            final cardWidth =
                (constraints.maxWidth - (spacing * (columns - 1))) / columns;
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: [
                _buildFinancialMetric(
                  width: cardWidth,
                  icon: Icons.point_of_sale_rounded,
                  title: 'Cash sales today',
                  color: context.appColors.success,
                  value: _cashSalesTodayDisplay(),
                  footer: 'Cash checkout sales only',
                  onTap: () => setState(() => _selectedSection = 3),
                ),
                _buildFinancialMetric(
                  width: cardWidth,
                  icon: Icons.receipt_long_outlined,
                  title: 'Credit sales today',
                  color: context.appColors.warning,
                  value: _creditSalesTodayDisplay(),
                  footer: 'New credit sales; excludes repayments',
                  onTap: () => setState(() => _selectedSection = 3),
                ),
                _buildFinancialMetric(
                  width: cardWidth,
                  icon: Icons.account_balance_wallet_rounded,
                  title: 'Net creditor repayments today',
                  color: primaryBlue,
                  value: _todayRepayments == null
                      ? (_repaymentsError == null ? 'Loading' : 'Unavailable')
                      : ClickCircuitFormatters.money(
                          _todayRepayments?['net_repayments'] ??
                              _todayRepayments?['total_repayments'],
                        ),
                  footer: _repaymentsError == null
                      ? '${_todayRepayments?['payment_count'] ?? 0} payments · '
                            '${ClickCircuitFormatters.money(_todayRepayments?['total_reversals'] ?? 0)} reversed'
                      : 'Could not load repayments',
                ),
                _buildFinancialMetric(
                  width: cardWidth,
                  icon: Icons.receipt_long_rounded,
                  title: 'Expenses today',
                  color: context.appColors.warning,
                  value: _todaySalesLoading
                      ? 'Loading'
                      : _todaySales == null
                      ? 'Unavailable'
                      : ClickCircuitFormatters.money(
                          _todaySales?['expense_total'],
                        ),
                  footer: 'Reduces net profit',
                ),
                _buildFinancialMetric(
                  width: cardWidth,
                  icon: Icons.account_balance_wallet_outlined,
                  title: 'Drawings today',
                  color: context.appColors.danger,
                  value: _todaySalesLoading
                      ? 'Loading'
                      : _todaySales == null
                      ? 'Unavailable'
                      : ClickCircuitFormatters.money(
                          _todaySales?['drawing_total'],
                        ),
                  footer: 'Cash withdrawn, not an expense',
                ),
                _buildFinancialMetric(
                  width: cardWidth,
                  icon: Icons.trending_up,
                  title: 'Net profit today',
                  color: context.appColors.success,
                  value: _netProfitDisplay(),
                  footer: _netProfitExplanation(),
                ),
                _buildFinancialMetric(
                  width: cardWidth,
                  icon: Icons.inventory_2_outlined,
                  title: 'Stock value at cost',
                  color: primaryBlue,
                  value: _businessValueDisplay('stock_cost_value'),
                  footer: 'Current stock owned by this shop',
                ),
                _buildFinancialMetric(
                  width: cardWidth,
                  icon: Icons.people_outline,
                  title: 'Net customer balances',
                  color: primaryBlue,
                  value: _businessValueDisplay('creditor_net_balance'),
                  footer: 'Outstanding credit less customer overpayments',
                ),
                _buildFinancialMetric(
                  width: cardWidth,
                  icon: Icons.assessment_outlined,
                  title: 'Business Value',
                  color: context.appColors.success,
                  value: _businessValueDisplay(),
                  footer: _todaySales?['stock_cost_complete'] == false
                      ? 'Add missing stock cost prices'
                      : 'Stock at cost + net customer balances',
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        _buildPhysicalCashCount(),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 16, color: context.appColors.muted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _todaySalesError ??
                    'Gross sales exclude drawings. Expenses reduce net profit; drawings reduce cash only.',
                style: TextStyle(
                  fontSize: 11,
                  color: context.appColors.muted,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildFinancialMetric({
    required double width,
    required IconData icon,
    required String title,
    required Color color,
    String? value,
    String footer = 'Awaiting live data',
    VoidCallback? onTap,
  }) {
    return SizedBox(
      width: width,
      child: Card(
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: context.appColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: context.appColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: color, size: 22),
                const SizedBox(height: 12),
                Text(
                  value ?? '—',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: darkText,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: darkText,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  footer,
                  style: TextStyle(fontSize: 10, color: context.appColors.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDashboardLanding() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(20),
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: const [Color(0xFF155EEF), Color(0xFF1849A9)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'SHOP OWNER WORKSPACE',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Welcome${_username.isEmpty ? '' : ', $_username'}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 23,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Manage your shops, branches, inventory and team from one place.',
                style: TextStyle(color: Colors.white70, height: 1.4),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        _buildTodayFinancialOverview(),
        const SizedBox(height: 28),
        Text(
          'Manage your business',
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.bold,
            color: darkText,
          ),
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 900
                ? 3
                : constraints.maxWidth >= 560
                ? 2
                : 2;
            const gap = 12.0;
            final width =
                (constraints.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.point_of_sale_rounded,
                    title: 'Point of Sale',
                    description:
                        'Record cash and credit sales at a selected branch.',
                    color: primaryBlue,
                    onTap: _openOwnerPos,
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.receipt_long_outlined,
                    title: 'Sales Records',
                    description:
                        'View cash and credit sales, filter by item and date, and reverse a sale.',
                    color: const Color(0xFF0D9488),
                    onTap: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => SalesRecordsScreen(token: _token),
                        ),
                      );
                      if (mounted) {
                        _loadTodaySales();
                        _loadTodayRepayments();
                      }
                    },
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.account_balance_wallet_outlined,
                    title: 'DAILY CASH ACCOUNTS',
                    description:
                        'Review Teller cashboxes and credit sales by branch and date.',
                    color: context.appColors.primary,
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => DailyCashAccountsScreen(
                            token: _token,
                            allowBranchSelection: true,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.payments_outlined,
                    title: 'Expenses & Drawings',
                    description: 'Record cash expenses and owner drawings.',
                    color: context.appColors.warning,
                    onTap: _openOwnerCashOut,
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.storefront_outlined,
                    title: 'My Shops',
                    description: 'View your registered shop details.',
                    color: primaryBlue,
                    onTap: () => setState(() => _selectedSection = 1),
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.add_business_outlined,
                    title: 'Request More Branches',
                    description:
                        'View your branch allowance and request expansion.',
                    color: const Color(0xFF6941C6),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => BranchLicensingScreen(token: _token),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.account_tree_outlined,
                    title: 'Branch Management',
                    description: 'Create branches and update branch details.',
                    color: const Color(0xFF0D9488),
                    onTap: () => setState(() => _selectedSection = 2),
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.inventory_2_outlined,
                    title: 'Products & Stock',
                    description: 'Manage your product catalogue and inventory.',
                    color: const Color(0xFFD97706),
                    onTap: _openProducts,
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.swap_horiz_rounded,
                    title: 'STOCK TRANSFER',
                    description:
                        'Transfer stock between branches or issue stock to a creditor.',
                    color: const Color(0xFF7C3AED),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => StockTransfersScreen(token: _token),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.inventory_2_outlined,
                    title: 'Stock Receiving',
                    description: 'Receive new stock into a selected branch.',
                    color: context.appColors.success,
                    onTap: _openOwnerStockReceiving,
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.swap_horiz_rounded,
                    title: 'Branch Transfers',
                    description: 'Review and manage branch transfer requests.',
                    color: const Color(0xFF7C3AED),
                    onTap: _openBranchTransfers,
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.groups_outlined,
                    title: 'Staff Management',
                    description:
                        'Manage staff access and authorised staff removal.',
                    color: const Color(0xFF0891B2),
                    onTap: () {
                      setState(() => _selectedSection = 4);
                      _loadStaff();
                    },
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.bar_chart_rounded,
                    title: 'Reports',
                    description:
                        'Review sales, expenses and drawings from other days.',
                    color: context.appColors.muted,
                    onTap: () => setState(() => _selectedSection = 3),
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.account_balance_wallet_outlined,
                    title: 'Creditor Accounts',
                    description:
                        'View customer credit balances, limits and available credit.',
                    color: context.appColors.warning,
                    onTap: _openCreditors,
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.account_balance_wallet_outlined,
                    title: 'Cash Book',
                    description: 'Review and reconcile branch cash.',
                    color: primaryBlue,
                    onTap: _openOwnerCashBook,
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.category_outlined,
                    title: 'Cash-out categories',
                    description: 'Manage expense and drawing categories.',
                    color: context.appColors.muted,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CashOutScreen(
                          token: _token,
                          manageCategoriesOnly: true,
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: width,
                  height: 165,
                  child: _buildFeatureCard(
                    icon: Icons.settings_outlined,
                    title: 'Account & Settings',
                    description: 'Account security and sign-out options.',
                    color: context.appColors.muted,
                    onTap: () => setState(() => _selectedSection = 5),
                  ),
                ),
              ],
            );
          },
        ),
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(
            'Dashboard refresh failed: $_error',
            style: TextStyle(color: context.appColors.danger),
          ),
        ],
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Center(child: CircularProgressIndicator()),
          ),
      ],
    );
  }

  Future<void> _loadStaff() async {
    if (!mounted) return;
    setState(() => _staffLoading = true);
    try {
      final result = await PlatformAdminApi.getStaff(token: _token);
      final raw = result['results'] ?? result;
      final items = raw is List
          ? raw
                .whereType<Map>()
                .map((item) => Map<String, dynamic>.from(item))
                .toList()
          : <Map<String, dynamic>>[];
      if (!mounted) return;
      setState(() {
        _staff = items;
        _staffLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _staffLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Could not load staff: ${ClickCircuitErrorHandler.message(e)}',
          ),
        ),
      );
    }
  }

  Future<void> _showCreateStaffDialog() async {
    final activeBranches = _branches
        .where(
          (branch) =>
              branch['status']?.toString().toLowerCase() == 'active' &&
              (branch['id']?.toString() ?? '').isNotEmpty,
        )
        .toList();
    if (activeBranches.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Create an active branch before adding staff.'),
        ),
      );
      return;
    }
    final values = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => _CreateStaffDialog(branches: activeBranches),
    );
    if (values == null || !mounted) return;
    setState(() => _staffActionBusy = true);
    try {
      final result = await PlatformAdminApi.createStaff(
        token: _token,
        username: values['username']!,
        role: 'teller',
        branchId: values['branch_id']!,
        firstName: values['first_name']!,
        lastName: values['last_name']!,
        email: values['email']!,
      );
      if (!mounted) return;
      final temporaryPassword = result['temporary_password']?.toString() ?? '';
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Staff account created'),
          content: SelectableText(
            'Username: ${values['username']}\n'
            'Temporary password: ${temporaryPassword.isEmpty ? 'Not returned by server' : temporaryPassword}\n\n'
            'Give these credentials to the staff member securely. They must change the temporary password at first login.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Done'),
            ),
          ],
        ),
      );
      if (mounted) await _loadStaff();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Could not create staff: ${ClickCircuitErrorHandler.message(e)}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _staffActionBusy = false);
    }
  }

  Future<void> _resetStaffPassword(Map<String, dynamic> staff) async {
    final id = int.tryParse(staff['id']?.toString() ?? '');
    if (id == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset staff password?'),
        content: Text(
          'Generate a new temporary password for ${staff['username'] ?? 'this staff member'}? Their current login token will be revoked.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reset password'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final result = await PlatformAdminApi.resetStaffPassword(
        token: _token,
        userId: id,
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Temporary password'),
          content: SelectableText(
            result['temporary_password']?.toString() ??
                'The server did not return a temporary password.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Done'),
            ),
          ],
        ),
      );
      await _loadStaff();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ClickCircuitErrorHandler.message(e))),
        );
      }
    }
  }

  Future<void> _toggleStaffStatus(Map<String, dynamic> staff) async {
    final id = int.tryParse(staff['id']?.toString() ?? '');
    if (id == null) return;
    final currentlyActive = staff['is_active'] != false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          currentlyActive ? 'Deactivate staff?' : 'Reactivate staff?',
        ),
        content: Text(
          '${staff['username'] ?? 'This staff member'} will ${currentlyActive ? 'lose access to' : 'regain access to'} DewLitePOS.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(currentlyActive ? 'Deactivate' : 'Reactivate'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await PlatformAdminApi.setStaffStatus(
        token: _token,
        userId: id,
        isActive: !currentlyActive,
      );
      if (!mounted) return;
      setState(() {
        final index = _staff.indexWhere(
          (item) => item['id']?.toString() == id.toString(),
        );
        if (index >= 0) {
          _staff[index] = {..._staff[index], 'is_active': !currentlyActive};
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !currentlyActive
                ? 'Staff account reactivated.'
                : 'Staff account deactivated.',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ClickCircuitErrorHandler.message(e))),
        );
      }
    }
  }

  Future<void> _reassignStaffBranch(Map<String, dynamic> staff) async {
    final id = int.tryParse(staff['id']?.toString() ?? '');
    if (id == null) return;
    final branches = _branches
        .where(
          (branch) =>
              branch['status']?.toString().toLowerCase() == 'active' &&
              (branch['id']?.toString() ?? '').isNotEmpty,
        )
        .toList();
    if (branches.isEmpty) return;

    final destinationId = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Assign teller to branch'),
        children: branches
            .map(
              (branch) => SimpleDialogOption(
                onPressed: () =>
                    Navigator.pop(dialogContext, branch['id']?.toString()),
                child: Text(branch['name']?.toString() ?? 'Branch'),
              ),
            )
            .toList(),
      ),
    );
    if (destinationId == null || !mounted) return;

    setState(() => _staffActionBusy = true);
    try {
      await PlatformAdminApi.assignTellerBranch(
        token: _token,
        userId: id,
        branchId: destinationId,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Teller branch assignment updated.')),
      );
      await _loadStaff();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
        );
      }
    } finally {
      if (mounted) setState(() => _staffActionBusy = false);
    }
  }

  Future<void> _changeAccountUsername() async {
    final values = await showDialog<List<String>>(
      context: context,
      builder: (_) => const _ChangeUsernameDialog(),
    );
    if (values == null || !mounted) return;
    try {
      await PlatformAdminApi.changeUsername(
        token: _token,
        username: values[0],
        currentPassword: values[1],
      );
      await LocalAuthService.renameLocalUser(
        oldUsername: _username,
        newUsername: values[0],
      );
      if (!mounted) return;
      setState(() => _username = values[0]);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Username updated.')));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ClickCircuitErrorHandler.message(e))),
        );
      }
    }
  }

  Future<void> _changeAccountPassword() async {
    final values = await showDialog<List<String>>(
      context: context,
      builder: (_) => const _ChangeOwnerPasswordDialog(),
    );
    if (values == null || !mounted) return;
    try {
      await PlatformAdminApi.changePassword(
        token: _token,
        currentPassword: values[0],
        newPassword: values[1],
        confirmPassword: values[2],
      );
      await LocalAuthService.updateLocalPassword(
        username: _username,
        newPassword: values[1],
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Password changed'),
          content: const Text(
            'Your password was changed successfully. Please sign in again.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Continue to sign in'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const LoginScreen()),
        (route) => false,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ClickCircuitErrorHandler.message(e))),
        );
      }
    }
  }

  Widget _buildStaffSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Staff accounts',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: darkText,
                ),
              ),
            ),
            FilledButton.icon(
              onPressed: _staffActionBusy ? null : _showCreateStaffDialog,
              icon: const Icon(Icons.person_add_alt_1, size: 18),
              label: const Text('Add staff'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_staffLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator(),
            ),
          )
        else if (_staff.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(18),
              child: Text(
                'No active staff records were returned. Refresh this section to load staff accounts or add your first staff member.',
              ),
            ),
          )
        else
          ..._staff.map((staff) {
            final name =
                '${staff['first_name'] ?? ''} ${staff['last_name'] ?? ''}'
                    .trim();
            final active = staff['is_active'] != false;
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                leading: CircleAvatar(
                  child: Text(
                    (staff['username']?.toString().isNotEmpty == true
                            ? staff['username'].toString()[0]
                            : '?')
                        .toUpperCase(),
                  ),
                ),
                title: Text(
                  name.isEmpty
                      ? (staff['username']?.toString() ?? 'Staff')
                      : name,
                ),
                subtitle: Text(
                  '${staff['username'] ?? ''} • ${staff['role'] ?? 'staff'} • ${staff['branch_name'] ?? 'Unassigned branch'}',
                ),
                trailing: PopupMenuButton<String>(
                  onSelected: (action) {
                    if (action == 'reset') _resetStaffPassword(staff);
                    if (action == 'status') _toggleStaffStatus(staff);
                    if (action == 'branch') _reassignStaffBranch(staff);
                  },
                  itemBuilder: (context) => [
                    if (active && staff['role'] == 'teller')
                      const PopupMenuItem(
                        value: 'branch',
                        child: Text('Change branch'),
                      ),
                    if (active)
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
        const SizedBox(height: 8),
        Text(
          'Staff are deactivated rather than deleted so their activity and audit history can be retained.',
          style: TextStyle(color: context.appColors.muted, fontSize: 12),
        ),
      ],
    );
  }

  Widget _buildReportsSection() {
    return BusinessReportsScreen(token: _token);
  }

  Widget _buildSectionPage({required String title, required Widget child}) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.bold,
                  color: darkText,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        child,
      ],
    );
  }

  Widget _buildSelectedSection() {
    switch (_selectedSection) {
      case 1:
        return _buildSectionPage(
          title: 'My Shops',
          child: _shops.isEmpty
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Text(
                    'No shops have been assigned to you yet.',
                    textAlign: TextAlign.center,
                  ),
                )
              : Column(children: _shops.map(_buildShopCard).toList()),
        );
      case 2:
        return _buildSectionPage(
          title: 'Branch Management',
          child: _buildBranchesSection(),
        );
      case 3:
        // BusinessReportsScreen owns its scrolling ListView. Do not nest it
        // inside _buildSectionPage (another ListView): that gives its inner
        // viewport unbounded height and prevents the reports from rendering.
        return _buildReportsSection();
      case 4:
        return _buildSectionPage(
          title: 'Staff Management',
          child: _buildStaffSection(),
        );
      case 5:
        return _buildSectionPage(
          title: 'Account & Settings',
          child: _buildInformationPanel(
            icon: Icons.settings_outlined,
            title: 'Settings',
            message:
                'Choose when branch stock, sales, and creditor activity sync to the server.',
            action: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: _syncInterval,
                  decoration: const InputDecoration(labelText: 'Sync interval'),
                  items: TransactionSyncService.intervalLabels.entries
                      .map(
                        (entry) => DropdownMenuItem(
                          value: entry.key,
                          child: Text(entry.value),
                        ),
                      )
                      .toList(),
                  onChanged: _syncSettingsSaving
                      ? null
                      : (value) {
                          if (value != null) _saveSyncInterval(value);
                        },
                ),
                if (_syncSettingsSaving)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: LinearProgressIndicator(),
                  ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _syncInterval == 'manual' && !_syncNowBusy
                        ? _syncOwnerNow
                        : null,
                    icon: _syncNowBusy
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync),
                    label: Text(
                      _syncInterval == 'manual'
                          ? 'Sync now ($_pendingSyncCount pending)'
                          : 'Manual sync is disabled for automatic schedules',
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                const AppearanceSelector(),
                const SizedBox(height: 24),
                const Text(
                  'Operating hours (all branches)',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Restrict staff access to these hours'),
                  value: _operatingHoursEnabled,
                  onChanged: _operatingHoursSaving
                      ? null
                      : (enabled) =>
                            setState(() => _operatingHoursEnabled = enabled),
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _operatingHoursSaving
                          ? null
                          : () => _chooseOperatingTime(opening: true),
                      icon: const Icon(Icons.login),
                      label: Text('Opens $_openingTime'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _operatingHoursSaving
                          ? null
                          : () => _chooseOperatingTime(opening: false),
                      icon: const Icon(Icons.logout),
                      label: Text('Closes $_closingTime'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 4,
                  children: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']
                      .asMap()
                      .entries
                      .map((entry) {
                        final day = entry.key;
                        return ChoiceChip(
                          label: Text(entry.value),
                          selected: _operatingDays.contains(day),
                          onSelected: _operatingHoursSaving
                              ? null
                              : (selected) {
                                  setState(() {
                                    if (selected) {
                                      _operatingDays.add(day);
                                    } else {
                                      _operatingDays.remove(day);
                                    }
                                  });
                                },
                        );
                      })
                      .toList(),
                ),
                const SizedBox(height: 8),
                TextFormField(
                  key: ValueKey(_businessTimezone),
                  initialValue: _businessTimezone,
                  decoration: const InputDecoration(
                    labelText: 'Business timezone (IANA)',
                    hintText: 'Africa/Nairobi',
                  ),
                  onChanged: (value) => _businessTimezone = value,
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: _operatingHoursSaving
                        ? null
                        : _saveOperatingHours,
                    icon: _operatingHoursSaving
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined),
                    label: const Text('Save operating hours'),
                  ),
                ),
                const Divider(height: 32),
                const Text(
                  'Shop closure request',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  'If approved, all shop and staff access will be disabled.',
                  style: TextStyle(color: context.appColors.muted),
                ),
                if (_closureRequest?['status'] == 'pending') ...[
                  const SizedBox(height: 10),
                  Text(
                    'Request pending: ${_closureRequest?['reason'] ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _closureActionBusy
                          ? null
                          : _cancelClosureRequest,
                      icon: const Icon(Icons.cancel_outlined),
                      label: const Text('Cancel pending request'),
                    ),
                  ),
                ] else ...[
                  if (_closureRequest?['status'] != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        'Latest request status: ${_closureRequest!['status']}',
                      ),
                    ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _closureReasonController,
                    minLines: 2,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'Closure reason',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: _closureActionBusy
                          ? null
                          : _submitClosureRequest,
                      icon: _closureActionBusy
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.store_mall_directory_outlined),
                      label: const Text('Submit closure request'),
                    ),
                  ),
                ],
                const Divider(height: 32),
                const Text(
                  'Shop reset',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  'Permanently remove operational records while preserving '
                  'your shop registration, branches, and owner account.',
                  style: TextStyle(color: context.appColors.danger),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: _shopResetBusy ? null : _confirmShopReset,
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.red.shade700,
                    ),
                    icon: _shopResetBusy
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.delete_sweep_outlined),
                    label: const Text('Reset operational data'),
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _changeAccountUsername,
                      icon: const Icon(Icons.person_outline),
                      label: const Text('Change username'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _changeAccountPassword,
                      icon: const Icon(Icons.lock_outline),
                      label: const Text('Change password'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const PrinterSettingsScreen(),
                        ),
                      ),
                      icon: const Icon(Icons.print_outlined),
                      label: const Text('Bluetooth printer'),
                    ),
                    FilledButton.icon(
                      onPressed: _confirmSignOut,
                      icon: const Icon(Icons.logout_rounded),
                      label: const Text('Sign out'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      default:
        return _buildDashboardLanding();
    }
  }

  Widget _buildInformationPanel({
    required IconData icon,
    required String title,
    required String message,
    Widget? action,
  }) {
    return Card(
      elevation: 0,
      color: context.appColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.appColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 32, color: primaryBlue),
            const SizedBox(height: 14),
            Text(
              title,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
                color: darkText,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: TextStyle(color: context.appColors.muted, height: 1.45),
            ),
            if (action != null) ...[const SizedBox(height: 18), action],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isLanding = _selectedSection == 0;
    final sectionTitles = <int, String>{
      1: 'My Shops',
      2: 'Branch Management',
      3: 'Reports',
      4: 'Staff Management',
      5: 'Account & Settings',
      6: 'Creditor Accounts',
    };

    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _handleBackNavigation();
      },
      child: Scaffold(
        backgroundColor: context.appColors.background,
        appBar: AppBar(
          backgroundColor: context.appColors.surface,
          foregroundColor: darkText,
          elevation: 0,
          title: Text(
            isLanding
                ? 'Shop Owner'
                : (sectionTitles[_selectedSection] ?? 'Shop Owner'),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          actions: [const SizedBox(width: 8)],
        ),
        body: SafeArea(
          child: _loading && _shops.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _shops.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.cloud_off_rounded,
                          size: 54,
                          color: context.appColors.muted,
                        ),
                        const SizedBox(height: 16),
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: _loadDashboard,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadDashboard,
                  child: _buildSelectedSection(),
                ),
        ),
      ),
    );
  }
}

class _EditBranchDialog extends StatefulWidget {
  final Map<String, dynamic> branch;

  const _EditBranchDialog({required this.branch});

  @override
  State<_EditBranchDialog> createState() => _EditBranchDialogState();
}

class _EditBranchDialogState extends State<_EditBranchDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _codeController;
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _addressController;

  @override
  void initState() {
    super.initState();
    _codeController = TextEditingController(
      text: widget.branch['code']?.toString() ?? '',
    );
    _nameController = TextEditingController(
      text: widget.branch['name']?.toString() ?? '',
    );
    _phoneController = TextEditingController(
      text: widget.branch['phone']?.toString() ?? '',
    );
    _emailController = TextEditingController(
      text: widget.branch['email']?.toString() ?? '',
    );
    _addressController = TextEditingController(
      text: widget.branch['address']?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    _codeController.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _addressController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit Branch'),
      content: SizedBox(
        width: 440,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _codeController,
                  decoration: const InputDecoration(
                    labelText: 'Branch code *',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    final code = value?.trim() ?? '';
                    if (code.isEmpty) {
                      return 'Enter a branch code.';
                    }
                    if (code.length > 50 ||
                        !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(code)) {
                      return 'Use letters, numbers, hyphens or '
                          'underscores (max 50).';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'Branch name *',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    final name = value?.trim() ?? '';
                    if (name.isEmpty) {
                      return 'Enter a branch name.';
                    }
                    if (name.length > 200) {
                      return 'Name must be 200 characters or fewer.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Phone (optional)',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) => (value?.trim().length ?? 0) > 30
                      ? 'Phone must be 30 characters or fewer.'
                      : null,
                ),
                const SizedBox(height: 14),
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
                        !RegExp(
                          r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                        ).hasMatch(email)) {
                      return 'Enter a valid email address.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _addressController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Address (optional)',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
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
        FilledButton(
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;

            final original = widget.branch;
            final code = _codeController.text.trim().toLowerCase();
            final name = _nameController.text.trim();
            final phone = _phoneController.text.trim();
            final email = _emailController.text.trim();
            final address = _addressController.text.trim();

            final values = <String, String>{};

            if (code != (original['code']?.toString() ?? '')) {
              values['code'] = code;
            }
            if (name != (original['name']?.toString() ?? '')) {
              values['name'] = name;
            }
            if (phone != (original['phone']?.toString() ?? '')) {
              values['phone'] = phone;
            }
            if (email != (original['email']?.toString() ?? '')) {
              values['email'] = email;
            }
            if (address != (original['address']?.toString() ?? '')) {
              values['address'] = address;
            }

            Navigator.pop(context, values.isEmpty ? null : values);
          },
          child: const Text('Save Changes'),
        ),
      ],
    );
  }
}

class _AddBranchDialog extends StatefulWidget {
  const _AddBranchDialog();

  @override
  State<_AddBranchDialog> createState() => _AddBranchDialogState();
}

class _AddBranchDialogState extends State<_AddBranchDialog> {
  final _formKey = GlobalKey<FormState>();
  final _codeController = TextEditingController();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _addressController = TextEditingController();

  @override
  void dispose() {
    _codeController.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _addressController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add Branch'),
      content: SizedBox(
        width: 440,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _codeController,
                  decoration: const InputDecoration(
                    labelText: 'Branch code *',
                    hintText: 'e.g. harare002',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    final code = value?.trim() ?? '';
                    if (code.isEmpty) {
                      return 'Enter a branch code.';
                    }
                    if (code.length > 50 ||
                        !RegExp(r'^[a-z0-9_-]+$').hasMatch(code)) {
                      return 'Use lowercase letters, numbers, '
                          'hyphens or underscores (max 50).';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'Branch name *',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    final name = value?.trim() ?? '';
                    if (name.isEmpty) {
                      return 'Enter a branch name.';
                    }
                    if (name.length > 200) {
                      return 'Name must be 200 characters or fewer.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Phone (optional)',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if ((value?.trim().length ?? 0) > 30) {
                      return 'Phone must be 30 characters or fewer.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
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
                        !RegExp(
                          r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                        ).hasMatch(email)) {
                      return 'Enter a valid email address.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _addressController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Address (optional)',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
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
        FilledButton(
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;

            Navigator.pop(context, <String, String>{
              'code': _codeController.text.trim(),
              'name': _nameController.text.trim(),
              'phone': _phoneController.text.trim(),
              'email': _emailController.text.trim(),
              'address': _addressController.text.trim(),
            });
          },
          child: const Text('Create Branch'),
        ),
      ],
    );
  }
}

class _DeleteBranchDialog extends StatefulWidget {
  final String branchName;

  const _DeleteBranchDialog({required this.branchName});

  @override
  State<_DeleteBranchDialog> createState() => _DeleteBranchDialogState();
}

class _DeleteBranchDialogState extends State<_DeleteBranchDialog> {
  late final TextEditingController _reasonController;

  @override
  void initState() {
    super.initState();
    _reasonController = TextEditingController();
  }

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reasonIsEmpty = _reasonController.text.trim().isEmpty;

    return AlertDialog(
      title: const Text('Permanently delete branch?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'You are about to delete "${widget.branchName}" from active '
              'branch management. The server archives a summary before '
              'deletion. This action cannot be undone.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _reasonController,
              autofocus: true,
              minLines: 3,
              maxLines: 5,
              maxLength: 5000,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Reason for deletion *',
                hintText: 'Explain why this branch must be deleted',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 4),
            Text(
              'A reason is required and will be saved in the audit archive.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Color(0xFFB42318),
          ),
          onPressed: reasonIsEmpty
              ? null
              : () => Navigator.of(context).pop(_reasonController.text.trim()),
          child: const Text('Delete branch'),
        ),
      ],
    );
  }
}

/// The dialog owns its text controllers until its route is fully disposed.
class _CreateStaffDialog extends StatefulWidget {
  final List<Map<String, dynamic>> branches;
  const _CreateStaffDialog({required this.branches});
  @override
  State<_CreateStaffDialog> createState() => _CreateStaffDialogState();
}

class _CreateStaffDialogState extends State<_CreateStaffDialog> {
  final username = TextEditingController();
  final firstName = TextEditingController();
  final lastName = TextEditingController();
  final email = TextEditingController();
  late String branchId;

  @override
  void initState() {
    super.initState();
    branchId = widget.branches.first['id'].toString();
  }

  @override
  void dispose() {
    username.dispose();
    firstName.dispose();
    lastName.dispose();
    email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Create staff account'),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: username,
              decoration: const InputDecoration(
                labelText: 'Username',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: firstName,
              decoration: const InputDecoration(
                labelText: 'First name',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: lastName,
              decoration: const InputDecoration(
                labelText: 'Last name',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                labelText: 'Email (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Role',
                border: OutlineInputBorder(),
              ),
              child: const Text('Teller'),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: branchId,
              decoration: const InputDecoration(
                labelText: 'Assigned branch',
                border: OutlineInputBorder(),
              ),
              items: widget.branches
                  .map(
                    (b) => DropdownMenuItem<String>(
                      value: b['id'].toString(),
                      child: Text(b['name']?.toString() ?? 'Branch'),
                    ),
                  )
                  .toList(),
              onChanged: (value) => setState(() => branchId = value ?? ''),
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
          if (username.text.trim().isEmpty || branchId.isEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Username and branch are required.'),
              ),
            );
            return;
          }
          Navigator.pop(context, <String, String>{
            'username': username.text.trim(),
            'first_name': firstName.text.trim(),
            'last_name': lastName.text.trim(),
            'email': email.text.trim(),
            'branch_id': branchId,
          });
        },
        child: const Text('Create'),
      ),
    ],
  );
}

class _ChangeUsernameDialog extends StatefulWidget {
  const _ChangeUsernameDialog();
  @override
  State<_ChangeUsernameDialog> createState() => _ChangeUsernameDialogState();
}

class _ChangeUsernameDialogState extends State<_ChangeUsernameDialog> {
  final username = TextEditingController();
  final password = TextEditingController();
  @override
  void dispose() {
    username.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Change username'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: username,
          decoration: const InputDecoration(
            labelText: 'New username',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: password,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Current password',
            border: OutlineInputBorder(),
          ),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (username.text.trim().isEmpty || password.text.isEmpty) return;
          Navigator.pop(context, [username.text.trim(), password.text]);
        },
        child: const Text('Update'),
      ),
    ],
  );
}

class _ChangeOwnerPasswordDialog extends StatefulWidget {
  const _ChangeOwnerPasswordDialog();
  @override
  State<_ChangeOwnerPasswordDialog> createState() =>
      _ChangeOwnerPasswordDialogState();
}

class _ChangeOwnerPasswordDialogState
    extends State<_ChangeOwnerPasswordDialog> {
  final current = TextEditingController();
  final next = TextEditingController();
  final confirm = TextEditingController();
  @override
  void dispose() {
    current.dispose();
    next.dispose();
    confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Change password'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: current,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Current password',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: next,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'New password',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: confirm,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Confirm new password',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (current.text.isEmpty ||
              next.text.isEmpty ||
              next.text != confirm.text) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Complete all fields and ensure the new passwords match.',
                ),
              ),
            );
            return;
          }
          Navigator.pop(context, [current.text, next.text, confirm.text]);
        },
        child: const Text('Update'),
      ),
    ],
  );
}
