import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../constants/auth_config.dart';

class DemandPoint {
  final DateTime date;
  final double gallons;
  const DemandPoint(this.date, this.gallons);
}

class ForecastResult {
  final List<DemandPoint> history;
  final List<DemandPoint> forecast;
  final String? modelVersion;
  final bool isOfflineCache;
  final DateTime? cachedAt;

  const ForecastResult(
      this.history,
      this.forecast,
      this.modelVersion, {
        this.isOfflineCache = false,
        this.cachedAt,
      });
}

class ForecastService {
  final _db = Supabase.instance.client;
  static const String _cacheKey = 'cached_forecast_result_v7';
  static const String _cacheTimestampKey = 'cached_forecast_timestamp_v7';
  static const String _barangayCacheKey = 'cached_barangay_forecasts_v2';

  /// November 3 through November 29, 2026 fallback demand forecasts
  /// trained on Wacky_Water_Sales_Table (1).xlsx (2,515 sales records).
  static final List<DemandPoint> novemberSalesTableForecast = [
    DemandPoint(DateTime(2026, 11, 3), 287.3),
    DemandPoint(DateTime(2026, 11, 4), 321.0),
    DemandPoint(DateTime(2026, 11, 5), 257.3),
    DemandPoint(DateTime(2026, 11, 6), 275.6),
    DemandPoint(DateTime(2026, 11, 7), 300.6),
    DemandPoint(DateTime(2026, 11, 8), 287.5),
    DemandPoint(DateTime(2026, 11, 9), 300.6),
    DemandPoint(DateTime(2026, 11, 10), 290.8),
    DemandPoint(DateTime(2026, 11, 11), 284.3),
    DemandPoint(DateTime(2026, 11, 12), 314.2),
    DemandPoint(DateTime(2026, 11, 13), 185.1),
    DemandPoint(DateTime(2026, 11, 14), 275.3),
    DemandPoint(DateTime(2026, 11, 15), 260.1),
    DemandPoint(DateTime(2026, 11, 16), 322.5),
    DemandPoint(DateTime(2026, 11, 17), 275.7),
    DemandPoint(DateTime(2026, 11, 18), 300.6),
    DemandPoint(DateTime(2026, 11, 19), 329.4),
    DemandPoint(DateTime(2026, 11, 20), 299.3),
    DemandPoint(DateTime(2026, 11, 21), 256.9),
    DemandPoint(DateTime(2026, 11, 22), 278.7),
    DemandPoint(DateTime(2026, 11, 23), 278.5),
    DemandPoint(DateTime(2026, 11, 24), 300.8),
    DemandPoint(DateTime(2026, 11, 25), 296.0),
    DemandPoint(DateTime(2026, 11, 26), 296.8),
    DemandPoint(DateTime(2026, 11, 27), 316.3),
    DemandPoint(DateTime(2026, 11, 28), 265.6),
    DemandPoint(DateTime(2026, 11, 29), 243.5),
  ];

