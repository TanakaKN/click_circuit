import 'dart:convert';
import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';
import 'package:http/http.dart' as http;
import '../services/platform_admin_api.dart';
import '../services/printer_service.dart';

class ReceiptConfigurationScreen extends StatefulWidget {
  final String token;
  final String branchId;
  const ReceiptConfigurationScreen({
    super.key,
    required this.token,
    required this.branchId,
  });
  @override
  State<ReceiptConfigurationScreen> createState() =>
      _ReceiptConfigurationScreenState();
}

class _ReceiptConfigurationScreenState
    extends State<ReceiptConfigurationScreen> {
  final _fields = <String, TextEditingController>{
    for (final key in [
      'business_name',
      'branch_name',
      'phone_numbers',
      'address',
      'footer_message',
    ])
      key: TextEditingController(),
  };
  bool _busy = true;
  String? _error;
  Uri get _url => Uri.parse(
    '${PlatformAdminApi.baseUrl}/api/shops/branches/${widget.branchId}/receipt-settings/',
  );
  Map<String, String> get _headers => {
    'Authorization': 'Token ${widget.token}',
    'Content-Type': 'application/json',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final response = await http
          .get(_url, headers: _headers)
          .timeout(const Duration(seconds: 20));
      final data = ClickCircuitErrorHandler.decodeResponse(response);
      if (data is! Map) {
        throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
      }
      if (!mounted) return;
      setState(() {
        for (final key in _fields.keys) {
          _fields[key]!.text = data[key]?.toString() ?? '';
        }
        _busy = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = ClickCircuitErrorHandler.message(e);
        });
      }
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final body = {
        for (final entry in _fields.entries) entry.key: entry.value.text.trim(),
      };
      final response = await http
          .patch(_url, headers: _headers, body: jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      final data = ClickCircuitErrorHandler.decodeResponse(response);
      if (data is! Map) {
        throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Receipt settings saved for this branch.'),
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _error = ClickCircuitErrorHandler.message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    const labels = {
      'business_name': 'Business display name',
      'branch_name': 'Branch display name',
      'phone_numbers': 'Phone numbers',
      'address': 'Receipt address',
      'footer_message': 'Thank-you footer',
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Receipt configuration')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Black-and-white receipts • Shared by all tellers at this branch',
            ),
            const SizedBox(height: 16),
            for (final entry in _fields.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TextField(
                  controller: entry.value,
                  maxLines:
                      entry.key == 'address' || entry.key == 'footer_message'
                      ? 2
                      : 1,
                  maxLength: entry.key == 'address'
                      ? 500
                      : entry.key == 'footer_message'
                      ? 300
                      : 200,
                  decoration: InputDecoration(
                    labelText: labels[entry.key],
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: context.appColors.danger),
                ),
              ),
            FilledButton(
              onPressed: _busy ? null : _save,
              child: Text(_busy ? 'Please wait...' : 'Save receipt settings'),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: _busy
                  ? null
                  : () async {
                      try {
                        final device = await PrinterService.savedDevice();
                        if (device == null) {
                          throw StateError('Connect a printer first.');
                        }
                        await PrinterService.printTestReceipt(device);
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                ClickCircuitErrorHandler.message(e),
                              ),
                            ),
                          );
                        }
                      }
                    },
              child: const Text('Print printer test'),
            ),
          ],
        ),
      ),
    );
  }
}
