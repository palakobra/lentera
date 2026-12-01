import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Palet warna hangat: krem/ivory dengan aksen terakota.
class AppColors {
  const AppColors({
    required this.bg,
    required this.surface,
    required this.surfaceAlt,
    required this.border,
    required this.text,
    required this.textMuted,
    required this.accent,
    required this.accentSoft,
    required this.userBubble,
    required this.codeBg,
    required this.danger,
    required this.inlineCode,
    required this.inlineCodeBg,
  });

  final Color bg;
  final Color surface;
  final Color surfaceAlt;
  final Color border;
  final Color text;
  final Color textMuted;
  final Color accent;
  final Color accentSoft;
  final Color userBubble;
  final Color codeBg;
  final Color danger;
  final Color inlineCode;
  final Color inlineCodeBg;

  static const light = AppColors(
    bg: Color(0xFFF5F4ED),
    surface: Color(0xFFFFFFFF),
    surfaceAlt: Color(0xFFF0EEE6),
    border: Color(0xFFE2DFD3),
    text: Color(0xFF2B2A26),
    textMuted: Color(0xFF75716A),
    accent: Color(0xFFC96442),
    accentSoft: Color(0xFFF4E1D8),
    userBubble: Color(0xFFE9E6DB),
    codeBg: Color(0xFFEFEDE5),
    danger: Color(0xFFB3261E),
    inlineCode: Color(0xFFB5452F),
    inlineCodeBg: Color(0xFFECE9E0),
  );

  // Diukur dari screenshot Claude mode gelap.
  static const dark = AppColors(
    bg: Color(0xFF151515),
    surface: Color(0xFF212121),
    surfaceAlt: Color(0xFF1A1A19),
    border: Color(0xFF383838),
    text: Color(0xFFE5E4E1),
    textMuted: Color(0xFF9B9A98),
    accent: Color(0xFFD97757),
    accentSoft: Color(0xFF3A2820),
    userBubble: Color(0xFF262625),
    codeBg: Color(0xFF1A1A19),
    danger: Color(0xFFF2B8B5),
    inlineCode: Color(0xFFEC7E7E),
    inlineCodeBg: Color(0xFF212121),
  );

  static AppColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;
}

/// Font serif lokal (folder fonts/). Ukuran >= 20 memakai varian Display.
TextStyle serifStyle({
  double size = 16.5,
  FontWeight weight = FontWeight.w400,
  Color? color,
  double height = 1.6,
}) =>
    TextStyle(
      fontFamily: size >= 20 ? 'AnthropicSerifDisplay' : 'AnthropicSerif',
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: height,
    );

TextStyle sansStyle({
  double size = 15,
  FontWeight weight = FontWeight.w400,
  Color? color,
  double height = 1.45,
}) =>
    GoogleFonts.inter(
        fontSize: size, fontWeight: weight, color: color, height: height);

TextStyle monoStyle({double size = 13.5, Color? color}) =>
    GoogleFonts.jetBrainsMono(fontSize: size, color: color, height: 1.5);

ThemeData buildTheme(Brightness brightness) {
  final c = brightness == Brightness.dark ? AppColors.dark : AppColors.light;
  final base = ThemeData(brightness: brightness, useMaterial3: true);
  final textTheme = GoogleFonts.interTextTheme(base.textTheme)
      .apply(bodyColor: c.text, displayColor: c.text);

  final scheme = ColorScheme.fromSeed(
    seedColor: c.accent,
    brightness: brightness,
  ).copyWith(
    primary: c.accent,
    onPrimary: Colors.white,
    surface: c.bg,
    onSurface: c.text,
    outline: c.border,
    error: c.danger,
  );

  final fieldBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide(color: c.border),
  );

  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: c.bg,
    textTheme: textTheme,
    dividerColor: c.border,
    appBarTheme: AppBarTheme(
      backgroundColor: c.bg,
      foregroundColor: c.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
      titleTextStyle: serifStyle(size: 18, weight: FontWeight.w600, color: c.text),
    ),
    drawerTheme: DrawerThemeData(backgroundColor: c.surfaceAlt),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: c.bg),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.text,
      contentTextStyle: sansStyle(color: c.bg, size: 14),
      behavior: SnackBarBehavior.floating,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surface,
      border: fieldBorder,
      enabledBorder: fieldBorder,
      focusedBorder: fieldBorder.copyWith(
          borderSide: BorderSide(color: c.accent, width: 1.4)),
      labelStyle: sansStyle(color: c.textMuted, size: 14),
      hintStyle: sansStyle(color: c.textMuted, size: 14),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: c.accent),
  );
}