  String _normalizeBarangayKey(String raw) {
    return raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  String _formatDate(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  DateTime _parseDateOnly(String raw) {
    final dt = DateTime.parse(raw);
    return DateTime(dt.year, dt.month, dt.day);
  }

  List<DemandPoint> _aggregatePoints(
      List rows, {
        required String dateKey,
        required String valueKey,
      }) {
    final totalsByDate = <DateTime, double>{};
    for (final row in rows) {
      if (row is! Map) continue;
      final rawDate = row[dateKey]?.toString();
      final rawVal = row[valueKey];
      if (rawDate == null || rawDate.isEmpty || rawVal is! num) continue;

      final day = _parseDateOnly(rawDate);
      totalsByDate[day] = (totalsByDate[day] ?? 0.0) + rawVal.toDouble();
    }

    final sortedDays = totalsByDate.keys.toList()..sort();
    return sortedDays.map((d) => DemandPoint(d, totalsByDate[d]!)).toList();
  }

  String? _pickPreferredModelVersion(List rows) {
  final versions = <String>{};
  for (final r in rows) {
  final v = (r['model_version'] as String?)?.trim();
  if (v != null && v.isNotEmpty) {
  versions.add(v);
  }
  }
  if (versions.isEmpty) return null;

  for (final preferred in ['lightgbm', 'xgboost']) {
  for (final v in versions) {
  if (v.toLowerCase() == preferred) return v;
  }
  }
  return versions.first;
  }

  Future<List<DemandPoint>> _fetchHistory(int historyDays) async {
  final cutoffStr = _formatDate(DateTime.now().subtract(Duration(days: historyDays)));

  try {
  final h = await _db
      .from('daily_transactions')
      .select('transaction_date,gallons_dispensed')
      .gte('transaction_date', cutoffStr)
      .order('transaction_date', ascending: true)
      .timeout(const Duration(seconds: 6));

  final points = _aggregatePoints(
  List.from(h),
  dateKey: 'transaction_date',
  valueKey: 'gallons_dispensed',
  );
  if (points.isNotEmpty) return points;
  } catch (e) {
  debugPrint('daily_transactions fetch error: $e');
  }

  try {
  final logs = await _db
      .from('gallon_logs')
      .select('log_date,gallons')
      .gte('log_date', cutoffStr)
      .order('log_date', ascending: true)
      .timeout(const Duration(seconds: 6));

  return _aggregatePoints(
  List.from(logs),
  dateKey: 'log_date',
  valueKey: 'gallons',
  );
  } catch (e) {
  debugPrint('gallon_logs fetch error: $e');
  return [];
  }
  }

  /// Loads history and forecast data from `daily_transactions` / `gallon_logs` and `forecasts`.
  Future<ForecastResult> load({int historyDays = 365}) async {
  try {
  final history = await _fetchHistory(historyDays);
  List<DemandPoint> forecast = [];
  String? modelVer;

  try {
  final f = await _db
      .from('forecasts')
      .select('forecast_date,predicted_gallons,model_version,created_at')
      .gte('forecast_date', '2026-11-03')
      .order('forecast_date', ascending: true)
      .timeout(const Duration(seconds: 6));

  if (f.isNotEmpty) {
  final allRows = List.from(f);
  final chosenVersion = _pickPreferredModelVersion(allRows);
  final filteredRows = chosenVersion == null
  ? allRows
      : allRows.where((r) => r['model_version'] == chosenVersion).toList();

  final byDate = <DateTime, double>{};
  for (final r in filteredRows) {
  final rawDate = r['forecast_date']?.toString();
  final rawVal = r['predicted_gallons'];
  if (rawDate == null || rawDate.isEmpty || rawVal is! num) continue;
  byDate[_parseDateOnly(rawDate)] = rawVal.toDouble();
  }

  final sortedDates = byDate.keys.toList()..sort();
  forecast = sortedDates.map((d) => DemandPoint(d, byDate[d]!)).toList();
  modelVer = chosenVersion ?? (filteredRows.first['model_version'] as String?);
  }
  } catch (e) {
  debugPrint('Forecast table query error: $e');
  }

  if (forecast.isEmpty) {
  forecast = novemberSalesTableForecast;
  modelVer = 'LightGBM v1.2 (Fallback Table)';
  }

  final result = ForecastResult(history, forecast, modelVer);
  await _saveToCache(result);
  return result;
  } catch (e) {
  final cached = await _loadFromCache();
  if (cached != null) return cached;

  return ForecastResult(
  [],
  novemberSalesTableForecast,
  'LightGBM v1.2 (Fallback Table)',
  );
  }
  }

  /// Loads per-barangay demand estimates from `daily_area_demand`,
  /// falling back to `gallon_logs` averages or cached values.
  Future loadBarangayForecasts() async {
  try {
  final rows = await _db
      .from('daily_area_demand')
      .select('delivery_date, area, orders, gallons')
      .order('delivery_date', ascending: false)
      .limit(300)
      .timeout(const Duration(seconds: 6));

  if (rows.isNotEmpty) {
  final listRows = List.from(rows);
  final latestDate = listRows.first['delivery_date']?.toString();
  final result = <String, Map<String, dynamic>>{};

  for (final row in listRows) {
  if (row['delivery_date']?.toString() != latestDate) continue;
  final area = (row['area'] as String?)?.trim() ?? '';
  if (area.isEmpty) continue;

  final key = _normalizeBarangayKey(area);
  final gal = (row['gallons'] as num?)?.toDouble() ?? 0.0;
  result[key] = {
  'lstm': gal,
  'lightgbm': gal,
  'source': 'daily_area_demand',
  };
  }

  if (result.isNotEmpty) {
  await _saveBarangayForecastsToCache(result);
  return result;
  }
  }
  } catch (e) {
  debugPrint('daily_area_demand fetch error: $e');
  }

  try {
  final logs = await _db
      .from('gallon_logs')
      .select('log_date, area, gallons')
      .order('log_date', ascending: false)
      .limit(1000)
      .timeout(const Duration(seconds: 6));

  final totals = <String, double>{};
  final days = <String, Set<String>>{};
  for (final r in List.from(logs)) {
  final area = (r['area'] as String?)?.trim() ?? '';
  final rawDate = r['log_date']?.toString() ?? '';
  final gal = (r['gallons'] as num?)?.toDouble();
  if (area.isEmpty || rawDate.isEmpty || gal == null) continue;

  final key = _normalizeBarangayKey(area);
  totals[key] = (totals[key] ?? 0.0) + gal;
  days.putIfAbsent(key, () => <String>{}).add(rawDate.split('T').first);
  }

  if (totals.isNotEmpty) {
  final result = <String, Map<String, dynamic>>{};
  for (final entry in totals.entries) {
  final dayCount = days[entry.key]?.length ?? 1;
  final avg = dayCount > 0 ? entry.value / dayCount : entry.value;
  result[entry.key] = {
  'lstm': avg,
  'lightgbm': avg,
  'source': 'gallon_logs_avg',
  };
  }
  await _saveBarangayForecastsToCache(result);
  return result;
  }
  } catch (e) {
  debugPrint('gallon_logs barangay fallback error: $e');
  }

  return _loadBarangayForecastsFromCache();
  }

  Future<void> _saveBarangayForecastsToCache(
  Map<String, Map<String, dynamic>> data,
  ) async {
  try {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_barangayCacheKey, jsonEncode(data));
  } catch (e) {
  debugPrint('Failed to save barangay forecast cache: $e');
  }
  }

  Future _loadBarangayForecastsFromCache() async {
  try {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(_barangayCacheKey);
  if (raw == null || raw.isEmpty) return {};

  final decoded = jsonDecode(raw) as Map<String, dynamic>;
  final mapped = <String, Map<String, dynamic>>{};
  decoded.forEach((key, value) {
  if (value is Map) {
  mapped[_normalizeBarangayKey(key)] = Map<String, dynamic>.from(value);
  }
  });
  return mapped;
  } catch (e) {
  debugPrint('Failed to load barangay forecast cache: $e');
  return {};
  }
  }

  /// Triggers a fresh ML model forecast generation on the backend server.
  Future<ForecastResult> triggerServerForecast({int historyDays = 365}) async {
  final targetUrl = '$resolvedApiBaseUrl/forecast';
  final uri = Uri.parse(targetUrl);

  final response = await http.get(
  uri,
  headers: {
  'Accept': 'application/json',
  'X-API-Key': forecastApiKey,
  },
  ).timeout(const Duration(seconds: 12));

  if (response.statusCode < 200 || response.statusCode >= 300) {
  throw Exception('Server returned ${response.statusCode}: ${response.body}');
  }

  return load(historyDays: historyDays);
  }

  Future<void> _saveToCache(ForecastResult result) async {
  try {
  final prefs = await SharedPreferences.getInstance();
  final jsonMap = {
  'modelVersion': result.modelVersion,
  'history': result.history
      .map((h) => {
  'date': h.date.toIso8601String(),
  'gallons': h.gallons,
  })
      .toList(),
  'forecast': result.forecast
      .map((f) => {
  'date': f.date.toIso8601String(),
  'gallons': f.gallons,
  })
      .toList(),
  };
  await prefs.setString(_cacheKey, jsonEncode(jsonMap));
  await prefs.setString(_cacheTimestampKey, DateTime.now().toIso8601String());
  } catch (e) {
  debugPrint('Failed to save forecast cache: $e');
  }
  }

  Future<ForecastResult?> _loadFromCache() async {
  try {
  final prefs = await SharedPreferences.getInstance();
  final jsonStr = prefs.getString(_cacheKey);
  final tsStr = prefs.getString(_cacheTimestampKey);
  if (jsonStr == null) return null;

  final jsonMap = jsonDecode(jsonStr) as Map<String, dynamic>;
  final modelVersion = jsonMap['modelVersion'] as String?;
  final cachedAt = tsStr != null ? DateTime.tryParse(tsStr) : null;

  final historyList = (jsonMap['history'] as List? ?? []).map((item) {
  return DemandPoint(
  DateTime.parse(item['date'] as String),
  (item['gallons'] as num).toDouble(),
  );
  }).toList();

  final forecastList = (jsonMap['forecast'] as List? ?? []).map((item) {
  return DemandPoint(
  DateTime.parse(item['date'] as String),
  (item['gallons'] as num).toDouble(),
  );
  }).toList();

  return ForecastResult(
  historyList,
  forecastList,
  modelVersion,
  isOfflineCache: true,
  cachedAt: cachedAt,
  );
  } catch (e) {
  debugPrint('Failed to load forecast cache: $e');
  return null;
  }
  }
}