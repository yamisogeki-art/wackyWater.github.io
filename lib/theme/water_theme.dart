import 'package:flutter/material.dart';

class WaterTheme {
  static const Color deepOcean = Color(0xFF026AA7);
  static const Color aquaBlue = Color(0xFF0EA5E9);
  static const Color lightAqua = Color(0xFFE0F2FE);
  static const Color paleSurface = Color(0xFFF4FAFF);
  static const Color inkDark = Color(0xFF0F172A); // High-contrast readable text
  static const Color slateMuted = Color(0xFF334155);

  static ThemeData get theme => ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: paleSurface,
        colorScheme: ColorScheme.fromSeed(
          seedColor: aquaBlue,
          primary: deepOcean,
          secondary: aquaBlue,
          surface: Colors.white,
        ),
        textTheme: const TextTheme(
          bodyMedium: TextStyle(color: inkDark),
          bodyLarge: TextStyle(color: inkDark),
          titleMedium: TextStyle(
            color: inkDark,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
}
