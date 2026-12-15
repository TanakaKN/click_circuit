import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';

import '../services/platform_admin_api.dart';

class OwnerBranchTransfersScreen extends StatefulWidget {
  final String initialToken;

  const OwnerBranchTransfersScreen({super.key, required this.initialToken});

  @override
  State<OwnerBranchTransfersScreen> createState() =>
      _OwnerBranchTransfersScreenState();
}

class _OwnerBranchTransfersScreenState
    extends State<OwnerBranchTransfersScreen> {
  Color get primaryBlue => context.appColors.primary;
  Color get darkText => context.appColors.ink;

  late final String _token;

  bool _loading = true;
  String? _error;

  List<Map<String, dynamic>> _transfers = [];

  @override
  void initState() {
    super.initState();
    _token = widget.initialToken;
    _loadTransfers();
  }

  Future<void> _loadTransfers() async {
    if (!mounted) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final response = await PlatformAdminApi.getBranchTransfers(token: _token);

      final rawTransfers = response['results'];

      if (rawTransfers is! List) {
        throw Exception('The server returned an unexpected transfer format.');
      }

      final transfers = rawTransfers
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();

      if (!mounted) return;

      setState(() {
        _transfers = transfers;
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

  Future<void> _reviewTransfer(
    Map<String, dynamic> transfer,
    String decision,
  ) async {
    final transferId = transfer['id']?.toString();

    if (transferId == null || transferId.isEmpty) {
      _showMessage('This transfer has no valid ID.');
      return;
    }

    final notesController = TextEditingController();

    final decisionLabel = decision == 'approved' ? 'Approve' : 'Reject';

    final notes = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text('$decisionLabel transfer'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                decision == 'approved'
                    ? 'Confirm that you want to approve this '
                          'employee transfer.'
                    : 'Confirm that you want to reject this '
                          'employee transfer.',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: notesController,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Decision notes (optional)',
                  hintText: 'Enter a reason or additional notes',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: decision == 'approved'
                    ? context.appColors.success
                    : context.appColors.danger,
              ),
              onPressed: () {
                Navigator.of(dialogContext).pop(notesController.text.trim());
              },
              child: Text(decisionLabel),
            ),
          ],
        );
      },
    );

    notesController.dispose();

    if (notes == null || !mounted) return;

    try {
      await PlatformAdminApi.reviewBranchTransfer(
        token: _token,
        transferId: transferId,
        decision: decision,
        decisionNotes: notes,
      );

      if (!mounted) return;

      _showMessage(
        decision == 'approved'
            ? 'Transfer approved successfully.'
            : 'Transfer rejected successfully.',
      );

      await _loadTransfers();
    } catch (e) {
      if (!mounted) return;

      _showMessage(ClickCircuitErrorHandler.message(e));
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Color _statusColor(String status) {
    switch (status.toLowerCase()) {
      case 'pending':
        return context.appColors.warning;
      case 'approved':
        return context.appColors.success;
      case 'rejected':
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
          fontSize: 11,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _buildTransferCard(Map<String, dynamic> transfer) {
    final status = transfer['status']?.toString() ?? 'unknown';

    final employee =
        transfer['employee_username']?.toString() ?? 'Unknown employee';

    final currentBranch =
        transfer['current_branch_name']?.toString() ?? 'Unknown branch';

    final destinationBranch =
        transfer['destination_branch_name']?.toString() ?? 'Unknown branch';

    final requestedBy =
        transfer['requested_by_username']?.toString() ?? 'Unknown requester';

    final notes = transfer['decision_notes']?.toString() ?? '';

    final isPending = status.toLowerCase() == 'pending';

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      elevation: 0,
      color: context.appColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.appColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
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
                    Icons.swap_horiz_rounded,
                    color: primaryBlue,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        employee,
                        style: TextStyle(
                          color: darkText,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Requested by $requestedBy',
                        style: TextStyle(
                          color: context.appColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                _statusBadge(status),
              ],
            ),
            const SizedBox(height: 20),
            _branchRow(
              label: 'Current branch',
              branch: currentBranch,
              icon: Icons.store_outlined,
            ),
            const SizedBox(height: 12),
            _branchRow(
              label: 'Destination branch',
              branch: destinationBranch,
              icon: Icons.location_on_outlined,
            ),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(
                'Decision notes',
                style: TextStyle(
                  color: context.appColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(notes),
            ],
            if (isPending) ...[
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _reviewTransfer(transfer, 'rejected'),
                      icon: const Icon(Icons.close_rounded),
                      label: const Text('Reject'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: context.appColors.danger,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => _reviewTransfer(transfer, 'approved'),
                      icon: const Icon(Icons.check_rounded),
                      label: const Text('Approve'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Color(0xFF067647),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _branchRow({
    required String label,
    required String branch,
    required IconData icon,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: context.appColors.muted),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(color: context.appColors.muted, fontSize: 12),
              ),
              const SizedBox(height: 3),
              Text(
                branch,
                style: TextStyle(
                  color: darkText,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                color: context.appColors.danger,
                size: 42,
              ),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _loadTransfers,
                icon: const Icon(Icons.refresh),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }

    final pendingCount = _transfers
        .where((item) => item['status']?.toString().toLowerCase() == 'pending')
        .length;

    if (_transfers.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadTransfers,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: [
            SizedBox(height: 90),
            Icon(Icons.swap_horiz_rounded, size: 60, color: Color(0xFF98A2B3)),
            SizedBox(height: 16),
            Text(
              'No transfer requests yet',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: darkText,
              ),
            ),
            SizedBox(height: 8),
            Text(
              'Requests submitted by branch managers will '
              'appear here.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadTransfers,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(20),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: context.appColors.blueTint,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.pending_actions_rounded,
                  color: primaryBlue,
                  size: 30,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Pending approvals',
                        style: TextStyle(
                          color: darkText,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$pendingCount awaiting your decision',
                        style: TextStyle(
                          color: primaryBlue,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh requests',
                  onPressed: _loadTransfers,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          Text(
            'Transfer history',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.bold,
              color: darkText,
            ),
          ),
          const SizedBox(height: 12),
          ..._transfers.map(_buildTransferCard),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Branch Transfers'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _loadTransfers,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }
}
