import 'dart:ui';
import 'package:flutter/cupertino.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// CloudShelf Design System dual-theme (Dark / Light) & bilingual helper for MeshImage mobile client.
class IOSTheme {
  static const String _keyDark = 'meshimage_theme_dark';
  static const String _keyEn = 'meshimage_lang_en';

  static final ValueNotifier<bool> darkMode = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> isEnglish = ValueNotifier<bool>(false);

  static bool get isDark => darkMode.value;
  static bool get isEn => isEnglish.value;

  static String tr(String zh, String en) => isEn ? en : zh;

  static Future<void> loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    darkMode.value = prefs.getBool(_keyDark) ?? true;
    isEnglish.value = prefs.getBool(_keyEn) ?? false;
  }

  static Future<void> toggleDarkMode() async {
    final next = !darkMode.value;
    darkMode.value = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyDark, next);
  }

  static Future<void> toggleLanguage() async {
    final next = !isEnglish.value;
    isEnglish.value = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyEn, next);
  }

  static Color get bgBase => isDark ? const Color(0xFF0F1117) : const Color(0xFFF4F6FB);
  static Color get bgPanel => isDark ? const Color(0xFF151822) : const Color(0xFFFFFFFF);
  static Color get bgElev => isDark ? const Color(0xFF1C2030) : const Color(0xFFFFFFFF);
  static Color get bgHover => isDark ? const Color(0xFF232838) : const Color(0xFFEBF0FA);
  static Color get bgActive => isDark ? const Color(0xFF2A3046) : const Color(0xFFE0E7F7);
  static Color get border => isDark ? const Color(0xFF272C3C) : const Color(0xFFE2E8F0);
  static Color get borderStrong => isDark ? const Color(0xFF363C50) : const Color(0xFFCBD5E1);
  static Color get textPrimary => isDark ? const Color(0xFFE7EAF2) : const Color(0xFF0F172A);
  static Color get textDim => isDark ? const Color(0xFF99A1B7) : const Color(0xFF475569);
  static Color get textFaint => isDark ? const Color(0xFF6B7389) : const Color(0xFF94A3B8);
  static Color get barBackground => isDark ? const Color(0xE6151822) : const Color(0xE6FFFFFF);

  static const Color accentBlue = Color(0xFF5B8CFF);
  static const Color accentPurple = Color(0xFF8B6BFF);
  static const Color archiveAmber = Color(0xFFD29922);
  static const Color okGreen = Color(0xFF3FB950);
  static const Color dangerRed = Color(0xFFF85149);

  static CupertinoThemeData buildTheme() {
    return CupertinoThemeData(
      brightness: isDark ? Brightness.dark : Brightness.light,
      primaryColor: accentBlue,
      scaffoldBackgroundColor: bgBase,
      barBackgroundColor: barBackground,
      textTheme: CupertinoTextThemeData(
        textStyle: TextStyle(color: textPrimary, fontSize: 14),
        navTitleTextStyle: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: textPrimary,
        ),
        navLargeTitleTextStyle: TextStyle(
          fontSize: 30,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.5,
          color: textPrimary,
        ),
      ),
    );
  }

  static Widget brandMark({double size = 46, double radius = 14}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [accentBlue, accentPurple],
        ),
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: accentBlue.withOpacity(0.4),
            blurRadius: 18,
            spreadRadius: 1,
          ),
        ],
      ),
      child: Icon(
        CupertinoIcons.photo_on_rectangle,
        color: CupertinoColors.white,
        size: size * 0.52,
      ),
    );
  }

  static Widget card({
    required Widget child,
    EdgeInsets padding = const EdgeInsets.all(16),
    Color? color,
    double radius = 16,
  }) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? bgPanel,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: border, width: 0.9),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: const Color(0xFF0F172A).withOpacity(0.05),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: child,
    );
  }

  static Widget primaryGradientButton({
    required String label,
    required VoidCallback? onPressed,
    IconData? icon,
    bool busy = false,
  }) {
    final disabled = onPressed == null || busy;
    return GestureDetector(
      onTap: disabled ? null : onPressed,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: disabled ? 0.55 : 1.0,
        child: Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [accentBlue, accentPurple],
            ),
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: accentBlue.withOpacity(0.32),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy)
                const CupertinoActivityIndicator(color: CupertinoColors.white)
              else if (icon != null) ...[
                Icon(icon, color: CupertinoColors.white, size: 17),
                const SizedBox(width: 8),
              ],
              if (!busy)
                Text(
                  label,
                  style: const TextStyle(color: CupertinoColors.white, fontSize: 14, fontWeight: FontWeight.w600),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static Widget frostedPill({
    required Widget child,
    EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: bgBase.withOpacity(0.75),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: CupertinoColors.white.withOpacity(0.14), width: 0.6),
          ),
          child: child,
        ),
      ),
    );
  }
}
