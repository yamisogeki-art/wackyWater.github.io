import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../constants/auth_config.dart';
import '../utils/format.dart';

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

  bool get hasForecast => forecast.isNotEmpty;
}

/// Reads sales history and saved model forecasts from Supabase.
///
/// History comes from the `daily_sales_totals` view (deliveries + walk-ins +
/// manual gallon logs, the same data the Python model trains on).
/// Forecasts come from `forecasts`, using the row the model marked
/// `is_primary`. There is no built-in sample data: if nothing has been
/// forecast yet the screens say so.
class ForecastService {
  final _db = Supabase.instance.client;
  static const String _cacheKey = 'cached_forecast_result_v8';
  static const String _cacheTimestampKey = 'cached_forecast_timestamp_v8';

  /// Model preference when no row is marked primary (older runs).
  static const List<String> _preferredModels = ['lstm', 'lightgbm', 'xgboost', 'arima', 'linear'];

  static String displayName(String? modelVersion) {
    final v = (modelVersion ?? '').toLowerCase();
    if (v.contains('lstm')) return 'LSTM';
    if (v.contains('lightgbm')) return 'LightGBM';
    if (v.contains('xgb')) return 'XGBoost';
    if (v.contains('arima')) return 'ARIMA';
    if (v.contains('linear')) return 'Linear Regression';
    return modelVersion ?? 'Model';
  }

  DateTime _dateOnly(String raw) {
    final dt = DateTime.parse(raw);
    return DateTime(dt.year, dt.month, dt.day);
  }

  Future<List<DemandPoint>> _fetchHistory(int historyDays) async {
    final cutoff = isoDate(DateTime.now().subtract(Duration(days: historyDays)));
    final rows = await _db
        .from('daily_sales_totals')
        .select('sale_date, gallons')
        .gte('sale_date', cutoff)
        .order('sale_date', ascending: true)
        .timeout(const Duration(seconds: 10));
    final out = <DemandPoint>[];
    for (final r in List<Map<String, dynamic>>.from(rows)) {
      final d = r['sale_date']?.toString();
      final g = r['gallons'];
      if (d == null || g is! num) continue;
      out.add(DemandPoint(_dateOnly(d), g.toDouble()));
    }
    return out;
  }

  Future<(List<DemandPoint>, String?)> _fetchForecast(int historyDays) async {
    final from = isoDate(DateTime.now().subtract(Duration(days: historyDays)));
    final rows = List<Map<String, dynamic>>.from(await _db
        .from('forecasts')
        .select('forecast_date, predicted_gallons, model_version, is_primary')
        .gte('forecast_date', from)
        .order('forecast_date', ascending: true)
        .timeout(const Duration(seconds: 10)));
    if (rows.isEmpty) return (<DemandPoint>[], null);

    // Primary model per date, falling back to the preferred order.
    final byDate = <DateTime, Map<String, dynamic>>{};
    int rank(Map<String, dynamic> r) {
      if (r['is_primary'] == true) return -1;
      final i = _preferredModels.indexOf('${r['model_version']}'.toLowerCase());
      return i < 0 ? 99 : i;
    }

    for (final r in rows) {
      final d = r['forecast_date']?.toString();
      if (d == null || r['predicted_gallons'] is! num) continue;
      final day = _dateOnly(d);
      final cur = byDate[day];
      if (cur == null || rank(r) < rank(cur)) byDate[day] = r;
    }
    final days = byDate.keys.toList()..sort();
    final points = [for (final d in days) DemandPoint(d, (byDate[d]!['predicted_gallons'] as num).toDouble())];
    final latest = byDate[days.last]!;
    return (points, latest['model_version']?.toString());
  }

  /// Loads history and forecasts. Falls back to the last cached result only
  /// when Supabase cannot be reached.
  Future<ForecastResult> load({int historyDays = 365}) async {
    try {
      final history = await _fetchHistory(historyDays);
      final (forecast, model) = await _fetchForecast(historyDays);
      final result = ForecastResult(history, forecast, model);
      await _saveToCache(result);
      return result;
    } catch (e) {
      debugPrint('Forecast load failed: $e');
      final cached = await _loadFromCache();
      if (cached != null) return cached;
      rethrow;
    }
  }

  /// Primary per-barangay forecast summed over the next [days] days,
  /// keyed by area text ("Bacalan, Ipil"). Empty when the model has not run.
  Future<Map<String, double>> loadAreaForecasts({required DateTime from, int days = 3}) async {
    try {
      final rows = await _db
          .from('area_forecasts')
          .select('forecast_date, area, predicted_gallons, is_primary')
          .eq('is_primary', true)
          .gte('forecast_date', isoDate(from))
          .lt('forecast_date', isoDate(from.add(Duration(days: days))));
      final out = <String, double>{};
      for (final r in List<Map<String, dynamic>>.from(rows)) {
        final area = '${r['area'] ?? ''}'.trim();
        final g = r['predicted_gallons'];
        if (area.isEmpty || g is! num) continue;
        out[area] = (out[area] ?? 0) + g.toDouble();
      }
      return out;
    } catch (e) {
      debugPrint('area_forecasts not available: $e');
      return {};
    }
  }

