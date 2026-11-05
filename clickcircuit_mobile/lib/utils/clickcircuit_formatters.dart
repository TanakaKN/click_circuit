/// ClickCircuit-wide display formatting.
/// Display only: never use rounded values for financial calculations.
class ClickCircuitFormatters {
  const ClickCircuitFormatters._();

  static double _parse(dynamic value) {
    if (value is num) return value.toDouble();
    final cleaned = (value?.toString() ?? '').replaceAll(',', '').trim();
    return double.tryParse(cleaned) ?? 0.0;
  }

  static String _group(String value) {
    final parts = value.split('.');
    final whole = parts.first;
    final negative = whole.startsWith('-');
    final digits = negative ? whole.substring(1) : whole;
    final grouped = digits.replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'), (match) => ',');
    return '${negative ? '-' : ''}$grouped${parts.length > 1 ? '.${parts[1]}' : ''}';
  }

  /// Exactly two decimal places, including trailing zeroes.
  static String amount(dynamic value) => _group(_parse(value).toStringAsFixed(2));

  static String money(dynamic value, {String currency = 'USD'}) =>
      '$currency ${amount(value)}';

  /// Whole-unit display, rounded to nearest integer.
  static String stock(dynamic value) => _group(_parse(value).round().toString());

  static String signedStock(dynamic value) {
    final quantity = _parse(value).round();
    return '${quantity > 0 ? '+' : ''}${_group(quantity.toString())}';
  }
}
