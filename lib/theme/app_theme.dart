import 'package:flutter/material.dart';

const Color kBrandSeed = Color(0xFFF52973);
const Color kSplashBackground = Color(0xFF141214);

ThemeData buildAppTheme(Brightness brightness) {
  final colorScheme = ColorScheme.fromSeed(
    seedColor: kBrandSeed,
    brightness: brightness,
  );
  return ThemeData(
    colorScheme: colorScheme,
    useMaterial3: true,
    // The system navigation bar takes this same color at the app level
    // (see PaheBatcherApp.builder), so the Android gesture bar blends into
    // the in-app NavigationBar instead of rendering as a black strip
    // (user report, Moto Edge S / Android 12, 2026-12-07).
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: colorScheme.surfaceContainer,
    ),
  );
}
