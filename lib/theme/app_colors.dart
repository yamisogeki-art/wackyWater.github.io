import 'package:flutter/material.dart';

class AppColors {
  // Core Water Brand Palette
  static const Color deepOcean = Color(0xFF026AA7); // Primary brand color
  static const Color aquaBlue = Color(0xFF0EA5E9);  // Secondary / highlights
  static const Color lightAqua = Color(0xFFE0F2FE); // Soft water tint containers
  static const Color paleSurface = Color(0xFFF4FAFF); // Crisp water-tinted background
  static const Color surface = Colors.white;

  // Compatibility aliases for legacy screen references
  static const Color primary = deepOcean;
  static const Color primaryLight = lightAqua;
  static const Color textDark = inkDark;
  static const Color textMuted = slateMuted;
  static const Color panelGray = Color(0xFFF1F5F9);

  // High-Contrast Typography & Borders
  static const Color inkDark = Color(0xFF0F172A);
  static const Color slateMuted = Color(0xFF475569);
  static const Color border = Color(0xFFCBD5E1);
  static const Color panelIce = Color(0xFFEFF6FF);

  // Role Accents (Water-harmonized)
  static const Color customerAccent = deepOcean;         // Fresh ordering experience
  static const Color driverAccent = Color(0xFF0369A1);   // Focused logistics blue
  static const Color driverMarker = Color(0xFFE65100);   // High-visibility map pin
  static const Color adminAccent = Color(0xFF0F766E);    // Deep sea-teal control room

  // Success / Confirmation (Delivered, Paid, Order Placed)
  static const Color successGreen = Color(0xFF16A34A);
  static const Color successBg = Color(0xFFEAFBEF);
  static const Color successText = Color(0xFF14532D);

  // Driver Turn-by-Turn Navigation Banner
  static const Color navGreen = Color(0xFF15804C);

  // Numbered Delivery Stops
  static const List<Color> _stopColors = [
    Color(0xFF16A34A), // 1st stop: Green
    Color(0xFFF59E0B), // 2nd stop: Amber
    Color(0xFFEF4444), // 3rd stop: Red
  ];
  static const Color stopDefault = Color(0xFF64748B);
  static Color stopColor(int index) =>
      index >= 0 && index < _stopColors.length ? _stopColors[index] : stopDefault;

  // Order & Payment Status Badges
  static const Color statusPending = Color(0xFFD97706);
  static const Color statusPendingBg = Color(0xFFFEF3C7);
  static const Color statusInTransit = aquaBlue;
  static const Color statusInTransitBg = lightAqua;
  static const Color statusDelivered = Color(0xFF15803D);
  static const Color statusDeliveredBg = Color(0xFFDCFCE7);
  static const Color statusCredit = Color(0xFFDC2626);
  static const Color statusCreditBg = Color(0xFFFEE2E2);
}
