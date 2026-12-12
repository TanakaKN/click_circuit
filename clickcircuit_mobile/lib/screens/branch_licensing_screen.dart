import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../services/app_error_handler.dart';
import '../services/platform_admin_api.dart';

class BranchLicensingScreen extends StatefulWidget {
  final String token;
  final bool platformAdmin;
  const BranchLicensingScreen({
    super.key,
    required this.token,
    this.platformAdmin = false,
  });
  @override
  State<BranchLicensingScreen> createState() => _BranchLicensingScreenState();
}

class _BranchLicensingScreenState extends State<BranchLicensingScreen> {
  static const _navy = Color(0xFF10283F);
  static const _teal = Color(0xFF0F766E);

  bool loading = true, saving = false;
  String? error;
  Map<String, dynamic> data = {};
  final total = TextEditingController();
  final reason = TextEditingController();
  final approved = TextEditingController();
  final search = TextEditingController();
  List<dynamic> requests = [];
  String searchQuery = '';
  String statusFilter = 'all';

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    total.dispose();
    reason.dispose();
    approved.dispose();
    search.dispose();
    super.dispose();
  }

  Future<Map<String, dynamic>> call(
    String method,
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    final uri = Uri.parse('${PlatformAdminApi.baseUrl}$path');
    final headers = {
      'Authorization': 'Token ${widget.token}',
      'Accept': 'application/json',
      'Content-Type': 'application/json',
    };
    late http.Response response;
    if (method == 'POST') {
      response = await http
          .post(uri, headers: headers, body: jsonEncode(body))
          .timeout(const Duration(seconds: 20));
    } else if (method == 'PATCH') {
      response = await http
          .patch(uri, headers: headers, body: jsonEncode(body))
          .timeout(const Duration(seconds: 20));
    } else {
      response = await http
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 20));
    }
    final decoded = ClickCircuitErrorHandler.decodeResponse(response);
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
  }

  Future<void> refresh() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final result = await call(
        'GET',
        widget.platformAdmin
            ? '/api/shops/admin/branch-expansion-requests/'
            : '/api/shops/owners/branch-expansion-requests/',
      );
      if (!mounted) return;
      setState(() {
        data = result;
        requests = (result['requests'] as List?) ?? [];
      });
    } catch (e) {
      if (mounted) {
        setState(() => error = ClickCircuitErrorHandler.message(e));
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> submit() async {
    final limit = int.tryParse(total.text.trim());
    if (limit == null || limit < 1) {
      setState(() => error = 'Enter a valid total branch allowance.');
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await call('POST', '/api/shops/owners/branch-expansion-requests/', {
        'requested_limit': limit,
        'reason': reason.text.trim(),
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Request submitted for Platform Admin review.'),
          ),
        );
        await refresh();
      }
    } catch (e) {
      if (mounted) {
        setState(() => error = ClickCircuitErrorHandler.message(e));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> review(Map<String, dynamic> item, String decision) async {
    final proposed = int.tryParse(approved.text.trim());
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await call('PATCH', '/api/shops/admin/branch-expansion-requests/', {
        'request_id': item['id'],
        'decision': decision,
        if (decision == 'approved')
          'approved_limit': proposed ?? item['requested_limit'],
      });
      if (mounted) await refresh();
    } catch (e) {
      if (mounted) {
        setState(() => error = ClickCircuitErrorHandler.message(e));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filteredRequests = requests.whereType<Map>().where((raw) {
      final item = Map<String, dynamic>.from(raw);
      final matchesStatus =
          statusFilter == 'all' || item['status'] == statusFilter;
      final haystack = [
        item['shop_name'],
        item['requested_by'],
        item['reason'],
        item['status'],
      ].join(' ').toLowerCase();
      return matchesStatus && haystack.contains(searchQuery.toLowerCase());
    }).toList();

    return Theme(
      data: Theme.of(context).copyWith(
        colorScheme: ColorScheme.fromSeed(seedColor: _teal),
        scaffoldBackgroundColor: const Color(0xFFF4F7FA),
      ),
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.platformAdmin
                ? 'Branch expansion approvals'
                : 'Branch allowance & requests',
          ),
        ),
        body: RefreshIndicator(
          onRefresh: refresh,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              if (loading) const LinearProgressIndicator(),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (!widget.platformAdmin) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Your business branch allowance',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: _navy,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${data['branch_count'] ?? '—'} of ${data['branch_limit'] ?? '—'} branches used',
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: total,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Requested total branches',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: reason,
                          maxLines: 3,
                          decoration: const InputDecoration(
                            labelText: 'Reason for expansion',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: saving ? null : submit,
                          icon: const Icon(Icons.send_outlined),
                          label: const Text('Request additional branches'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                widget.platformAdmin ? 'Expansion requests' : 'Request history',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: _navy,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (widget.platformAdmin) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: search,
                  onChanged: (value) => setState(() => searchQuery = value),
                  decoration: InputDecoration(
                    labelText: 'Search requests',
                    hintText: 'Shop, requester or reason',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: searchQuery.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            onPressed: () {
                              search.clear();
                              setState(() => searchQuery = '');
                            },
                            icon: const Icon(Icons.close),
                          ),
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final status in const [
                        'all',
                        'pending',
                        'approved',
                        'rejected',
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(
                              status[0].toUpperCase() + status.substring(1),
                            ),
                            selected: statusFilter == status,
                            onSelected: (_) =>
                                setState(() => statusFilter = status),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (!loading && filteredRequests.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    requests.isEmpty
                        ? 'No requests yet.'
                        : 'No requests match this search and status.',
                  ),
                ),
              ...filteredRequests.map((raw) {
                final item = Map<String, dynamic>.from(raw);
                final pending = item['status'] == 'pending';
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${item['shop_name'] ?? 'Business'}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: _navy,
                                ),
                              ),
                            ),
                            Chip(
                              label: Text(
                                item['status']?.toString() ?? 'unknown',
                              ),
                            ),
                          ],
                        ),
                        Text(
                          'Requested by: ${item['requested_by'] ?? '—'} · '
                          '${item['created_at'] ?? 'Date unavailable'}',
                          style: const TextStyle(color: Color(0xFF667085)),
                        ),
                        Text(
                          'Requested total: ${item['requested_limit']} branches',
                        ),
                        if ((item['reason'] ?? '').toString().isNotEmpty)
                          Text('Reason: ${item['reason']}'),
                        if (widget.platformAdmin && pending) ...[
                          const SizedBox(height: 10),
                          TextField(
                            controller: approved,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText:
                                  'Approved total (default ${item['requested_limit']})',
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          Wrap(
                            spacing: 8,
                            children: [
                              FilledButton(
                                onPressed: saving
                                    ? null
                                    : () => review(item, 'approved'),
                                child: const Text('Approve'),
                              ),
                              OutlinedButton(
                                onPressed: saving
                                    ? null
                                    : () => review(item, 'rejected'),
                                child: const Text('Reject'),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }
}
