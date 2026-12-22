import 'package:material_ui/material_ui.dart';

abstract final class Tint {
  static const background = Color(0xFF0E0E10);
  static const panel = Color(0xFF1E1E22);
  static const line = Color(0xFF3A3A40);
  static const text = Color(0xFFF4F4F5);
  static const muted = Color(0xFFA9A9B2);
  static const accent = Color(0xFFFF5A36);
  static const onAccent = Color(0xFF1C0802);
  static const good = Color(0xFF6FD39A);
  static const fair = Color(0xFFF2C14E);
  static const low = Color(0xFFFF8A70);
}

ThemeData buildTheme() => ThemeData(
  brightness: Brightness.dark,
  scaffoldBackgroundColor: Tint.background,
  colorScheme: const ColorScheme.dark(
    primary: Tint.accent,
    onPrimary: Tint.onAccent,
    secondary: Tint.accent,
    onSecondary: Tint.onAccent,
    secondaryContainer: Tint.accent,
    onSecondaryContainer: Tint.onAccent,
    surface: Tint.panel,
    onSurface: Tint.text,
    onSurfaceVariant: Tint.muted,
    outline: Tint.line,
  ),
  snackBarTheme: const SnackBarThemeData(
    backgroundColor: Tint.panel,
    contentTextStyle: TextStyle(color: Tint.text),
    behavior: SnackBarBehavior.floating,
  ),
);
