import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

enum ClickCircuitErrorKind {
  noInternet,
  serverUnavailable,
  timeout,
  unexpected,
  sessionExpired,
  permissionDenied,
  syncDeferred,
  validation,
  localStorage,
  transactionUnknown,
}

class ClickCircuitException implements Exception {
  final ClickCircuitErrorKind kind;
  final String? businessMessage;
  final int? statusCode;

  const ClickCircuitException(
    this.kind, {
    this.businessMessage,
    this.statusCode,
  });

  @override
  String toString() =>
      businessMessage ?? ClickCircuitErrorHandler.message(this);
}

class ClickCircuitErrorHandler {
  ClickCircuitErrorHandler._();

  static const noInternetMessage =
      'No internet connection. Please check your network and try again.';
  static const serverUnavailableMessage =
      'The DewlitePOS server is temporarily unavailable. Please try again later.';
  static const timeoutMessage =
      'The connection is taking longer than expected. Please try again.';
  static const unexpectedMessage =
      'Something went wrong. Please try again or contact support.';
  static const sessionExpiredMessage =
      'Your session has expired. Please sign in again.';
  static const permissionDeniedMessage =
      'You are not authorized to perform this action.';
  static const localStorageMessage =
      'Unable to initialize local storage. Please contact DewlitePOS support.';
  static const transactionUnknownMessage =
      'We could not confirm the transaction status. Please verify the transaction before trying again.';

  static bool _dialogVisible = false;

  static bool isConnectionFailure(Object error) {
    if (error is ClickCircuitException) return false;
    final type = error.runtimeType.toString().toLowerCase();
    final text = error.toString().toLowerCase();
    return error is TimeoutException ||
        type.contains('socketexception') ||
        type.contains('clientexception') ||
        text.contains('failed host lookup') ||
        text.contains('network is unreachable') ||
        text.contains('no internet') ||
        text.contains('connection refused') ||
        text.contains('connection reset') ||
        text.contains('timed out');
  }

  static bool isSafeToQueue(Object error) {
    if (error is ClickCircuitException) {
      return error.kind == ClickCircuitErrorKind.noInternet ||
          error.kind == ClickCircuitErrorKind.serverUnavailable ||
          error.kind == ClickCircuitErrorKind.timeout;
    }
    return isConnectionFailure(error);
  }

  static bool isTransactionOutcomeUnknown(Object error) {
    if (error is! ClickCircuitException) return isConnectionFailure(error);
    return switch (error.kind) {
      ClickCircuitErrorKind.noInternet ||
      ClickCircuitErrorKind.serverUnavailable ||
      ClickCircuitErrorKind.timeout ||
      ClickCircuitErrorKind.unexpected ||
      ClickCircuitErrorKind.transactionUnknown => true,
      ClickCircuitErrorKind.validation ||
      ClickCircuitErrorKind.sessionExpired ||
      ClickCircuitErrorKind.permissionDenied ||
      ClickCircuitErrorKind.syncDeferred ||
      ClickCircuitErrorKind.localStorage => false,
    };
  }

  static String message(Object error, {ClickCircuitErrorKind? fallbackKind}) {
    log('error translated for display', error);
    if (error is ClickCircuitException) {
      return _messageForKind(error.kind, error.businessMessage);
    }

    final type = error.runtimeType.toString().toLowerCase();
    final raw = error.toString();
    final text = raw.toLowerCase();

    if (type.contains('isar') ||
        type.contains('mdbx') ||
        text.contains('isarerror') ||
        text.contains('mdbx')) {
      return localStorageMessage;
    }
    if (error is TimeoutException ||
        type.contains('timeout') ||
        text.contains('timeoutexception') ||
        text.contains('timed out')) {
      return timeoutMessage;
    }
    if (text.contains('http 401') || text.contains('status code 401')) {
      return sessionExpiredMessage;
    }
    if (text.contains('http 403') || text.contains('status code 403')) {
      return permissionDeniedMessage;
    }
    if (RegExp(r'http\s*(5\d\d)|status code\s*(5\d\d)').hasMatch(text)) {
      return serverUnavailableMessage;
    }
    if (text.contains('failed host lookup') ||
        text.contains('network is unreachable') ||
        text.contains('no internet') ||
        text.contains('name or service not known') ||
        text.contains('no address associated')) {
      return noInternetMessage;
    }
    if (text.contains('connection refused') ||
        text.contains('connection reset') ||
        text.contains('clientexception') ||
        type.contains('socketexception')) {
      return serverUnavailableMessage;
    }
    final candidate = _businessMessage(raw);
    if (candidate != null) return candidate;
    return _messageForKind(fallbackKind ?? ClickCircuitErrorKind.unexpected);
  }

