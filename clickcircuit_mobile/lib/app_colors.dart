import 'package:flutter/material.dart';

/// Semantic colours that differ between the Light and Dark appearance.
/// Light values are the original DewLitePOS colours, so Light mode is
/// visually unchanged. Dark values keep the same meaning (green = positive,
/// red = negative, amber = caution) with enough contrast on dark surfaces.
@immutable
class AppColors extends ThemeExtension<AppColors> {
  final Color ink;
  final Color muted;
  final Color surface;
  final Color surfaceAlt;
  final Color background;
  final Color border;
  final Color primary;
  final Color success;
  final Color warning;
  final Color danger;
  final Color blueTint;
  final Color greenTint;
  final Color redTint;
  final Color amberTint;

  const AppColors({
    required this.ink,
    required this.muted,
    required this.surface,
    required this.surfaceAlt,
    required this.background,
    required this.border,
    required this.primary,
    required this.success,
    required this.warning,
    required this.danger,
    required this.blueTint,
    required this.greenTint,
    required this.redTint,
    required this.amberTint,
  });

  static const light = AppColors(
    ink: Color(0xFF172033),
    muted: Color(0xFF667085),
    surface: Colors.white,
    surfaceAlt: Color(0xFFF5F7FB),
    background: Color(0xFFF5F7FB),
    border: Color(0xFFE7EBF3),
    primary: Color(0xFF155EEF),
    success: Color(0xFF067647),
    warning: Color(0xFFB54708),
    danger: Color(0xFFB42318),
    blueTint: Color(0xFFEAF0FF),
    greenTint: Color(0xFFE5F7ED),
    redTint: Color(0xFFFFE9E7),
    amberTint: Color(0xFFFFF7E6),
  );

  static const dark = AppColors(
    ink: Color(0xFFE6EBF2),
    muted: Color(0xFFA3B0C2),
    surface: Color(0xFF1B2636),
    surfaceAlt: Color(0xFF223046),
    background: Color(0xFF121A27),
    border: Color(0xFF32425A),
    primary: Color(0xFF7FA8FF),
    success: Color(0xFF4CC38A),
    warning: Color(0xFFF2B35A),
    danger: Color(0xFFFF8B80),
    blueTint: Color(0xFF1F3158),
    greenTint: Color(0xFF173A2A),
    redTint: Color(0xFF442426),
    amberTint: Color(0xFF3B3018),
  );

  @override
  AppColors copyWith({
    Color? ink,
    Color? muted,
    Color? surface,
    Color? surfaceAlt,
    Color? background,
    Color? border,
    Color? primary,
    Color? success,
    Color? warning,
    Color? danger,
    Color? blueTint,
    Color? greenTint,
    Color? redTint,
    Color? amberTint,
  }) => AppColors(
    ink: ink ?? this.ink,
    muted: muted ?? this.muted,
    surface: surface ?? this.surface,
    surfaceAlt: surfaceAlt ?? this.surfaceAlt,
    background: background ?? this.background,
    border: border ?? this.border,
    primary: primary ?? this.primary,
    success: success ?? this.success,
    warning: warning ?? this.warning,
    danger: danger ?? this.danger,
    blueTint: blueTint ?? this.blueTint,
    greenTint: greenTint ?? this.greenTint,
    redTint: redTint ?? this.redTint,
    amberTint: amberTint ?? this.amberTint,
  );

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      ink: mix(ink, other.ink),
      muted: mix(muted, other.muted),
      surface: mix(surface, other.surface),
      surfaceAlt: mix(surfaceAlt, other.surfaceAlt),
      background: mix(background, other.background),
      border: mix(border, other.border),
      primary: mix(primary, other.primary),
      success: mix(success, other.success),
      warning: mix(warning, other.warning),
      danger: mix(danger, other.danger),
      blueTint: mix(blueTint, other.blueTint),
      greenTint: mix(greenTint, other.greenTint),
      redTint: mix(redTint, other.redTint),
      amberTint: mix(amberTint, other.amberTint),
    );
  }
}

extension AppColorsContext on BuildContext {
  /// Falls back to the Light palette when the theme has no [AppColors].
  AppColors get appColors =>
      Theme.of(this).extension<AppColors>() ?? AppColors.light;
}
