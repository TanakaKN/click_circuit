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

  bool _loading = false;
  bool _registering = false;
  bool _changingUsername = false;
  bool _changingPassword = false;

  final Set<String> _changingShopIds = {};
  final Set<String> _archivingShopIds = {};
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
      ]);

      if (!mounted) return;

      setState(() {
        _shops = _asMapList(results[0]['shops']);
        _owners = _asMapList(results[1]['owners']);
        _auditLogs = _asMapList(results[2]['audit_logs']);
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
                    Icon(Icons.person_outline, color: Color(0xFF155EEF)),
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
                    Icon(Icons.lock_outline, color: Color(0xFF155EEF)),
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
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _handleBack();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: _selectedPage == 0
                ? 'Back / sign out'
                : 'Back to dashboard',
            onPressed: _handleBack,
            icon: const Icon(Icons.arrow_back),
          ),
          title: const Text(
            'ClickCircuit',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          actions: [
            IconButton(
              tooltip: 'Branch expansion approvals',
              onPressed: _token.isEmpty
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => BranchLicensingScreen(
                          token: _token,
                          platformAdmin: true,
                        ),
                      ),
                    ),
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
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _pageTitle,
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF172033),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Platform administration',
                style: TextStyle(color: Colors.grey),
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
              if (_selectedPage == 3) _buildAuditPage(),
              if (_selectedPage == 4) _buildSettingsPage(),
            ],
          ),
        ),
      ),
    );
  }

  String get _pageTitle => const [
    'Overview',
    'Shops',
    'Shop owners',
    'Audit logs',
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
              colors: [Color(0xFF155EEF), Color(0xFF1849A9)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(20),
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'WELCOME BACK',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4,
                ),
              ),
              SizedBox(height: 8),
              Text(
                'Platform overview',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 25,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: 6),
              Text(
                'Manage shops, owner accounts and platform activity from one place.',
                style: TextStyle(color: Colors.white70, height: 1.4),
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        _sectionHeader('Manage your platform'),
        const SizedBox(height: 6),
        const Text(
          'Choose a section to continue.',
          style: TextStyle(color: Colors.grey),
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
                  description: 'Register shops and manage their status.',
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
                  title: 'Audit logs',
                  description: 'Review recorded platform activity.',
                  icon: Icons.history_rounded,
                  width: width,
                  onTap: () => _selectPage(3),
                ),
                _featureCard(
                  title: 'Settings',
                  description: 'Manage your username, password and session.',
                  icon: Icons.settings_outlined,
                  width: width,
                  onTap: () => _selectPage(4),
                ),
              ],
            );
          },
        ),
      ],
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
                    color: const Color(0xFFEAF0FF),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(icon, color: const Color(0xFF155EEF), size: 26),
                ),
                const SizedBox(height: 18),
                Text(
                  title,
                  style: const TextStyle(
                    color: Color(0xFF172033),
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
                        color: Color(0xFF155EEF),
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                    SizedBox(width: 5),
                    Icon(
                      Icons.arrow_forward_rounded,
                      color: Color(0xFF155EEF),
                      size: 16,
                    ),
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
                _formField(
                  _shopCodeController,
                  'Shop code *',
                  hint: 'e.g. HARARE001',
                ),
                _formField(_shopNameController, 'Shop name *'),
                _formField(_ownerUsernameController, 'Owner username *'),
                _formField(_phoneController, 'Phone number'),
                _formField(_emailController, 'Email address'),
                _formField(_addressController, 'Physical address'),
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
        _sectionHeader('Registered shops (${_shops.length})'),
        const SizedBox(height: 12),
        if (_shops.isEmpty)
          _emptyPanel('No shops found.')
        else
          ..._shops.map(_shopCard),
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
                backgroundColor: Color(0xFFEAF0FF),
                child: Icon(Icons.store_outlined, color: Color(0xFF155EEF)),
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Shop owners (${_owners.length})'),
        const SizedBox(height: 12),
        if (_owners.isEmpty)
          _emptyPanel('No shop owners loaded yet.')
        else
          ..._owners.map((owner) {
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Audit logs (${_auditLogs.length})'),
        const SizedBox(height: 12),
        if (_auditLogs.isEmpty)
          _emptyPanel('No audit records loaded yet.')
        else
          ..._auditLogs.map((log) {
            return Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                leading: const Icon(Icons.history, color: Color(0xFF155EEF)),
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
        color: Color(0xFF172033),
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
