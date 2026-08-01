import 'package:flutter/material.dart';

/// Visual theme.
///
/// Dark-first, because the app is mostly a chat surface and MiniClosedAI's web
/// UI is dark. Both themes are built and the system setting picks between them.
///
/// Deliberately conservative about which APIs it touches. Flutter's theming
/// surface churns faster than anything else in the framework — `CardTheme` vs
/// `CardThemeData`, `withOpacity` vs `withValues`, and the `surfaceContainer*`
/// colour roles have all changed shape in recent releases. Since this file was
/// written without a compiler, it sticks to members that have been stable for
/// years and uses explicit colour literals rather than the newest scheme roles.
/// If you later pin a known Flutter version, this is a safe place to modernise.
class AppTheme {
  const AppTheme._();

  static const Color _seed = Color(0xFF6B8AFD);

  // Dark surfaces, chosen to sit close to the web UI's palette.
  static const Color _darkBackground = Color(0xFF101216);
  static const Color _darkSurface = Color(0xFF181B22);
  static const Color _darkField = Color(0xFF1C2029);

  static ThemeData get dark => _build(Brightness.dark);
  static ThemeData get light => _build(Brightness.light);

  static ThemeData _build(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _seed,
      brightness: brightness,
    );
    final isDark = brightness == Brightness.dark;

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: isDark ? _darkBackground : scheme.surface,
      appBarTheme: AppBarTheme(
        backgroundColor: isDark ? _darkSurface : scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        centerTitle: false,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? _darkField : const Color(0xFFF1F2F6),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
    );
  }

  /// Surface colour for cards and bubbles, matched to the active brightness.
  static Color panel(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? _darkSurface
          : const Color(0xFFF3F4F8);
}

/// Semantic colours for connection-check rows and inline status.
class StatusColors {
  const StatusColors._();

  static Color ok(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF6BD79A)
          : const Color(0xFF1F7A48);

  static Color warning(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFFE8C468)
          : const Color(0xFF8A6100);

  static Color failed(BuildContext context) =>
      Theme.of(context).colorScheme.error;

  static Color info(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface;
}