  static ClickCircuitException responseException(http.Response response) {
    final statusCode = response.statusCode;
    if (statusCode >= 200 && statusCode < 300) {
      return const ClickCircuitException(ClickCircuitErrorKind.unexpected);
    }
    if (statusCode == 401) {
      return ClickCircuitException(
        ClickCircuitErrorKind.sessionExpired,
        statusCode: statusCode,
      );
    }
    if (statusCode == 403) {
      return ClickCircuitException(
        ClickCircuitErrorKind.permissionDenied,
        statusCode: statusCode,
      );
    }
    final decoded = _decodeJson(response.body);
    if (decoded is Map && decoded['code'] == 'sync_deferred_shop_closed') {
      final detail = decoded['detail']?.toString();
      return ClickCircuitException(
        ClickCircuitErrorKind.syncDeferred,
        businessMessage: detail == null || detail.isEmpty
            ? 'Synchronization is deferred because the shop is closed.'
            : 'Synchronization is deferred because the shop is closed. $detail',
        statusCode: statusCode,
      );
    }
    if (statusCode == 408) {
      return ClickCircuitException(
        ClickCircuitErrorKind.timeout,
        statusCode: statusCode,
      );
    }
    if (statusCode >= 500) {
      return ClickCircuitException(
        ClickCircuitErrorKind.serverUnavailable,
        statusCode: statusCode,
      );
    }
    final businessMessage = _collectBusinessMessage(decoded);
    return ClickCircuitException(
      ClickCircuitErrorKind.validation,
      businessMessage: businessMessage,
      statusCode: statusCode,
    );
  }

