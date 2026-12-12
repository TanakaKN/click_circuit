import 'package:flutter/material.dart';

import '../services/app_error_handler.dart';
import 'package:flutter/services.dart';

import '../services/platform_admin_api.dart';
import 'branch_licensing_screen.dart';
import 'login_screen.dart';

class PlatformAdminDashboard extends StatefulWidget {
  final String? initialToken;

  const PlatformAdminDashboard({super.key, this.initialToken});

  @override
  State<PlatformAdminDashboard> createState() => _PlatformAdminDashboardState();
}

class _PlatformAdminDashboardState extends State<PlatformAdminDashboard> {
  static const _navy = Color(0xFF10283F);
  static const _teal = Color(0xFF0F766E);
  static const _gold = Color(0xFFC4953A);

  final _tokenController = TextEditingController();
  final _shopCodeController = TextEditingController();
  final _shopNameController = TextEditingController();
  final _ownerUsernameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _addressController = TextEditingController();
  final _newUsernameController = TextEditingController();
  final _usernameCurrentPasswordController = TextEditingController();
  final _passwordCurrentController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _shopSearchController = TextEditingController();
  final _ownerSearchController = TextEditingController();
  final _auditSearchController = TextEditingController();
  final _closureSearchController = TextEditingController();

  bool _loading = false;
  bool _registering = false;
  bool _changingUsername = false;
  bool _changingPassword = false;

  final Set<String> _changingShopIds = {};
  final Set<String> _archivingShopIds = {};
  final Set<String> _deletingClosureIds = {};
  final Set<int> _resettingOwnerIds = {};

  String? _error;
  String? _success;
  String? _temporaryPassword;
  String? _registeredOwnerUsername;

  String _passwordAction = 'registration';
  int _selectedPage = 0;

  List<Map<String, dynamic>> _shops = [];
  List<Map<String, dynamic>> _owners = [];
  List<Map<String, dynamic>> _auditLogs = [];
  List<Map<String, dynamic>> _closureRequests = [];
  Map<String, dynamic> _overview = {};
  String _shopSearch = '';
  String _ownerSearch = '';
  String _auditSearch = '';
  String _closureSearch = '';
  String _closureStatus = 'all';

  String get _token => _tokenController.text.trim();

