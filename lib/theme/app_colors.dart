import 'package:flutter/material.dart';

/// "Water / Fresh" palette. The brand blue (#026AA7) is unchanged; every
/// role now uses a shade of it so the three apps look like one product.
class AppColors {
  // Core water palette
  static const Color deepOcean = Color(0xFF026AA7); // brand blue
  static const Color night = Color(0xFF014F7D); // darker blue (pressed, admin)
  static const Color tide = Color(0xFF0B86C9); // middle of the header gradient
  static const Color aquaBlue = Color(0xFF0EA5E9); // highlights
  static const Color foam = Color(0xFF7DD3FC); // light accents on blue
  static const Color lightAqua = Color(0xFFE0F2FE); // "mist": soft containers
  static const Color paleSurface = Color(0xFFF4FAFF); // app background
  static const Color surface = Colors.white;

  // Older names still used by screens
  static const Color primary = deepOcean;
  static const Color primaryLight = lightAqua;
  static const Color mist = lightAqua;
  static const Color textDark = inkDark;
  static const Color textMuted = slateMuted;
  static const Color panelGray = Color(0xFFF1F5F9);

  // Text and borders
  static const Color inkDark = Color(0xFF0F172A);
  static const Color slateMuted = Color(0xFF475569);
  static const Color border = Color(0xFFCFE3F3);
  static const Color borderSoft = Color(0xFFE2EEF8);
  static const Color panelIce = Color(0xFFEFF6FF);
  static const Color labelBlue = Color(0xFF0369A1); // small caps labels

  // Role accents (all blue now)
  static const Color customerAccent = deepOcean;
  static const Color driverAccent = Color(0xFF025A8E);
  static const Color driverMarker = Color(0xFFE65100); // map pin stays orange
  static const Color adminAccent = night;

  // Success
  static const Color successGreen = Color(0xFF16A34A);
  static const Color successBg = Color(0xFFEAFBEF);
  static const Color successText = Color(0xFF14532D);

  // Driver turn-by-turn banner
  static const Color navGreen = Color(0xFF15804C);

  // Warnings (emergency report button, alerts)
  static const Color warnText = Color(0xFF7C2D12);
  static const Color warnStrong = Color(0xFFC2410C);
  static const Color warnBg = Color(0xFFFFF7ED);

  // Numbered delivery stops
  static const List<Color> _stopColors = [
    Color(0xFF16A34A), // 1st stop: green
    Color(0xFFF59E0B), // 2nd stop: amber
    Color(0xFFEF4444), // 3rd stop: red
  ];
  static const Color stopDefault = Color(0xFF64748B);
  static Color stopColor(int index) =>
      index >= 0 && index < _stopColors.length ? _stopColors[index] : stopDefault;

  // Order status chips (text / background), as on the theme sheet
  static const Color statusPending = Color(0xFF92400E);
  static const Color statusPendingBg = Color(0xFFFEF3C7);
  static const Color statusAssigned = Color(0xFF3730A3);
  static const Color statusAssignedBg = Color(0xFFE0E7FF);
  static const Color statusInTransit = Color(0xFF075985);
  static const Color statusInTransitBg = lightAqua;
  static const Color statusDelivered = Color(0xFF166534);
  static const Color statusDeliveredBg = Color(0xFFDCFCE7);
  static const Color statusCredit = Color(0xFF991B1B); // also "cancelled"
  static const Color statusCreditBg = Color(0xFFFEE2E2);

  /// Header gradient for a role's accent (light top-left → aqua bottom-right).
  static LinearGradient headerGradient([Color accent = deepOcean]) => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [accent, tide, aquaBlue],
        stops: const [0.0, 0.6, 1.0],
      );

  /// Soft blue shadow used on key cards instead of grey borders.
  static List<BoxShadow> get softShadow => [
        BoxShadow(color: deepOcean.withValues(alpha: 0.12), blurRadius: 24, offset: const Offset(0, 8)),
      ];
}