  static dynamic decodeResponse(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw responseException(response);
    }
    try {
      return jsonDecode(response.body);
    } on FormatException {
      throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
    }
  }

  static void log(String context, Object error, {StackTrace? stackTrace}) {
    debugPrint(
      'ClickCircuit $context: ${error.runtimeType} '
      '(${_diagnosticKind(error)})',
    );
    if (stackTrace != null) debugPrintStack(stackTrace: stackTrace);
  }

  static Future<void> showFailureDialog(
    BuildContext context,
    Object error, {
    Future<void> Function()? onRetry,
    ClickCircuitErrorKind? fallbackKind,
  }) async {
    if (!context.mounted || _dialogVisible) return;
    _dialogVisible = true;
    final kind = error is ClickCircuitException
        ? error.kind
        : fallbackKind ?? ClickCircuitErrorKind.unexpected;
    final title = switch (kind) {
      ClickCircuitErrorKind.noInternet => 'Connection unavailable',
      ClickCircuitErrorKind.serverUnavailable => 'Server unavailable',
      ClickCircuitErrorKind.timeout => 'Connection timed out',
      ClickCircuitErrorKind.sessionExpired => 'Session expired',
      ClickCircuitErrorKind.permissionDenied => 'Access denied',
      ClickCircuitErrorKind.syncDeferred => 'Synchronization deferred',
      ClickCircuitErrorKind.localStorage => 'Local storage unavailable',
      ClickCircuitErrorKind.transactionUnknown => 'Status not confirmed',
      ClickCircuitErrorKind.validation => 'Please check your information',
      ClickCircuitErrorKind.unexpected => 'Something went wrong',
    };
    final icon = switch (kind) {
      ClickCircuitErrorKind.noInternet ||
      ClickCircuitErrorKind.serverUnavailable ||
      ClickCircuitErrorKind.timeout => Icons.wifi_off_outlined,
      ClickCircuitErrorKind.sessionExpired => Icons.lock_outline,
      ClickCircuitErrorKind.permissionDenied => Icons.no_accounts_outlined,
      ClickCircuitErrorKind.syncDeferred => Icons.schedule_outlined,
      ClickCircuitErrorKind.localStorage => Icons.storage_outlined,
      ClickCircuitErrorKind.transactionUnknown => Icons.help_outline,
      ClickCircuitErrorKind.validation => Icons.info_outline,
      ClickCircuitErrorKind.unexpected => Icons.error_outline,
    };
    var shouldRetry = false;
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          icon: Icon(icon, size: 30),
          title: Text(title),
          content: Text(message(error, fallbackKind: fallbackKind)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Close'),
            ),
            if (onRetry != null)
              FilledButton(
                onPressed: () {
                  shouldRetry = true;
                  Navigator.of(dialogContext).pop();
                },
                child: const Text('Retry'),
              ),
          ],
        ),
      );
    } finally {
      _dialogVisible = false;
    }
    if (shouldRetry && context.mounted && onRetry != null) {
      await onRetry();
    }
  }

  static String _messageForKind(
    ClickCircuitErrorKind kind, [
    String? businessMessage,
  ]) {
    if (kind == ClickCircuitErrorKind.validation &&
        businessMessage != null &&
        _isSafeBusinessMessage(businessMessage)) {
      return businessMessage;
    }
    return switch (kind) {
      ClickCircuitErrorKind.noInternet => noInternetMessage,
      ClickCircuitErrorKind.serverUnavailable => serverUnavailableMessage,
      ClickCircuitErrorKind.timeout => timeoutMessage,
      ClickCircuitErrorKind.sessionExpired => sessionExpiredMessage,
      ClickCircuitErrorKind.permissionDenied => permissionDeniedMessage,
      ClickCircuitErrorKind.syncDeferred =>
        businessMessage ??
            'Synchronization is deferred because the shop is closed.',
      ClickCircuitErrorKind.localStorage => localStorageMessage,
      ClickCircuitErrorKind.transactionUnknown => transactionUnknownMessage,
      ClickCircuitErrorKind.unexpected ||
      ClickCircuitErrorKind.validation => unexpectedMessage,
    };
  }

  static String? _businessMessage(Object? value) {
    final decoded = value is String ? _decodeJson(value) : null;
    final structured = _collectBusinessMessage(decoded);
    if (structured != null) return structured;

    var candidate = value?.toString().trim() ?? '';
    candidate = candidate.replaceFirst(
      RegExp(r'^(Exception|StateError|ArgumentError):\s*'),
      '',
    );
    if (_isSafeBusinessMessage(candidate)) return candidate;
    return null;
  }

  static bool _isSafeBusinessMessage(String value) {
    final candidate = value.trim();
    if (candidate.isEmpty || candidate.length > 500) return false;
    if (candidate.contains('\n') ||
        candidate.contains('{') ||
        candidate.contains('}') ||
        candidate.contains('<') ||
        candidate.contains('>')) {
      return false;
    }
    return !RegExp(
      r'(traceback|stack trace|socketexception|clientexception|'
      r'timeoutexception|formatexception|isarerror|mdbx|postgres|sqlite|'
      r'integrityerror|operationalerror|psycopg|mysql|django|database error|'
      r'null check operator|'
      r'connection refused|connection reset|https?://|/api/|[a-z]:\\|'
      r'/home/|/usr/|(?:file\s+["\x27])|\.py\b|\.dart\b|'
      r'\b(?:\d{1,3}\.){3}\d{1,3}\b|'
      r'(password|token|secret|authorization)\s*[:=]\s*\S+|bearer\s+\S+|'
      r'select\s+.+\s+from|insert\s+into|update\s+\w+\s+set)',
      caseSensitive: false,
    ).hasMatch(candidate);
  }

  static dynamic _decodeJson(String value) {
    try {
      return jsonDecode(value);
    } on FormatException {
      return null;
    }
  }

  static String? _collectBusinessMessage(dynamic value) {
    final messages = <String>[];
    void visit(dynamic item) {
      if (item is String) {
        final clean = item.trim();
        if (_isSafeBusinessMessage(clean)) messages.add(clean);
      } else if (item is List) {
        for (final child in item) {
          visit(child);
        }
      } else if (item is Map) {
        for (final child in item.values) {
          visit(child);
        }
      }
    }

    visit(value);
    if (messages.isEmpty) return null;
    return messages.toSet().join('\n');
  }

  static String _diagnosticKind(Object error) {
    if (error is ClickCircuitException) {
      final statusCode = error.statusCode;
      return statusCode == null
          ? error.kind.name
          : '${error.kind.name}, HTTP $statusCode';
    }
    final text = error.toString().toLowerCase();
    if (text.contains('isarerror') || text.contains('mdbx')) {
      return 'local storage failure';
    }
    if (text.contains('failed host lookup') ||
        text.contains('network is unreachable') ||
        text.contains('no internet')) {
      return 'no internet';
    }
    if (text.contains('connection refused') ||
        text.contains('connection reset') ||
        text.contains('clientexception')) {
      return 'connection failure';
    }
    if (text.contains('formatexception')) return 'invalid response format';
    if (text.contains('http 401')) return 'http 401';
    if (text.contains('http 403')) return 'http 403';
    final statusMatch = RegExp(r'http\s*(\d{3})').firstMatch(text);
    if (statusMatch != null) return 'http ${statusMatch.group(1)}';
    return switch (error.runtimeType.toString().toLowerCase()) {
      final type when type.contains('timeout') => 'timeout',
      final type when type.contains('socket') => 'socket failure',
      final type when type.contains('clientexception') => 'http client failure',
      final type when type.contains('isar') || type.contains('mdbx') =>
        'local storage failure',
      _ => 'application failure',
    };
  }
}