  @override
  void initState() {
    super.initState();

    final token = widget.initialToken;
    if (token != null && token.isNotEmpty) {
      _tokenController.text = token;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadDashboard();
      });
    }
  }

  @override
  void dispose() {
    _tokenController.dispose();
    _shopCodeController.dispose();
    _shopNameController.dispose();
    _ownerUsernameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _addressController.dispose();
    _newUsernameController.dispose();
    _usernameCurrentPasswordController.dispose();
    _passwordCurrentController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    _shopSearchController.dispose();
    _ownerSearchController.dispose();
    _auditSearchController.dispose();
    _closureSearchController.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _asMapList(dynamic value) {
    if (value is! List) return [];

    return value
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  Future<void> _loadDashboard({bool clearMessages = true}) async {
    if (_token.isEmpty) {
      setState(() {
        _error = 'Your session is missing. Please sign in again.';
      });
      return;
    }

    setState(() {
      _loading = true;

      if (clearMessages) {
        _error = null;
        _success = null;
        _temporaryPassword = null;
        _registeredOwnerUsername = null;
        _passwordAction = 'registration';
      }
    });

    try {
      final results = await Future.wait([
        PlatformAdminApi.getShops(token: _token),
        PlatformAdminApi.getOwners(token: _token),
        PlatformAdminApi.getAuditLogs(token: _token),
        PlatformAdminApi.getClosureRequests(token: _token),
        PlatformAdminApi.getDashboardSummary(token: _token),
      ]);

      if (!mounted) return;

      setState(() {
        _shops = _asMapList(results[0]['shops']);
        _owners = _asMapList(results[1]['owners']);
        _auditLogs = _asMapList(
          results[2]['results'] ?? results[2]['audit_logs'],
        );
        _closureRequests = _asMapList(results[3]['requests']);
        _overview = Map<String, dynamic>.from(results[4]);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ClickCircuitErrorHandler.message(e));
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _reviewClosureRequest(
    Map<String, dynamic> closure,
    String decision,
  ) async {
    final reasonController = TextEditingController();
    var reasonRequiredError = false;
    final isApproval = decision == 'approved';
    final isRestoration = decision == 'restored';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(
            isApproval
                ? 'Approve deactivation'
                : isRestoration
                ? 'Restore shop'
                : 'Reject deactivation',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${closure['shop_name'] ?? 'Shop'} '
                '(${closure['shop_code'] ?? ''})',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reasonController,
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: isApproval
                      ? 'Approval note (optional)'
                      : isRestoration
                      ? 'Restoration reason *'
                      : 'Rejection reason *',
                  errorText: reasonRequiredError
                      ? 'A reason is required.'
                      : null,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (!isApproval && reasonController.text.trim().isEmpty) {
                  setDialogState(() => reasonRequiredError = true);
                  return;
                }
                Navigator.pop(dialogContext, true);
              },
              child: Text(
                isApproval
                    ? 'Approve'
                    : isRestoration
                    ? 'Restore'
                    : 'Reject',
              ),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) {
      reasonController.dispose();
      return;
    }

    try {
      await PlatformAdminApi.decideClosureRequest(
        token: _token,
        requestId: closure['id'].toString(),
        decision: decision,
        reason: reasonController.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _success = isApproval
            ? 'Deactivation scheduled for a 30-day hold-off period.'
            : isRestoration
            ? 'Shop restored. Staff may need to sign in again.'
            : 'Deactivation request rejected.';
        _error = null;
      });
      await _loadDashboard(clearMessages: false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(error);
        _success = null;
      });
    } finally {
      reasonController.dispose();
    }
  }

  Future<void> _permanentlyDeleteShop(Map<String, dynamic> closure) async {
    final requestId = closure['id']?.toString() ?? '';
    final shopCode = closure['shop_code']?.toString() ?? '';
    final shopName = closure['shop_name']?.toString() ?? 'this shop';
    if (requestId.isEmpty || shopCode.isEmpty) {
      setState(() {
        _error =
            'The request is missing its shop reference. Refresh and retry.';
      });
      return;
    }

    final confirmation = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ConfirmPermanentShopDeletionDialog(
        shopName: shopName,
        shopCode: shopCode,
      ),
    );
    if (confirmation != shopCode || !mounted) return;

    setState(() {
      _deletingClosureIds.add(requestId);
      _error = null;
      _success = null;
    });
    try {
      await PlatformAdminApi.permanentlyDeleteShop(
        token: _token,
        requestId: requestId,
      );
      if (!mounted) return;
      setState(() {
        _success =
            'Shop data and identifying audit records were erased. Shared accounts were preserved.';
      });
      await _loadDashboard(clearMessages: false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(error);
        _success = null;
      });
    } finally {
      if (mounted) setState(() => _deletingClosureIds.remove(requestId));
    }
  }

  Widget _buildClosureRequestsPage() {
    final filteredRequests = _closureRequests.where((closure) {
      final statusMatches =
          _closureStatus == 'all' || closure['status'] == _closureStatus;
      final haystack = [
        closure['shop_name'],
        closure['shop_code'],
        closure['shop_owner_username'],
        closure['owner_username'],
        closure['reason'],
        closure['status'],
      ].join(' ').toLowerCase();
      return statusMatches && haystack.contains(_closureSearch.toLowerCase());
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Shop Deactivation Requests'),
        const SizedBox(height: 6),
        const Text(
          'Review owner requests and inspect the decision history.',
          style: TextStyle(color: Color(0xFF667085)),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _closureSearchController,
          onChanged: (value) => setState(() => _closureSearch = value),
          decoration: InputDecoration(
            labelText: 'Search requests',
            hintText: 'Shop, owner or reason',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _closureSearch.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    onPressed: () {
                      _closureSearchController.clear();
                      setState(() => _closureSearch = '');
                    },
                    icon: const Icon(Icons.close),
                  ),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final status in const [
                'all',
                'pending',
                'approved',
                'rejected',
                'cancelled',
                'restored',
                'deleted',
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(_statusLabel(status)),
                    selected: _closureStatus == status,
                    onSelected: (_) => setState(() => _closureStatus = status),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        if (filteredRequests.isEmpty)
          _emptyPanel(
            _closureRequests.isEmpty
                ? 'No deactivation requests have been submitted.'
                : 'No requests match the selected status and search.',
          )
        else
          for (final closure in filteredRequests)
            _buildClosureRequestCard(closure),
      ],
    );
  }

  Widget _buildClosureRequestCard(Map<String, dynamic> closure) {
    final status = closure['status']?.toString() ?? 'unknown';
    final events = closure['history'];
    final ownerName = closure['shop_owner_name']?.toString().trim();
    final ownerUsername =
        closure['shop_owner_username']?.toString() ??
        closure['owner_username']?.toString() ??
        'Unknown';

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    closure['shop_name']?.toString() ?? 'Shop',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: _navy,
                    ),
                  ),
                ),
                _statusBadge(status),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Shop ID: ${closure['shop_id'] ?? '-'}  ·  '
              'Code: ${closure['shop_code'] ?? '-'}',
              style: const TextStyle(color: Color(0xFF667085), fontSize: 12),
            ),
            const Divider(height: 24),
            _detailRow(
              Icons.person_outline,
              'Shopowner',
              ownerName == null || ownerName.isEmpty
                  ? ownerUsername
                  : '$ownerName ($ownerUsername)',
            ),
            if ((closure['shop_owner_email'] ?? '').toString().isNotEmpty)
              _detailRow(
                Icons.email_outlined,
                'Email',
                closure['shop_owner_email'].toString(),
              ),
            _detailRow(
              Icons.schedule,
              'Submitted',
              _formatAdminDate(closure['requested_at']),
            ),
            const SizedBox(height: 8),
            Text(
              'Request reason',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: Colors.blueGrey.shade800,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              closure['reason']?.toString().isNotEmpty == true
                  ? closure['reason'].toString()
                  : 'No reason provided.',
            ),
            if (closure['decided_at'] != null) ...[
              const Divider(height: 24),
              _detailRow(
                Icons.verified_user_outlined,
                'Decision by',
                closure['decided_by_name']?.toString().isNotEmpty == true
                    ? '${closure['decided_by_name']} '
                          '(${closure['decided_by_username'] ?? '-'})'
                    : closure['decided_by_username']?.toString() ?? 'Unknown',
              ),
              _detailRow(
                Icons.event_available_outlined,
                'Decision date',
                _formatAdminDate(closure['decided_at']),
              ),
              if ((closure['decision_reason'] ?? '').toString().isNotEmpty)
                _detailRow(
                  Icons.notes_outlined,
                  'Decision note',
                  closure['decision_reason'].toString(),
                ),
            ],
            if (status == 'approved') ...[
              const Divider(height: 24),
              _detailRow(
                Icons.event_available_outlined,
                'Approved',
                _formatAdminDate(closure['decided_at']),
              ),
              _detailRow(
                Icons.delete_sweep_outlined,
                'Deletion date',
                closure['scheduled_deletion_at'] == null
                    ? 'Not scheduled (legacy approval; manual review required)'
                    : _formatAdminDate(closure['scheduled_deletion_at']),
              ),
              if (closure['remaining_days'] != null)
                _detailRow(
                  Icons.hourglass_bottom,
                  'Remaining',
                  '${closure['remaining_days']} day(s)',
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _reviewClosureRequest(closure, 'restored'),
                    icon: const Icon(Icons.restore),
                    label: const Text('Restore shop'),
                  ),
                  if (closure['scheduled_deletion_at'] != null &&
                      closure['remaining_days'] == 0)
                    FilledButton.icon(
                      onPressed:
                          _deletingClosureIds.contains(
                            closure['id']?.toString(),
                          )
                          ? null
                          : () => _permanentlyDeleteShop(closure),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFB42318),
                      ),
                      icon:
                          _deletingClosureIds.contains(
                            closure['id']?.toString(),
                          )
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.delete_forever_outlined),
                      label: Text(
                        _deletingClosureIds.contains(closure['id']?.toString())
                            ? 'Deleting...'
                            : 'Permanently delete',
                      ),
                    ),
                ],
              ),
            ],
            if (status == 'restored' && closure['restored_at'] != null)
              _detailRow(
                Icons.restore,
                'Restored',
                _formatAdminDate(closure['restored_at']),
              ),
            if (status == 'deleted' && closure['deletion_completed_at'] != null)
              _detailRow(
                Icons.delete_forever_outlined,
                'Deleted',
                _formatAdminDate(closure['deletion_completed_at']),
              ),
            if (events is List && events.isNotEmpty) ...[
              const Divider(height: 24),
              const Text(
                'Request history',
                style: TextStyle(fontWeight: FontWeight.w700, color: _navy),
              ),
              const SizedBox(height: 8),
              for (final rawEvent in events.whereType<Map>())
                _historyEvent(Map<String, dynamic>.from(rawEvent)),
            ],
            if (status == 'pending') ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () => _reviewClosureRequest(closure, 'approved'),
                    icon: const Icon(Icons.check),
                    label: const Text('Approve deactivation'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _reviewClosureRequest(closure, 'rejected'),
                    icon: const Icon(Icons.close),
                    label: const Text('Reject request'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _historyEvent(Map<String, dynamic> event) {
    final eventType = event['event_type']?.toString() ?? 'activity';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.circle, size: 9, color: _gold),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${_statusLabel(eventType)} · '
              '${event['actor_username'] ?? 'Unknown'} · '
              '${_formatAdminDate(event['occurred_at'])}'
              '${(event['reason'] ?? '').toString().isEmpty ? '' : '\n${event['reason']}'}',
              style: const TextStyle(color: Color(0xFF475467), fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: _teal),
          const SizedBox(width: 8),
          SizedBox(
            width: 104,
            child: Text(
              label,
              style: const TextStyle(
                color: Color(0xFF667085),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  String _formatAdminDate(dynamic value) {
    final date = DateTime.tryParse(value?.toString() ?? '');
    if (date == null) return 'Unavailable';
    final local = date.toLocal();
    final datePart =
        '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
    final timePart =
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    return '$datePart $timePart';
  }

  String _statusLabel(String status) {
    if (status.isEmpty) return 'Unknown';
    return status[0].toUpperCase() + status.substring(1);
  }

  Widget _statusBadge(String status) {
    final color = switch (status) {
      'pending' => const Color(0xFFB54708),
      'approved' => _teal,
      'rejected' => const Color(0xFFB42318),
      'cancelled' => const Color(0xFF667085),
      _ => const Color(0xFF667085),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        _statusLabel(status),
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
    );
  }

  Future<void> _registerShop() async {
    if (_shopCodeController.text.trim().isEmpty ||
        _shopNameController.text.trim().isEmpty ||
        _ownerUsernameController.text.trim().isEmpty) {
      setState(() {
        _error = 'Shop code, shop name and owner username are required.';
      });
      return;
    }

    setState(() {
      _registering = true;
      _error = null;
      _success = null;
      _temporaryPassword = null;
      _registeredOwnerUsername = null;
    });

    try {
      final username = _ownerUsernameController.text.trim();

      final result = await PlatformAdminApi.registerShop(
        token: _token,
        shopCode: _shopCodeController.text.trim(),
        shopName: _shopNameController.text.trim(),
        ownerUsername: username,
        phone: _phoneController.text.trim(),
        email: _emailController.text.trim(),
        address: _addressController.text.trim(),
      );

      if (!mounted) return;

      final password = result['temporary_password']?.toString();

      setState(() {
        _registeredOwnerUsername = username;
        _passwordAction = 'registration';
        _temporaryPassword = password != null && password.isNotEmpty
            ? password
            : null;

        _success = _temporaryPassword != null
            ? 'Shop registered successfully. Save the temporary password below.'
            : 'Shop registered, but no temporary password was returned.';

        _shopCodeController.clear();
        _shopNameController.clear();
        _ownerUsernameController.clear();
        _phoneController.clear();
        _emailController.clear();
        _addressController.clear();
      });

      await _loadDashboard(clearMessages: false);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ClickCircuitErrorHandler.message(e));
    } finally {
      if (mounted) {
        setState(() => _registering = false);
      }
    }
  }

  Future<void> _resetOwnerPassword(Map<String, dynamic> owner) async {
    final ownerId = int.tryParse(owner['id']?.toString() ?? '');
    final username = owner['username']?.toString() ?? 'this owner';

    if (ownerId == null) {
      setState(() {
        _error = 'Invalid owner ID. Refresh the list and try again.';
      });
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset owner password?'),
        content: Text(
          'Generate a new temporary password for "$username"? '
          'Their current password will stop working.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Reset password'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _resettingOwnerIds.add(ownerId);
      _error = null;
      _success = null;
      _temporaryPassword = null;
      _registeredOwnerUsername = null;
    });

    try {
      final result = await PlatformAdminApi.resetOwnerPassword(
        token: _token,
        ownerId: ownerId,
      );

      if (!mounted) return;

      final password = result['temporary_password']?.toString();

      setState(() {
        _passwordAction = 'reset';
        _registeredOwnerUsername = username;
        _temporaryPassword = password != null && password.isNotEmpty
            ? password
            : null;

        _success = _temporaryPassword != null
            ? 'Password reset successfully. Copy the temporary password below.'
            : 'Password reset succeeded, but no temporary password was returned.';
      });

      await _loadDashboard(clearMessages: false);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ClickCircuitErrorHandler.message(e));
    } finally {
      if (mounted) {
        setState(() => _resettingOwnerIds.remove(ownerId));
      }
    }
  }

  Future<void> _changeShopStatus(Map<String, dynamic> shop) async {
    final shopId = shop['id']?.toString();
    final shopName = shop['name']?.toString() ?? 'this shop';
    final currentStatus = shop['status']?.toString() ?? 'unknown';

    if (shopId == null ||
        shopId.isEmpty ||
        (currentStatus != 'active' && currentStatus != 'suspended')) {
      setState(() {
        _error = 'This shop cannot be updated. Refresh the list.';
      });
      return;
    }

    final newStatus = currentStatus == 'active' ? 'suspended' : 'active';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          newStatus == 'suspended' ? 'Suspend shop?' : 'Reactivate shop?',
        ),
        content: Text(
          newStatus == 'suspended'
              ? 'Are you sure you want to suspend "$shopName"?'
              : 'Are you sure you want to reactivate "$shopName"?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(
              newStatus == 'suspended' ? 'Suspend shop' : 'Reactivate',
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _changingShopIds.add(shopId);
      _error = null;
      _success = null;
    });

    try {
      final result = await PlatformAdminApi.setShopStatus(
        token: _token,
        shopId: shopId,
        status: newStatus,
      );

      await _loadDashboard(clearMessages: false);

      if (!mounted) return;

      setState(() {
        _success =
            result['message']?.toString() ??
            'Shop "$shopName" updated successfully.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ClickCircuitErrorHandler.message(e));
    } finally {
      if (mounted) {
        setState(() => _changingShopIds.remove(shopId));
      }
    }
  }

  Future<void> _archiveShop(Map<String, dynamic> shop) async {
    final shopId = shop['id']?.toString() ?? '';
    final shopName = shop['name']?.toString() ?? 'this shop';
    final status = shop['status']?.toString() ?? '';

    if (shopId.isEmpty || status == 'closed') {
      setState(() {
        _error =
            'This shop cannot be archived. Refresh the list and try again.';
        _success = null;
      });
      return;
    }

    final reason = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ArchiveShopDialog(shopName: shopName),
    );

    if (reason == null || !mounted) return;

    setState(() {
      _archivingShopIds.add(shopId);
      _error = null;
      _success = null;
    });

    try {
      final result = await PlatformAdminApi.archiveShop(
        token: _token,
        shopId: shopId,
        reason: reason,
      );

      await _loadDashboard(clearMessages: false);

      if (!mounted) return;
      setState(() {
        _success =
            result['message']?.toString() ??
            'Shop "$shopName" archived. Its operational records were preserved.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ClickCircuitErrorHandler.message(e));
    } finally {
      if (mounted) {
        setState(() => _archivingShopIds.remove(shopId));
      }
    }
  }

  Future<void> _changeUsername() async {
    final username = _newUsernameController.text.trim();
    final currentPassword = _usernameCurrentPasswordController.text;

    if (username.isEmpty || currentPassword.isEmpty) {
      setState(() {
        _error = 'Enter your new username and current password.';
        _success = null;
      });
      return;
    }

    setState(() {
      _changingUsername = true;
      _error = null;
      _success = null;
    });

    try {
      final result = await PlatformAdminApi.changeUsername(
        token: _token,
        username: username,
        currentPassword: currentPassword,
      );

      if (!mounted) return;

      setState(() {
        _success =
            result['message']?.toString() ?? 'Username changed successfully.';
        _newUsernameController.clear();
        _usernameCurrentPasswordController.clear();
      });

      await _loadDashboard(clearMessages: false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(e);
        _success = null;
      });
    } finally {
      if (mounted) {
        setState(() => _changingUsername = false);
      }
    }
  }

  Future<void> _changePassword() async {
    final currentPassword = _passwordCurrentController.text;
    final newPassword = _newPasswordController.text;
    final confirmPassword = _confirmPasswordController.text;

    if (currentPassword.isEmpty ||
        newPassword.isEmpty ||
        confirmPassword.isEmpty) {
      setState(() {
        _error = 'Complete all password fields.';
        _success = null;
      });
      return;
    }

    if (newPassword != confirmPassword) {
      setState(() {
        _error = 'The new password and confirmation do not match.';
        _success = null;
      });
      return;
    }

    setState(() {
      _changingPassword = true;
      _error = null;
      _success = null;
    });

    try {
      final result = await PlatformAdminApi.changePassword(
        token: _token,
        currentPassword: currentPassword,
        newPassword: newPassword,
        confirmPassword: confirmPassword,
      );

      if (!mounted) return;

      _passwordCurrentController.clear();
      _newPasswordController.clear();
      _confirmPasswordController.clear();

      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Password changed'),
          content: Text(
            result['message']?.toString() ??
                'Your password has changed. Please sign in again.',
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
      if (!mounted) return;
      setState(() {
        _error = ClickCircuitErrorHandler.message(e);
        _success = null;
      });
    } finally {
      if (mounted) {
        setState(() => _changingPassword = false);
      }
    }
  }

  Widget _buildSettingsPage() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Account settings'),
        const SizedBox(height: 8),
        const Text(
          'Manage your sign-in details. Your current password is required '
          'to change your username or password.',
          style: TextStyle(color: Colors.grey),
        ),
        const SizedBox(height: 16),
        Card(
          elevation: 0,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.person_outline, color: _teal),
                    SizedBox(width: 8),
                    Text(
                      'Change username',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                _formField(_newUsernameController, 'New username'),
                _passwordField(
                  _usernameCurrentPasswordController,
                  'Current password',
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: _changingUsername ? null : _changeUsername,
                    icon: _changingUsername
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined),
                    label: Text(
                      _changingUsername ? 'Updating...' : 'Update username',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          elevation: 0,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.lock_outline, color: _teal),
                    SizedBox(width: 8),
                    Text(
                      'Change password',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                _passwordField(_passwordCurrentController, 'Current password'),
                _passwordField(_newPasswordController, 'New password'),
                _passwordField(
                  _confirmPasswordController,
                  'Confirm new password',
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: _changingPassword ? null : _changePassword,
                    icon: _changingPassword
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.key_outlined),
                    label: Text(
                      _changingPassword ? 'Changing...' : 'Change password',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        Card(
          elevation: 0,
          child: ListTile(
            leading: const Icon(Icons.logout, color: Color(0xFFB42318)),
            title: const Text(
              'Sign out',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: const Text('End your current Platform Admin session.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _logout,
          ),
        ),
      ],
    );
  }

  Widget _passwordField(TextEditingController controller, String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextField(
        controller: controller,
        obscureText: true,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  Future<void> _copyTemporaryPassword() async {
    final password = _temporaryPassword;
    if (password == null || password.isEmpty) return;

    await Clipboard.setData(ClipboardData(text: password));

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Temporary password copied to clipboard.')),
    );
  }

  Future<void> _handleBack() async {
    if (_selectedPage != 0) {
      setState(() {
        _selectedPage = 0;
        _error = null;
        _success = null;
      });
      return;
    }

    await _logout();
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'You will need to sign in again to access the dashboard.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final compact = screenWidth < 760;
    final theme = Theme.of(context).copyWith(
      colorScheme: ColorScheme.fromSeed(
        seedColor: _teal,
        primary: _teal,
        secondary: _gold,
      ),
      scaffoldBackgroundColor: const Color(0xFFF4F7FA),
      cardTheme: CardThemeData(
        color: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );

    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _handleBack();
      },
      child: Theme(
        data: theme,
        child: Scaffold(
          drawer: compact
              ? Drawer(
                  child: Builder(
                    builder: (drawerContext) =>
                        _buildMobileNavigation(drawerContext),
                  ),
                )
              : null,
          appBar: AppBar(
            leading: compact
                ? Builder(
                    builder: (scaffoldContext) => IconButton(
                      tooltip: 'Open navigation',
                      onPressed: () =>
                          Scaffold.of(scaffoldContext).openDrawer(),
                      icon: const Icon(Icons.menu),
                    ),
                  )
                : IconButton(
                    tooltip: _selectedPage == 0
                        ? 'Sign out'
                        : 'Back to overview',
                    onPressed: _handleBack,
                    icon: const Icon(Icons.arrow_back),
                  ),
            title: const Text(
              'DewlitePOS',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            actions: [
              IconButton(
                tooltip: 'Branch expansion approvals',
                onPressed: _token.isEmpty ? null : _openBranchApprovals,
                icon: const Icon(Icons.account_tree_outlined),
              ),
              IconButton(
                tooltip: 'Refresh dashboard',
                onPressed: _loading ? null : _loadDashboard,
                icon: const Icon(Icons.refresh),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: Row(
            children: [
              if (!compact) _buildDesktopNavigation(screenWidth >= 1100),
              Expanded(child: _buildPageContent()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPageContent() {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1440),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _pageTitle,
                style: const TextStyle(
                  fontSize: 27,
                  fontWeight: FontWeight.bold,
                  color: _navy,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Inventory, Sales & Business Management',
                style: TextStyle(color: Color(0xFF667085)),
              ),
              if (_loading) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(),
              ],
              if (_error != null) ...[
                const SizedBox(height: 16),
                _messagePanel(_error!, isError: true),
              ],
              if (_success != null) ...[
                const SizedBox(height: 16),
                _messagePanel(_success!, isError: false),
              ],
              if (_temporaryPassword != null) ...[
                const SizedBox(height: 12),
                _buildTemporaryPasswordPanel(),
              ],
              const SizedBox(height: 24),
              if (_selectedPage == 0) _buildOverview(),
              if (_selectedPage == 1) _buildShopsPage(),
              if (_selectedPage == 2) _buildOwnersPage(),
              if (_selectedPage == 3) _buildClosureRequestsPage(),
              if (_selectedPage == 4) _buildAuditPage(),
              if (_selectedPage == 5) _buildSettingsPage(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopNavigation(bool extended) {
    return NavigationRail(
      extended: extended,
      backgroundColor: _navy,
      selectedIndex: _selectedPage,
      onDestinationSelected: _selectPage,
      labelType: extended ? null : NavigationRailLabelType.selected,
      selectedIconTheme: const IconThemeData(color: Colors.white),
      unselectedIconTheme: const IconThemeData(color: Color(0xFFB8C8D8)),
      selectedLabelTextStyle: const TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w700,
      ),
      unselectedLabelTextStyle: const TextStyle(color: Color(0xFFB8C8D8)),
      leading: Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 20),
        child: extended
            ? const Row(
                children: [
                  Icon(Icons.point_of_sale, color: _gold, size: 30),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'DewlitePOS',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                      ),
                    ),
                  ),
                ],
              )
            : const Icon(Icons.point_of_sale, color: _gold, size: 30),
      ),
      destinations: const [
        NavigationRailDestination(
          icon: Icon(Icons.dashboard_outlined),
          selectedIcon: Icon(Icons.dashboard),
          label: Text('Overview'),
        ),
        NavigationRailDestination(
          icon: Icon(Icons.storefront_outlined),
          selectedIcon: Icon(Icons.storefront),
          label: Text('Shops'),
        ),
        NavigationRailDestination(
          icon: Icon(Icons.people_outline),
          selectedIcon: Icon(Icons.people),
          label: Text('Shop owners'),
        ),
        NavigationRailDestination(
          icon: Icon(Icons.domain_verification_outlined),
          selectedIcon: Icon(Icons.domain_verification),
          label: Text('Deactivation'),
        ),
        NavigationRailDestination(
          icon: Icon(Icons.history_outlined),
          selectedIcon: Icon(Icons.history),
          label: Text('Platform activity'),
        ),
        NavigationRailDestination(
          icon: Icon(Icons.settings_outlined),
          selectedIcon: Icon(Icons.settings),
          label: Text('Settings'),
        ),
      ],
      trailing: Expanded(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Tooltip(
              message: 'Branch expansion approvals',
              child: IconButton(
                onPressed: _token.isEmpty ? null : _openBranchApprovals,
                color: const Color(0xFFB8C8D8),
                icon: const Icon(Icons.account_tree_outlined),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileNavigation(BuildContext drawerContext) {
    Widget item(int page, IconData icon, String label) {
      final selected = _selectedPage == page;
      return ListTile(
        selected: selected,
        selectedTileColor: const Color(0xFFE5F4F2),
        leading: Icon(icon, color: selected ? _teal : _navy),
        title: Text(
          label,
          style: TextStyle(
            color: selected ? _teal : _navy,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        onTap: () {
          Scaffold.of(drawerContext).closeDrawer();
          _selectPage(page);
        },
      );
    }

    return SafeArea(
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Row(
              children: [
                Icon(Icons.point_of_sale, color: _teal, size: 30),
                SizedBox(width: 10),
                Text(
                  'DewlitePOS',
                  style: TextStyle(
                    color: _navy,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                item(0, Icons.dashboard_outlined, 'Overview'),
                item(1, Icons.storefront_outlined, 'Shops'),
                item(2, Icons.people_outline, 'Shop owners'),
                item(
                  3,
                  Icons.domain_verification_outlined,
                  'Shop Deactivation Requests',
                ),
                item(4, Icons.history_outlined, 'Platform activity'),
                item(5, Icons.settings_outlined, 'Settings'),
                const Divider(),
                ListTile(
                  leading: const Icon(
                    Icons.account_tree_outlined,
                    color: _navy,
                  ),
                  title: const Text('Branch expansion approvals'),
                  onTap: () {
                    Scaffold.of(drawerContext).closeDrawer();
                    _openBranchApprovals();
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openBranchApprovals() {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            BranchLicensingScreen(token: _token, platformAdmin: true),
      ),
    );
  }

  String get _pageTitle => const [
    'Overview',
    'Shops',
    'Shop owners',
    'Shop Deactivation Requests',
    'Platform activity',
    'Settings',
  ][_selectedPage];

  Widget _buildTemporaryPasswordPanel() {
    return Card(
      elevation: 0,
      color: const Color(0xFFE5F7ED),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.check_circle_outline,
                  color: Color(0xFF137A43),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _passwordAction == 'reset'
                        ? 'Owner password reset'
                        : 'Owner account created',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF137A43),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text('Owner username: ${_registeredOwnerUsername ?? '-'}'),
            const SizedBox(height: 10),
            const Text(
              'Temporary password',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            SelectableText(
              _temporaryPassword!,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _copyTemporaryPassword,
              icon: const Icon(Icons.copy),
              label: const Text('Copy password'),
            ),
            const SizedBox(height: 8),
            Text(
              _passwordAction == 'reset'
                  ? 'Give this temporary password to the owner securely. '
                        'They must change it at their next login.'
                  : 'Store this password securely. The owner must change '
                        'it at first login.',
              style: const TextStyle(fontSize: 12, color: Color(0xFF245B3C)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverview() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [_navy, _teal],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'PLATFORM OPERATIONS',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.4,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: _gold.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: _gold.withValues(alpha: 0.65)),
                    ),
                    child: const Text(
                      'ADMIN',
                      style: TextStyle(
                        color: Color(0xFFFFE6B0),
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                        letterSpacing: 1,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text(
                'Platform overview',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 27,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Inventory, Sales & Business Management',
                style: TextStyle(color: Colors.white70, height: 1.4),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        _sectionHeader('Platform at a glance'),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 1120
                ? 4
                : constraints.maxWidth >= 640
                ? 2
                : 1;
            final width =
                (constraints.maxWidth - ((columns - 1) * 12)) / columns;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _statCard(
                  'Registered shops',
                  _metricValue('shops', 'total'),
                  Icons.storefront_outlined,
                  _teal,
                  width,
                ),
                _statCard(
                  'Active shops',
                  _metricValue('shops', 'active'),
                  Icons.store_mall_directory_outlined,
                  const Color(0xFF23865B),
                  width,
                ),
                _statCard(
                  'Pending deactivation',
                  _metricValue('deactivation_requests', 'pending'),
                  Icons.domain_verification_outlined,
                  _gold,
                  width,
                ),
                _statCard(
                  'Closed shops',
                  _metricValue('shops', 'closed'),
                  Icons.store_outlined,
                  const Color(0xFF667085),
                  width,
                ),
                _statCard(
                  'Registered users',
                  _metricValue('users', 'total'),
                  Icons.people_outline,
                  const Color(0xFF5476A3),
                  width,
                ),
                _statCard(
                  'Active users',
                  _metricValue('users', 'active'),
                  Icons.person_outline,
                  const Color(0xFF23865B),
                  width,
                ),
                _statCard(
                  'Inactive users',
                  _metricValue('users', 'inactive'),
                  Icons.person_off_outlined,
                  const Color(0xFFB54708),
                  width,
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 10),
        const Text(
          'Pending shop registrations are not currently tracked; registration creates an active shop immediately.',
          style: TextStyle(color: Color(0xFF667085), fontSize: 12),
        ),
        const SizedBox(height: 28),
        _sectionHeader('Administration'),
        const SizedBox(height: 6),
        const Text(
          'Choose a workspace to continue.',
          style: TextStyle(color: Color(0xFF667085)),
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 1000
                ? 3
                : constraints.maxWidth >= 560
                ? 2
                : 1;
            final width =
                (constraints.maxWidth - ((columns - 1) * 16)) / columns;

            return Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                _featureCard(
                  title: 'Shops',
                  description: 'Register shops and manage account status.',
                  icon: Icons.storefront_outlined,
                  width: width,
                  onTap: () => _selectPage(1),
                ),
                _featureCard(
                  title: 'Shop owners',
                  description: 'View owner accounts and reset passwords.',
                  icon: Icons.people_alt_outlined,
                  width: width,
                  onTap: () => _selectPage(2),
                ),
                _featureCard(
                  title: 'Shop Deactivation Requests',
                  description: 'Review requests and track lifecycle decisions.',
                  icon: Icons.domain_verification_outlined,
                  width: width,
                  onTap: () => _selectPage(3),
                ),
                _featureCard(
                  title: 'Platform activity',
                  description: 'Review recorded platform activity.',
                  icon: Icons.history_rounded,
                  width: width,
                  onTap: () => _selectPage(4),
                ),
                _featureCard(
                  title: 'Settings',
                  description: 'Manage your username, password and session.',
                  icon: Icons.settings_outlined,
                  width: width,
                  onTap: () => _selectPage(5),
                ),
                _featureCard(
                  title: 'Branch expansion approvals',
                  description: 'Review requests to expand branch allowances.',
                  icon: Icons.account_tree_outlined,
                  width: width,
                  onTap: _openBranchApprovals,
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  String _metricValue(String sectionName, String metric) {
    final section = _overview[sectionName];
    if (section is! Map) return '—';
    return section[metric]?.toString() ?? '—';
  }

  Widget _statCard(
    String label,
    String value,
    IconData icon,
    Color color,
    double width,
  ) {
    return SizedBox(
      width: width,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      value,
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: _navy,
                      ),
                    ),
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF667085),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _selectPage(int page) {
    setState(() {
      _selectedPage = page;
      _error = null;
      _success = null;
    });
  }

  Widget _featureCard({
    required String title,
    required String description,
    required IconData icon,
    required double width,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: width,
      child: Card(
        elevation: 0,
        color: Colors.white,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.grey.shade200),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE7F3F1),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(icon, color: _teal, size: 26),
                ),
                const SizedBox(height: 18),
                Text(
                  title,
                  style: const TextStyle(
                    color: _navy,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  description,
                  style: const TextStyle(
                    color: Color(0xFF667085),
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 16),
                const Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      'Open section',
                      style: TextStyle(
                        color: _teal,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                    SizedBox(width: 5),
                    Icon(Icons.arrow_forward_rounded, color: _teal, size: 16),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildShopsPage() {
    final filteredShops = _shops.where((shop) {
      final query = _shopSearch.toLowerCase();
      return [
        shop['name'],
        shop['code'],
        shop['owner_username'],
        shop['status'],
      ].join(' ').toLowerCase().contains(query);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Register a shop'),
        const SizedBox(height: 12),
        Card(
          elevation: 0,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = constraints.maxWidth >= 680 ? 2 : 1;
                    final fieldWidth =
                        (constraints.maxWidth - ((columns - 1) * 12)) / columns;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 0,
                      children: [
                        SizedBox(
                          width: fieldWidth,
                          child: _formField(
                            _shopCodeController,
                            'Shop code *',
                            hint: 'e.g. HARARE001',
                          ),
                        ),
                        SizedBox(
                          width: fieldWidth,
                          child: _formField(_shopNameController, 'Shop name *'),
                        ),
                        SizedBox(
                          width: fieldWidth,
                          child: _formField(
                            _ownerUsernameController,
                            'Owner username *',
                          ),
                        ),
                        SizedBox(
                          width: fieldWidth,
                          child: _formField(_phoneController, 'Phone number'),
                        ),
                        SizedBox(
                          width: fieldWidth,
                          child: _formField(_emailController, 'Email address'),
                        ),
                        SizedBox(
                          width: fieldWidth,
                          child: _formField(
                            _addressController,
                            'Physical address',
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: _registering ? null : _registerShop,
                    icon: _registering
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.add_business_outlined),
                    label: Text(
                      _registering ? 'Registering...' : 'Register shop',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 28),
        _sectionHeader('Registered shops (${filteredShops.length})'),
        const SizedBox(height: 12),
        _buildSearchField(
          controller: _shopSearchController,
          value: _shopSearch,
          label: 'Search shops',
          hint: 'Name, code or owner',
          onChanged: (value) => setState(() => _shopSearch = value),
        ),
        const SizedBox(height: 12),
        if (filteredShops.isEmpty)
          _emptyPanel(
            _shops.isEmpty
                ? 'No registered shops are available.'
                : 'No shops match your search.',
          )
        else
          ...filteredShops.map(_shopCard),
      ],
    );
  }

  Widget _formField(
    TextEditingController controller,
    String label, {
    String? hint,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextField(
        controller: controller,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  Widget _buildSearchField({
    required TextEditingController controller,
    required String value,
    required String label,
    required String hint,
    required ValueChanged<String> onChanged,
  }) {
    return TextField(
      controller: controller,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: const Icon(Icons.search),
        suffixIcon: value.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
                onPressed: () {
                  controller.clear();
                  onChanged('');
                },
                icon: const Icon(Icons.close),
              ),
        border: const OutlineInputBorder(),
      ),
    );
  }

  Widget _shopCard(Map<String, dynamic> shop) {
    final status = shop['status']?.toString() ?? 'unknown';
    final active = status == 'active';
    final shopId = shop['id']?.toString() ?? '';
    final changing = _changingShopIds.contains(shopId);
    final archiving = _archivingShopIds.contains(shopId);

    final canChangeStatus = status == 'active' || status == 'suspended';
    final canArchive = status == 'active' || status == 'suspended';

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Column(
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const CircleAvatar(
                backgroundColor: Color(0xFFE7F3F1),
                child: Icon(Icons.store_outlined, color: _teal),
              ),
              title: Text(
                shop['name']?.toString() ?? 'Unnamed shop',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                'Code: ${shop['code'] ?? '-'}\n'
                'Owner: ${shop['owner_username'] ?? '-'}',
              ),
              isThreeLine: true,
              trailing: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: active
                      ? const Color(0xFFE5F7ED)
                      : status == 'suspended'
                      ? const Color(0xFFFFF0E5)
                      : const Color(0xFFE9EAF0),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  status,
                  style: TextStyle(
                    color: active
                        ? const Color(0xFF137A43)
                        : status == 'suspended'
                        ? const Color(0xFFB45309)
                        : const Color(0xFF596174),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            if (canChangeStatus || canArchive)
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (canChangeStatus)
                    OutlinedButton.icon(
                      onPressed: changing || archiving
                          ? null
                          : () => _changeShopStatus(shop),
                      icon: changing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              active
                                  ? Icons.pause_circle_outline
                                  : Icons.play_circle_outline,
                            ),
                      label: Text(
                        changing
                            ? 'Updating...'
                            : active
                            ? 'Suspend shop'
                            : 'Reactivate shop',
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: active
                            ? const Color(0xFFB42318)
                            : const Color(0xFF137A43),
                      ),
                    ),
                  if (canArchive)
                    OutlinedButton.icon(
                      onPressed: changing || archiving
                          ? null
                          : () => _archiveShop(shop),
                      icon: archiving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.archive_outlined),
                      label: Text(archiving ? 'Archiving...' : 'Archive shop'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFB42318),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildOwnersPage() {
    final filteredOwners = _owners.where((owner) {
      final shops = owner['shops'];
      final shopNames = shops is List
          ? shops
                .whereType<Map>()
                .map((shop) => shop['name']?.toString() ?? '')
                .join(' ')
          : '';
      return '${owner['username'] ?? ''} $shopNames'.toLowerCase().contains(
        _ownerSearch.toLowerCase(),
      );
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Shop owners (${filteredOwners.length})'),
        const SizedBox(height: 12),
        _buildSearchField(
          controller: _ownerSearchController,
          value: _ownerSearch,
          label: 'Search shop owners',
          hint: 'Username or shop name',
          onChanged: (value) => setState(() => _ownerSearch = value),
        ),
        const SizedBox(height: 12),
        if (filteredOwners.isEmpty)
          _emptyPanel(
            _owners.isEmpty
                ? 'No shop owner accounts are available.'
                : 'No shop owners match your search.',
          )
        else
          ...filteredOwners.map((owner) {
            final shops = owner['shops'];

            final shopNames = shops is List
                ? shops
                      .whereType<Map>()
                      .map((shop) => shop['name']?.toString() ?? '')
                      .where((name) => name.isNotEmpty)
                      .join(', ')
                : '';

            final ownerId = int.tryParse(owner['id']?.toString() ?? '');

            final resetting =
                ownerId != null && _resettingOwnerIds.contains(ownerId);

            return Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const CircleAvatar(
                        child: Icon(Icons.person_outline),
                      ),
                      title: Text(
                        owner['username']?.toString() ?? 'Unknown owner',
                      ),
                      subtitle: Text(
                        'Status: '
                        '${owner['is_active'] == true ? 'Active' : 'Inactive'}\n'
                        'Shops: ${shopNames.isEmpty ? 'None' : shopNames}',
                      ),
                      isThreeLine: true,
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: OutlinedButton.icon(
                        onPressed: resetting || ownerId == null
                            ? null
                            : () => _resetOwnerPassword(owner),
                        icon: resetting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.lock_reset),
                        label: Text(
                          resetting ? 'Resetting...' : 'Reset password',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildAuditPage() {
    final filteredLogs = _auditLogs.where((log) {
      final query = _auditSearch.toLowerCase();
      return [
        log['action'],
        log['actor_username'],
        log['target_type'],
        log['target_id'],
      ].join(' ').toLowerCase().contains(query);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Platform activity (${filteredLogs.length})'),
        const SizedBox(height: 12),
        _buildSearchField(
          controller: _auditSearchController,
          value: _auditSearch,
          label: 'Search activity',
          hint: 'Action, actor or target',
          onChanged: (value) => setState(() => _auditSearch = value),
        ),
        const SizedBox(height: 12),
        if (filteredLogs.isEmpty)
          _emptyPanel(
            _auditLogs.isEmpty
                ? 'No platform activity is available.'
                : 'No activity matches your search.',
          )
        else
          ...filteredLogs.map((log) {
            return Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                leading: const Icon(Icons.history, color: _teal),
                title: Text(log['action']?.toString() ?? 'Activity'),
                subtitle: Text(
                  'Actor: ${log['actor_username'] ?? '-'}\n'
                  'Target: ${log['target_type'] ?? '-'} '
                  '${log['target_id'] ?? ''}\n'
                  'Date: ${log['created_at'] ?? '-'}',
                ),
                isThreeLine: true,
              ),
            );
          }),
      ],
    );
  }

  Widget _sectionHeader(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.bold,
        color: _navy,
      ),
    );
  }

  Widget _emptyPanel(String message) {
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: SizedBox(
          width: double.infinity,
          child: Text(message, style: const TextStyle(color: Colors.grey)),
        ),
      ),
    );
  }

  Widget _messagePanel(String message, {required bool isError}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isError ? const Color(0xFFFFE9E7) : const Color(0xFFE5F7ED),
        borderRadius: BorderRadius.circular(10),
      ),
      child: SelectableText(
        message,
        style: TextStyle(
          color: isError ? const Color(0xFFB42318) : const Color(0xFF137A43),
        ),
      ),
    );
  }
}

/// Owns its controller for the entire lifetime of the archive dialog.
/// This avoids disposing the TextEditingController while Flutter is still
/// finishing the dialog's closing animation.
class _ArchiveShopDialog extends StatefulWidget {
  final String shopName;

  const _ArchiveShopDialog({required this.shopName});

  @override
  State<_ArchiveShopDialog> createState() => _ArchiveShopDialogState();
}

class _ArchiveShopDialogState extends State<_ArchiveShopDialog> {
  final TextEditingController _reasonController = TextEditingController();
  bool _reasonError = false;

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Archive shop?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Archive "${widget.shopName}"? The shop will be closed, but its '
            'operational records will be preserved for accountability.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _reasonController,
            autofocus: true,
            minLines: 2,
            maxLines: 4,
            maxLength: 5000,
            decoration: InputDecoration(
              labelText: 'Reason for archiving *',
              hintText: 'Explain why this shop is being archived',
              border: const OutlineInputBorder(),
              errorText: _reasonError ? 'Please enter a reason.' : null,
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
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFB42318),
          ),
          onPressed: () {
            final reason = _reasonController.text.trim();
            if (reason.isEmpty) {
              setState(() => _reasonError = true);
              return;
            }
            Navigator.pop(context, reason);
          },
          child: const Text('Archive shop'),
        ),
      ],
    );
  }
}

class _ConfirmPermanentShopDeletionDialog extends StatefulWidget {
  final String shopName;
  final String shopCode;

  const _ConfirmPermanentShopDeletionDialog({
    required this.shopName,
    required this.shopCode,
  });

  @override
  State<_ConfirmPermanentShopDeletionDialog> createState() =>
      _ConfirmPermanentShopDeletionDialogState();
}

class _ConfirmPermanentShopDeletionDialogState
    extends State<_ConfirmPermanentShopDeletionDialog> {
  final TextEditingController _confirmationController = TextEditingController();

  @override
  void dispose() {
    _confirmationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Permanently delete shop data?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'This permanently deletes the operational, inventory and '
            'financial records for "${widget.shopName}". Only the deactivation '
            'and deletion audit record will remain. This cannot be undone.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _confirmationController,
            autofocus: true,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Type ${widget.shopCode} to confirm',
              border: const OutlineInputBorder(),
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
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFB42318),
          ),
          onPressed: _confirmationController.text.trim() == widget.shopCode
              ? () =>
                    Navigator.pop(context, _confirmationController.text.trim())
              : null,
          child: const Text('Delete permanently'),
        ),
      ],
    );
  }
}
