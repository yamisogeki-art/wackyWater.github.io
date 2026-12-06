import '../services/translations.dart';

const List<String> monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December'
];

const List<String> monthShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// e.g. "June 8, 2025" (month name in the app language)
String formatLongDate(DateTime d) => '${tr(monthNames[d.month - 1])} ${d.day}, ${d.year}';

/// e.g. "Jun 8" (month name in the app language)
String formatShortDate(DateTime d) => '${tr(monthShort[d.month - 1])} ${d.day}';

/// e.g. "9:45 AM"
String formatTime12(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$h:$m ${d.hour < 12 ? 'AM' : 'PM'}';
}

/// e.g. "2026-12-06" (local date)
String isoDate(DateTime d) {
  final l = d.toLocal();
  return '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';
}

/// "₱1,250.00"
String money(num v) {
  final fixed = v.toStringAsFixed(2);
  final parts = fixed.split('.');
  final whole = parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ',');
  return '₱$whole.${parts[1]}';
}

/// 5 -> "5", 2.5 -> "2.5"
String fmtNum(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

/// "1 gallon" / "3 gallons"
String gallonsLabel(num v) => '${fmtNum(v)} ${v == 1 ? tr('gallon') : tr('gallons')}';

/// Parses a Supabase timestamp/date and returns local time, or null.
DateTime? parseLocal(dynamic v) => v == null ? null : DateTime.tryParse('$v')?.toLocal();

/// Midnight today (local).
DateTime todayLocal() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}
