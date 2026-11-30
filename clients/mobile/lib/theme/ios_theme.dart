import 'dart:ui';
import 'package:flutter/cupertino.dart';

class IOSTheme {
  static const Color accentBlue = CupertinoColors.systemBlue;
  static const Color archiveAmber = CupertinoColors.systemOrange;
  static const Color okGreen = CupertinoColors.systemGreen;

  static CupertinoThemeData buildTheme() {
    return const CupertinoThemeData(
      brightness: Brightness.light,
      primaryColor: accentBlue,
      scaffoldBackgroundColor: CupertinoColors.systemBackground,
      barBackgroundColor: Color(0xCCFFFFFF),
      textTheme: CupertinoTextThemeData(
        navLargeTitleTextStyle: TextStyle(
          fontSize: 34,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.5,
          color: CupertinoColors.label,
        ),
      ),
    );
  }

  static Widget frostedPill({required Widget child, EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 6)}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: CupertinoColors.black.withOpacity(0.45),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: CupertinoColors.white.withOpacity(0.18), width: 0.5),
          ),
          child: child,
        ),
      ),
    );
  }
}
