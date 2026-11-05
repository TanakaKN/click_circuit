
class PosFormatters {
  const PosFormatters._();

  /// Parses stock quantities returned as integers, decimals,
  /// or numeric strings such as "15.000".
  static int quantity(dynamic value) {
    if (value == null) return 0;

    final parsed = num.tryParse(value.toString().trim());

    if (parsed == null || !parsed.isFinite) {
      return 0;
    }

    return parsed.floor();
  }

  /// Formats whole-unit product quantities.
  static String formatQuantity(dynamic value) {
    return quantity(value).toString();
  }

  /// Parses a monetary value.
  static double money(dynamic value) {
    if (value == null) return 0.0;

    final parsed = double.tryParse(
      value.toString().trim(),
    );

    if (parsed == null || !parsed.isFinite) {
      return 0.0;
    }

    return parsed;
  }

  /// Formats money consistently with two decimal places.
  static String formatMoney(
    dynamic value, {
    String currency = 'USD',
  }) {
    return '$currency ${money(value).toStringAsFixed(2)}';
  }

  /// Formats a monetary value without the currency prefix.
  static String formatAmount(dynamic value) {
    return money(value).toStringAsFixed(2);
  }

  /// Checks whether a requested whole-unit quantity is available.
  static bool hasEnoughStock({
    required dynamic available,
    required int requested,
  }) {
    if (requested <= 0) return false;

    return quantity(available) >= requested;
  }
}
