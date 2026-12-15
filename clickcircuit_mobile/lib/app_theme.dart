import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_colors.dart';

/// Bundled font family (assets/fonts, registered in pubspec.yaml). The app
/// never relies on the platform's preferred font.
const String kAppFontFamily = 'Roboto';

const double kMinTextScale = 1.0;
const double kMaxTextScale = 1.15;

const List<DeviceOrientation> kAllowedOrientations = [
  DeviceOrientation.portraitUp,
];

/// Locks the app to portrait. Safe to call repeatedly.
Future<void> lockPortraitOrientation() =>
    SystemChrome.setPreferredOrientations(kAllowedOrientations);

/// Applies the controlled text-scaling policy: honours system text size
/// between [kMinTextScale] and [kMaxTextScale] so layouts never overflow.
Widget applyTextScalePolicy(BuildContext context, Widget? child) {
  final mediaQuery = MediaQuery.of(context);
  return MediaQuery(
    data: mediaQuery.copyWith(
      textScaler: mediaQuery.textScaler.clamp(
        minScaleFactor: kMinTextScale,
        maxScaleFactor: kMaxTextScale,
      ),
    ),
    child: child ?? const SizedBox.shrink(),
  );
}

ThemeData buildAppTheme() {
  const primaryBlue = Color(0xFF315A88);
  const accentOrange = Color(0xFFCF7B32);
  const ink = Color(0xFF172033);
  const surfaceBorder = Color(0xFFE4E8EF);

  return ThemeData(
    useMaterial3: true,
    fontFamily: kAppFontFamily,
    extensions: const [AppColors.light],
    colorScheme: ColorScheme.fromSeed(
      seedColor: primaryBlue,
      primary: primaryBlue,
      secondary: accentOrange,
    ),
    scaffoldBackgroundColor: const Color(0xFFF6F7F9),
    cardTheme: CardThemeData(
      color: Colors.white,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: surfaceBorder),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: surfaceBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: surfaceBorder),
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.white,
      foregroundColor: ink,
      elevation: 0,
      centerTitle: false,
    ),
  );
}

/// Dark appearance (Shop Owner only). Uses lifted navy surfaces rather than
/// pure black, with the brand blue/teal/gold accents kept as light tints.
ThemeData buildAppDarkTheme() {
  const c = AppColors.dark;
  const background = Color(0xFF121A27);
  const accentGold = Color(0xFFE0B35C);

  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF315A88),
        brightness: Brightness.dark,
      ).copyWith(
        primary: c.primary,
        onPrimary: const Color(0xFF0B1730),
        secondary: accentGold,
        tertiary: const Color(0xFF4FC3B5),
        surface: c.surface,
        onSurface: c.ink,
        onSurfaceVariant: c.muted,
        outline: c.border,
        outlineVariant: c.border,
        error: c.danger,
        surfaceContainerHighest: c.surfaceAlt,
        surfaceContainerHigh: c.surfaceAlt,
        surfaceContainer: c.surface,
        surfaceContainerLow: c.surface,
        surfaceContainerLowest: background,
      );
  final outline = OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: BorderSide(color: c.border),
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    fontFamily: kAppFontFamily,
    extensions: const [AppColors.dark],
    colorScheme: scheme,
    scaffoldBackgroundColor: background,
    canvasColor: c.surface,
    dividerColor: c.border,
    dividerTheme: DividerThemeData(color: c.border),
    cardTheme: CardThemeData(
      color: c.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.border),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surfaceAlt,
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: BorderSide(color: c.primary, width: 1.5),
      ),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: c.surface,
      foregroundColor: c.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
    ),
    drawerTheme: DrawerThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: c.blueTint,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surfaceAlt,
      surfaceTintColor: Colors.transparent,
    ),
    listTileTheme: ListTileThemeData(iconColor: c.muted, textColor: c.ink),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.surfaceAlt,
      contentTextStyle: TextStyle(color: c.ink),
    ),
  );
}