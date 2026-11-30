import 'dart:ui';
import 'package:flutter/cupertino.dart';

/// CloudShelf Design System dark tokens adapted for MeshImage Flutter client.
class IOSTheme {
  static const Color bgBase = Color(0xFF0F1117);
  static const Color bgPanel = Color(0xFF151822);
  static const Color bgElev = Color(0xFF1C2030);
  static const Color bgHover = Color(0xFF232838);
  static const Color bgActive = Color(0xFF2A3046);
  static const Color border = Color(0xFF272C3C);
  static const Color borderStrong = Color(0xFF363C50);
  static const Color textPrimary = Color(0xFFE7EAF2);
  static const Color textDim = Color(0xFF99A1B7);
  static const Color textFaint = Color(0xFF6B7389);
  static const Color accentBlue = Color(0xFF5B8CFF);
  static const Color accentPurple = Color(0xFF8B6BFF);
  static const Color archiveAmber = Color(0xFFD29922);
  static const Color okGreen = Color(0xFF3FB950);
  static const Color dangerRed = Color(0xFFF85149);

  static CupertinoThemeData buildTheme() {
    return const CupertinoThemeData(
      brightness: Brightness.dark,
      primaryColor: accentBlue,
      scaffoldBackgroundColor: bgBase,
      barBackgroundColor: Color(0xE6151822),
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
  }) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? bgPanel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border, width: 1),
      ),
      child: child,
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