  /// Asks the server to run the model. Training can take minutes, so a timeout
  /// here does not mean it failed: the new forecast appears after a reload.
  /// The best setup is a scheduled nightly run on the server.
  Future<void> triggerServerForecast() async {
    if (forecastApiKey.isEmpty) {
      throw Exception('Forecast server key not set. Build the app with --dart-define=FORECAST_API_KEY=...');
    }
    final session = _db.auth.currentSession;
    final uri = Uri.parse('$resolvedApiBaseUrl/forecast');
    try {
      final response = await http.get(uri, headers: {
        'Accept': 'application/json',
        'X-API-Key': forecastApiKey,
        if (session != null) 'Authorization': 'Bearer ${session.accessToken}',
      }).timeout(const Duration(seconds: 90));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception('Forecast server returned ${response.statusCode}.');
      }
    } on TimeoutException {
      throw Exception('The forecast server is still working (it may have been asleep). '
          'Pull down to reload in a few minutes.');
    }
  }

  Future<void> _saveToCache(ForecastResult result) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonMap = {
        'modelVersion': result.modelVersion,
        'history': [for (final h in result.history) {'date': h.date.toIso8601String(), 'gallons': h.gallons}],
        'forecast': [for (final f in result.forecast) {'date': f.date.toIso8601String(), 'gallons': f.gallons}],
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
      if (jsonStr == null) return null;
      final tsStr = prefs.getString(_cacheTimestampKey);
      final jsonMap = jsonDecode(jsonStr) as Map<String, dynamic>;
      List<DemandPoint> parse(String key) => [
            for (final item in (jsonMap[key] as List? ?? []))
              DemandPoint(DateTime.parse(item['date'] as String), (item['gallons'] as num).toDouble()),
          ];
      return ForecastResult(
        parse('history'),
        parse('forecast'),
        jsonMap['modelVersion'] as String?,
        isOfflineCache: true,
        cachedAt: tsStr != null ? DateTime.tryParse(tsStr) : null,
      );
    } catch (e) {
      debugPrint('Failed to load forecast cache: $e');
      return null;
    }
  }
}

/// One row of `forecast_summaries` (written by wacky_forecast.py):
/// a forecast total for tomorrow, each of the next 4 weeks, or 30 days.
class ForecastSummary {
  final String period; // tomorrow | week_1..week_4 | next_30d
  final DateTime start;
  final DateTime end;
  final double predicted;
  final double low;
  final double high;
  final double knownOrders;
  final String modelVersion;

  const ForecastSummary({
    required this.period,
    required this.start,
    required this.end,
    required this.predicted,
    required this.low,
    required this.high,
    required this.knownOrders,
    required this.modelVersion,
  });

  String get label => switch (period) {
        'tomorrow' => 'Tomorrow',
        'week_1' => 'Next 7 days',
        'week_2' => 'Week 2',
        'week_3' => 'Week 3',
        'week_4' => 'Week 4',
        'next_30d' => 'Next 30 days',
        _ => period,
      };

  static const order = ['tomorrow', 'week_1', 'week_2', 'week_3', 'week_4', 'next_30d'];

  /// Newest run's primary-model rows, in [order].
  static Future<List<ForecastSummary>> loadLatest() async {
    final db = Supabase.instance.client;
    final latest = await db
        .from('forecast_summaries')
        .select('run_date')
        .eq('is_primary', true)
        .order('run_date', ascending: false)
        .limit(1);
    final list = List<Map<String, dynamic>>.from(latest as List);
    if (list.isEmpty) return const [];
    final rows = await db
        .from('forecast_summaries')
        .select()
        .eq('is_primary', true)
        .eq('run_date', list.first['run_date']);
    double n(dynamic v) => (v as num?)?.toDouble() ?? 0;
    final out = [
      for (final r in List<Map<String, dynamic>>.from(rows as List))
        ForecastSummary(
          period: '${r['period']}',
          start: DateTime.parse('${r['start_date']}'),
          end: DateTime.parse('${r['end_date']}'),
          predicted: n(r['predicted_gallons']),
          low: n(r['low_gallons']),
          high: n(r['high_gallons']),
          knownOrders: n(r['known_orders_gallons']),
          modelVersion: '${r['model_version'] ?? ''}',
        ),
    ];
    out.sort((a, b) => order.indexOf(a.period).compareTo(order.indexOf(b.period)));
    return out;
  }
}
