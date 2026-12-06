import 'package:flutter/material.dart';

/// Barangay part of an area, normalised so "Libertad (Poblacion), Tungawan",
/// "Libertad, Tungawan" and "Libertad" all match. null = no area.
String? barangayKey(String? area) {
  if (area == null) return null;
  final b = area.split(',').first.replaceAll(RegExp(r'\s*\(.*?\)'), '').trim();
  return b.isEmpty ? null : b.toLowerCase();
}

/// Nice label for a key, taken from the first area that produced it.
String _label(String key, Iterable<String?> areas) {
  for (final a in areas) {
    if (barangayKey(a) == key) {
      final b = a!.split(',').first.replaceAll(RegExp(r'\s*\(.*?\)'), '').trim();
      final town = a.contains(',') ? a.split(',').last.trim() : '';
      return town.isEmpty ? b : '$b, $town';
    }
  }
  return key;
}

/// True when [area] belongs to the selected barangay [key] (null key = all).
bool matchesBarangay(String? key, String? area) => key == null || barangayKey(area) == key;

/// "All barangays" dropdown built from the areas that appear in the records.
class BarangayFilter extends StatelessWidget {
  const BarangayFilter({super.key, required this.areas, required this.value, required this.onChanged});

  /// Area values of the records being filtered (duplicates are fine).
  final Iterable<String?> areas;
  final String? value; // barangay key, null = all
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final keys = <String>{for (final a in areas) if (barangayKey(a) != null) barangayKey(a)!}.toList()
      ..sort((a, b) => _label(a, areas).compareTo(_label(b, areas)));
    if (value != null && !keys.contains(value)) keys.insert(0, value!);
    return DropdownButtonFormField<String?>(
      initialValue: value,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Barangay',
        prefixIcon: Icon(Icons.place_outlined),
        isDense: true,
      ),
      items: [
        const DropdownMenuItem<String?>(value: null, child: Text('All barangays')),
        for (final k in keys)
          DropdownMenuItem<String?>(value: k, child: Text(_label(k, areas), overflow: TextOverflow.ellipsis)),
      ],
      onChanged: onChanged,
    );
  }
}
