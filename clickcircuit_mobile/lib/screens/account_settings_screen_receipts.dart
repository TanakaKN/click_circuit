import 'package:flutter/material.dart';

import '../services/app_error_handler.dart';

import '../services/platform_admin_api.dart';
import '../services/local_auth_service.dart';
import 'printer_settings_screen.dart';
import 'receipt_configuration_screen.dart';

class AccountSettingsScreen extends StatelessWidget {
  final String token;
  final String? receiptBranchId;

  const AccountSettingsScreen({
    super.key,
    required this.token,
    this.receiptBranchId,
  });

  Future<void> _changePassword(BuildContext context) async {
    final values = await showDialog<List<String>>(
      context: context,
      builder: (_) => const _ChangePasswordDialog(),
    );
    if (values == null || !context.mounted) return;
    try {
      await PlatformAdminApi.changePassword(
        token: token,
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
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Password changed successfully.')),
        );
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ClickCircuitErrorHandler.message(error))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (receiptBranchId != null && receiptBranchId!.isNotEmpty)
          Card(
            child: ListTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: const Text('Receipt configuration'),
              subtitle: const Text(
                'Business header, branch details and footer',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ReceiptConfigurationScreen(
                    token: token,
                    branchId: receiptBranchId!,
                  ),
                ),
              ),
            ),
          ),
        Card(
          elevation: 0,
          child: ListTile(
            leading: const Icon(Icons.lock_outline),
            title: const Text('Change password'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _changePassword(context),
          ),
        ),
        Card(
          elevation: 0,
          child: ListTile(
            leading: const Icon(Icons.print_outlined),
            title: const Text('Bluetooth printer'),
            subtitle: const Text('Search, connect and test receipts'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const PrinterSettingsScreen(),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ChangePasswordDialog extends StatefulWidget {
  const _ChangePasswordDialog();

  @override
  State<_ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<_ChangePasswordDialog> {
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
                  labelText: 'Confirm password',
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
