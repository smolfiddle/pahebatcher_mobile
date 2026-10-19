import 'package:flutter/material.dart';

const Color kBrandSeed = Color(0xFFF52973);
const Color kSplashBackground = Color(0xFFFCF9F9);

ThemeData buildAppTheme(Brightness brightness) {
  return ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: kBrandSeed,
      brightness: brightness,
    ),
    useMaterial3: true,
  );
}
