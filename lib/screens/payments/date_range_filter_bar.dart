import 'package:flutter/material.dart';

/// Quick date filter: All / Today / Pick a day / 7 days / 30 days / Custom.
/// "Pick a day" shows the full record of one day.
/// [range] is inclusive on both ends (whole local days). null = no filter.
class DateRangeFilterBar extends StatelessWidget {
  const DateRangeFilterBar({super.key, required this.range, required this.onChanged});

  final DateTimeRange? range;
  final ValueChanged<DateTimeRange?> onChanged;

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  static DateTimeRange lastDays(int n) =>
      DateTimeRange(start: _today().subtract(Duration(days: n - 1)), end: _today());

  bool _same(DateTimeRange? a, DateTimeRange b) => a != null && a.start == b.start && a.end == b.end;

  static String fmt(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${m[d.month - 1]} ${d.day}, ${d.year}';
  }

  Future<void> _pickDay(BuildContext context) async {
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: _today(),
      initialDate: range?.end ?? _today(),
      helpText: 'Show the records of this day',
    );
    if (picked != null) onChanged(singleDay(picked));
  }

  /// A range covering exactly one local day.
  static DateTimeRange singleDay(DateTime d) {
    final day = DateTime(d.year, d.month, d.day);
    return DateTimeRange(start: day, end: day);
  }

  /// True when [t] falls inside [r] (whole local days). A null range matches everything.
  static bool contains(DateTimeRange? r, DateTime? t) {
    if (r == null) return true;
    if (t == null) return false;
    final d = DateTime(t.year, t.month, t.day);
    return !d.isBefore(r.start) && !d.isAfter(r.end);
  }

  Future<void> _pickCustom(BuildContext context) async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: _today(),
      initialDateRange: range,
    );
    if (picked != null) {
      onChanged(DateTimeRange(
        start: DateTime(picked.start.year, picked.start.month, picked.start.day),
        end: DateTime(picked.end.year, picked.end.month, picked.end.day),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final today = DateTimeRange(start: _today(), end: _today());
    final week = lastDays(7);
    final month = lastDays(30);
    final isPreset = _same(range, today) || _same(range, week) || _same(range, month);
    final isDay = range != null && !isPreset && range!.start == range!.end;
    final isCustom = range != null && !isPreset && !isDay;

    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        ChoiceChip(label: const Text('All'), selected: range == null, onSelected: (_) => onChanged(null)),
        ChoiceChip(label: const Text('Today'), selected: _same(range, today), onSelected: (_) => onChanged(today)),
        ChoiceChip(
          avatar: const Icon(Icons.event, size: 16),
          label: Text(isDay ? fmt(range!.start) : 'Pick a day'),
          selected: isDay,
          onSelected: (_) => _pickDay(context),
        ),
        ChoiceChip(label: const Text('7 days'), selected: _same(range, week), onSelected: (_) => onChanged(week)),
        ChoiceChip(label: const Text('30 days'), selected: _same(range, month), onSelected: (_) => onChanged(month)),
        ChoiceChip(
          avatar: const Icon(Icons.date_range, size: 16),
          label: Text(isCustom ? '${fmt(range!.start)} – ${fmt(range!.end)}' : 'Custom'),
          selected: isCustom,
          onSelected: (_) => _pickCustom(context),
        ),
      ],
    );
  }
}

/// Start of the first day, as UTC ISO text for a Supabase `gte` filter.
String rangeStartUtc(DateTimeRange r) => r.start.toUtc().toIso8601String();

/// Start of the day AFTER the last day, as UTC ISO text for a Supabase `lt` filter.
String rangeEndExclusiveUtc(DateTimeRange r) =>
    DateTime(r.end.year, r.end.month, r.end.day + 1).toUtc().toIso8601String();
