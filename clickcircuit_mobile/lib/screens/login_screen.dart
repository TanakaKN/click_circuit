import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_error_handler.dart';
import '../services/appearance_controller.dart';
import '../services/local_auth_service.dart';
import '../services/offline_store.dart';
import '../services/platform_admin_api.dart';
import '../services/printer_service.dart';
import 'platform_admin_dashboard.dart';
import 'shop_owner_dashboard.dart';
import 'teller_dashboard.dart';

class LoginScreen extends StatefulWidget {
  final bool localStorageUnavailable;

  const LoginScreen({super.key, this.localStorageUnavailable = false});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  static const Color primaryBlue = Color(0xFF155EEF);

  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _loading = false;
  bool _showPassword = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(PrinterService.signOut());
    // Every logout returns here: drop the signed-in appearance (saved Shop
    // Owner preferences stay in storage) and show the Light login screen.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => AppearanceController.instance.endSession(),
    );
    if (widget.localStorageUnavailable) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_showLocalStorageFailure());
      });
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return value;
    }

    if (value is Map) {
      return value.map((key, value) => MapEntry(key.toString(), value));
    }

    return <String, dynamic>{};
  }

  String _string(dynamic value) {
    return value?.toString().trim() ?? '';
  }

  bool _isTrue(dynamic value) {
    if (value == true || value == 1) return true;

    final text = _string(value).toLowerCase();

    return text == 'true' || text == 'yes' || text == '1';
  }

  String _normaliseRole(String role) {
    return role.toLowerCase().replaceAll(RegExp(r'[\s_-]'), '');
  }

  String _errorMessage(Object error) {
    return ClickCircuitErrorHandler.message(error);
  }

  Future<void> _showLocalStorageFailure() async {
    if (!mounted) return;
    await ClickCircuitErrorHandler.showFailureDialog(
      context,
      const ClickCircuitException(ClickCircuitErrorKind.localStorage),
      onRetry: _retryLocalStorage,
    );
  }

  Future<void> _retryLocalStorage() async {
    try {
      await OfflineStore.initialize();
    } catch (error, stackTrace) {
      ClickCircuitErrorHandler.log(
        'local storage retry failed',
        error,
        stackTrace: stackTrace,
      );
      if (mounted) await _showLocalStorageFailure();
    }
  }

  String _branchIdFrom(
    Map<String, dynamic> user,
    Map<String, dynamic> response,
  ) {
    final branch = user['branch'];

    if (branch is Map) {
      final id = _string(branch['id'] ?? branch['branch_id']);

      if (id.isNotEmpty) return id;
    }

    final responseBranch = response['branch'];

    if (responseBranch is Map) {
      final id = _string(responseBranch['id'] ?? responseBranch['branch_id']);

      if (id.isNotEmpty) return id;
    }

    return _string(
      user['branch_id'] ??
          (branch is Map ? null : branch) ??
          response['branch_id'] ??
          (responseBranch is Map ? null : responseBranch),
    );
  }

  String _branchNameFrom(
    Map<String, dynamic> user,
    Map<String, dynamic> response,
  ) {
    final branch = _asMap(user['branch']);
    final responseBranch = _asMap(response['branch']);

    final name = _string(
      branch['name'] ??
          user['branch_name'] ??
          responseBranch['name'] ??
          response['branch_name'],
    );

    return name.isEmpty ? 'My Branch' : name;
  }

  Future<void> _login() async {
    if (_loading) return;

    if (!_formKey.currentState!.validate()) return;

    FocusScope.of(context).unfocus();

    setState(() {
      _loading = true;
      _error = null;
    });

    final username = _usernameController.text.trim();
    final password = _passwordController.text;

    try {
      final response = await PlatformAdminApi.login(
        username: username,
        password: password,
      );

      if (!mounted) return;

      final responseData = _asMap(response['data']);

      var user = _asMap(response['user']);

      if (user.isEmpty) {
        user = _asMap(responseData['user']);
      }

      final mustChangePassword =
          _isTrue(response['must_change_password']) ||
          _isTrue(response['requires_password_change']) ||
          _isTrue(response['first_login']) ||
          _isTrue(responseData['must_change_password']) ||
          _isTrue(user['must_change_password']) ||
          _isTrue(user['requires_password_change']);

      if (mustChangePassword) {
        setState(() => _loading = false);

        await _openFirstPasswordChange(
          username: username,
          currentPassword: password,
        );

        return;
      }

      final token = _string(
        response['token'] ??
            response['auth_token'] ??
            response['key'] ??
            responseData['token'],
      );

      if (token.isEmpty) {
        throw Exception('The server did not return a login token.');
      }

      var role = _string(
        user['role'] ?? response['role'] ?? responseData['role'],
      );

      Map<String, dynamic> currentUserResponse = {};

      if (role.isEmpty ||
          _normaliseRole(role) == 'branchmanager' ||
          _normaliseRole(role) == 'teller') {
        currentUserResponse = await PlatformAdminApi.getCurrentUser(
          token: token,
        );

        if (!mounted) return;

        final currentUser = _asMap(currentUserResponse['user']);

        user = {
          ...user,
          ...(currentUser.isNotEmpty ? currentUser : currentUserResponse),
        };

        if (role.isEmpty) {
          role = _string(user['role']);
        }
      }

      user = {...user, 'role': role};
      try {
        await LocalAuthService.cacheOnlineAccount(
          username: username,
          password: password,
          token: token,
          user: user,
        );
      } catch (error, stackTrace) {
        ClickCircuitErrorHandler.log(
          'offline credential cache could not be updated',
          error,
          stackTrace: stackTrace,
        );
      }

      if (!mounted) return;

      await _navigateByRole(
        token: token,
        role: role,
        user: user,
        loginResponse: response,
        currentUserResponse: currentUserResponse,
      );
    } catch (error) {
      if (!mounted) return;

      Object displayError = error;
      if (ClickCircuitErrorHandler.isConnectionFailure(error)) {
        try {
          final localUser = await LocalAuthService.authenticateOffline(
            username: username,
            password: password,
          );
          final cachedToken = localUser == null
              ? null
              : await LocalAuthService.tokenFor(username);
          if (localUser != null && cachedToken != null) {
            setState(() => _loading = false);
            await _navigateByRole(
              token: cachedToken,
              role: localUser.role,
              user: {
                'username': localUser.username,
                'role': localUser.role,
                'branch_id': localUser.branchId,
                'branch_name': localUser.branchName,
                'shop_id': localUser.shopId,
              },
              loginResponse: const {},
              currentUserResponse: const {},
            );
            return;
          }
        } catch (offlineError) {
          displayError = offlineError;
        }
      }

      if (!mounted) return;
      final displayMessage = _errorMessage(displayError);
      final localStorageFailure =
          displayMessage == ClickCircuitErrorHandler.localStorageMessage;
      final connectionFailure =
          displayMessage == ClickCircuitErrorHandler.noInternetMessage ||
          displayMessage == ClickCircuitErrorHandler.serverUnavailableMessage ||
          displayMessage == ClickCircuitErrorHandler.timeoutMessage;
      setState(() {
        _error = displayMessage;
      });
      if (connectionFailure || localStorageFailure) {
        final fallbackKind = localStorageFailure
            ? ClickCircuitErrorKind.localStorage
            : displayMessage == ClickCircuitErrorHandler.noInternetMessage
            ? ClickCircuitErrorKind.noInternet
            : displayMessage == ClickCircuitErrorHandler.timeoutMessage
            ? ClickCircuitErrorKind.timeout
            : ClickCircuitErrorKind.serverUnavailable;
        unawaited(
          ClickCircuitErrorHandler.showFailureDialog(
            context,
            displayError,
            fallbackKind: fallbackKind,
            onRetry: localStorageFailure ? _retryLocalStorage : _login,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _navigateByRole({
    required String token,
    required String role,
    required Map<String, dynamic> user,
    required Map<String, dynamic> loginResponse,
    required Map<String, dynamic> currentUserResponse,
  }) async {
    final normalisedRole = _normaliseRole(role);

    // Only a Shop Owner session may restore a saved (possibly Dark)
    // appearance; Tellers and every other role are forced to Light.
    await AppearanceController.instance.startSession(
      isShopOwner: normalisedRole == 'shopowner',
      username: _string(user['username']).isNotEmpty
          ? _string(user['username'])
          : _usernameController.text,
      userId: _string(user['id']),
    );
    if (!mounted) return;

    if (normalisedRole == 'shopowner') {
      _startPrinterReconnection();
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => ShopOwnerDashboard(initialToken: token),
        ),
      );
      return;
    }

    if (normalisedRole == 'branchmanager') {
      setState(() {
        _error =
            'Branch Manager access has been retired. Please contact your Shop Owner.';
      });
      return;
    }

    if (normalisedRole == 'teller') {
      var branchId = _branchIdFrom(user, currentUserResponse);
      if (branchId.isEmpty) {
        branchId = _branchIdFrom(user, loginResponse);
      }
      if (branchId.isEmpty) {
        setState(() {
          _error =
              'Your account is authenticated, but no branch is assigned. Contact your shop owner.';
        });
        return;
      }

      var branchName = _branchNameFrom(user, currentUserResponse);
      if (branchName == 'My Branch') {
        branchName = _branchNameFrom(user, loginResponse);
      }

      _startPrinterReconnection();
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (dashboardContext) => TellerDashboard(
            token: token,
            branchId: branchId,
            branchName: branchName,
            onLogout: () {
              Navigator.of(dashboardContext).pushAndRemoveUntil(
                MaterialPageRoute<void>(builder: (_) => const LoginScreen()),
                (route) => false,
              );
            },
          ),
        ),
      );
      return;
    }

    if (normalisedRole == 'platformadmin') {
      _startPrinterReconnection();
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => PlatformAdminDashboard(initialToken: token),
        ),
      );
      return;
    }

    setState(() {
      _error = role.isEmpty
          ? 'The server did not return an account role.'
          : 'Unsupported account role: $role';
    });
  }

  void _startPrinterReconnection() {
    final messenger = ScaffoldMessenger.maybeOf(context);
    PrinterService.startAfterLogin(
      onNoPrinter: () {
        if (messenger == null || !messenger.mounted) return;
        messenger.showSnackBar(
          const SnackBar(
            content: Text('No Bluetooth printer found.'),
            duration: Duration(seconds: 2),
          ),
        );
      },
    );
  }

  Future<void> _openFirstPasswordChange({
    required String username,
    required String currentPassword,
  }) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => _FirstPasswordChangePage(
          username: username,
          currentPassword: currentPassword,
        ),
      ),
    );

    if (!mounted) return;

    _passwordController.clear();

    if (changed == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Password changed successfully. '
            'Please sign in using your new password.',
          ),
          backgroundColor: Color(0xFF067647),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FB),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                elevation: 0,
                color: Colors.white,
                child: Padding(
                  padding: const EdgeInsets.all(26),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Image.asset(
                          'assets/images/dewlitepos_icon.png',
                          width: 72,
                          height: 72,
                          semanticLabel: 'DewLitePOS logo',
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'DewLitePOS',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Inventory, Sales & Business Management',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey),
                        ),
                        const SizedBox(height: 28),
                        const Text(
                          'Sign in',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _usernameController,
                          enabled: !_loading,
                          decoration: const InputDecoration(
                            labelText: 'Username',
                            prefixIcon: Icon(Icons.person_outline),
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return 'Enter your username.';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _passwordController,
                          enabled: !_loading,
                          obscureText: !_showPassword,
                          onFieldSubmitted: (_) => _login(),
                          decoration: InputDecoration(
                            labelText: 'Password',
                            prefixIcon: const Icon(Icons.lock_outline),
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              onPressed: () {
                                setState(() {
                                  _showPassword = !_showPassword;
                                });
                              },
                              icon: Icon(
                                _showPassword
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                              ),
                            ),
                          ),
                          validator: (value) {
                            if (value == null || value.isEmpty) {
                              return 'Enter your password.';
                            }
                            return null;
                          },
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 16),
                          Text(
                            _error!,
                            style: const TextStyle(color: Color(0xFFB42318)),
                          ),
                        ],
                        const SizedBox(height: 24),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: primaryBlue,
                            minimumSize: const Size.fromHeight(48),
                          ),
                          onPressed: _loading ? null : _login,
                          child: _loading
                              ? const SizedBox(
                                  height: 22,
                                  width: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text('Sign In'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FirstPasswordChangePage extends StatefulWidget {
  final String username;
  final String currentPassword;

  const _FirstPasswordChangePage({
    required this.username,
    required this.currentPassword,
  });

  @override
  State<_FirstPasswordChangePage> createState() =>
      _FirstPasswordChangePageState();
}

class _FirstPasswordChangePageState extends State<_FirstPasswordChangePage> {
  final _formKey = GlobalKey<FormState>();

  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  bool _loading = false;
  bool _showNewPassword = false;
  bool _showConfirmPassword = false;

  String? _error;

  @override
  void dispose() {
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_loading) return;

    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      await PlatformAdminApi.changeFirstPassword(
        username: widget.username,
        currentPassword: widget.currentPassword,
        newPassword: _newPasswordController.text,
        confirmPassword: _confirmPasswordController.text,
      );

      if (!mounted) return;

      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;

      setState(() => _error = ClickCircuitErrorHandler.message(error));
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Change Password')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Icon(
                          Icons.lock_reset,
                          size: 52,
                          color: Color(0xFF155EEF),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Create a new password',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          'You must change your temporary '
                          'password before continuing.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 22),
                        TextFormField(
                          controller: _newPasswordController,
                          obscureText: !_showNewPassword,
                          decoration: InputDecoration(
                            labelText: 'New password',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              onPressed: () {
                                setState(() {
                                  _showNewPassword = !_showNewPassword;
                                });
                              },
                              icon: Icon(
                                _showNewPassword
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                              ),
                            ),
                          ),
                          validator: (value) {
                            if (value == null || value.length < 8) {
                              return 'Use at least 8 characters.';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _confirmPasswordController,
                          obscureText: !_showConfirmPassword,
                          decoration: InputDecoration(
                            labelText: 'Confirm new password',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              onPressed: () {
                                setState(() {
                                  _showConfirmPassword = !_showConfirmPassword;
                                });
                              },
                              icon: Icon(
                                _showConfirmPassword
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                              ),
                            ),
                          ),
                          validator: (value) {
                            if (value != _newPasswordController.text) {
                              return 'Passwords do not match.';
                            }
                            return null;
                          },
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 16),
                          Text(
                            _error!,
                            style: const TextStyle(color: Color(0xFFB42318)),
                          ),
                        ],
                        const SizedBox(height: 22),
                        FilledButton(
                          onPressed: _loading ? null : _submit,
                          child: _loading
                              ? const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Change Password'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
