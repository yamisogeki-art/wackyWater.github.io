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
  static const String _cacheKey = 'cached_forecast_result_v9';
  static const String _cacheTimestampKey = 'cached_forecast_timestamp_v9';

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

  Future<(List<DemandPoint>, String?)> _fetchForecast(int historyDays, String? modelKey) async {
    final from = isoDate(DateTime.now().subtract(Duration(days: historyDays)));
    var q = _db
        .from('forecasts')
        .select('forecast_date, predicted_gallons, model_version, is_primary')
        .gte('forecast_date', from);
    if (modelKey != null) q = q.eq('model_version', modelKey); // e.g. the rank-1 model
    final rows = List<Map<String, dynamic>>.from(
        await q.order('forecast_date', ascending: true).timeout(const Duration(seconds: 10)));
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

  /// Loads history and forecasts. [modelKey] = only that model's forecasts (the Dashboard passes
  /// the rank-1 model); null = the row marked is_primary. If [modelKey] has no forecasts, the
  /// primary is used. Falls back to the last cached result only when Supabase cannot be reached.
  Future<ForecastResult> load({int historyDays = 365, String? modelKey}) async {
    try {
      final history = await _fetchHistory(historyDays);
      var (forecast, model) = await _fetchForecast(historyDays, modelKey);
      if (forecast.isEmpty && modelKey != null) (forecast, model) = await _fetchForecast(historyDays, null);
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
  /// False when the app was built without FORECAST_API_KEY (for example the
  /// web app): then the app cannot start a forecast, the forecasting program
  /// (nightly job or `python wacky_forecast.py`) makes new ones instead.
  static bool get canRunFromApp => forecastApiKey.isNotEmpty;

  static const String notRunnableHere =
      'This version of the app cannot start a forecast itself. New forecasts are made by the '
      'forecasting program (the nightly job, or "python wacky_forecast.py" on the computer); '
      'they appear here after you refresh.';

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

/// One model's (or baseline's) test scores from the latest training run (model_metrics).
class ModelScore {
  final String key; // lstm | lightgbm | xgboost | arima | linear | baseline | baseline_30 | naive_1 | naive_7
  final double? wape, mae, rmse, mape;
  final int? n;
  const ModelScore({required this.key, this.wape, this.mae, this.rmse, this.mape, this.n});

  /// The 5 models that are ranked.
  static const modelKeys = ['lstm', 'lightgbm', 'xgboost', 'arima', 'linear'];

  /// Baselines (BASELINES in wacky_forecast.py): shown under the ranking, never ranked.
  static const baselineLabels = {
    'baseline': '7-day average',
    'baseline_30': '30-day average',
    'naive_1': 'Yesterday',
    'naive_7': 'Same day last week',
  };

  bool get isBaseline => baselineLabels.containsKey(key);

  String get label => baselineLabels[key] ?? ForecastService.displayName(key);

  double? metric(String m) => switch (m) {
        'mae' => mae,
        'rmse' => rmse,
        'mape' => mape,
        _ => wape,
      };
}

/// Ranking of the 5 models on the SAME test days (one training run), best first.
/// Ranked by [by] (wape | mae | rmse | mape); ties broken by WAPE, MAE, RMSE, MAPE.
/// Lower is better for all four. Baselines are not ranked; they are the bars to beat.
/// [scope] = daily_total (1 day ahead) | weekly_total (7-day total) | monthly_total (30-day total).
class ModelRanking {
  final List<ModelScore> ranked;
  final List<ModelScore> baselines; // in ModelScore.baselineLabels order
  final DateTime runAt;
  final String by;
  final String scope;
  const ModelRanking(this.ranked, this.baselines, this.runAt, this.by, [this.scope = 'daily_total']);

  static const metrics = ['wape', 'mae', 'rmse', 'mape'];
  static const metricLabels = {'wape': 'WAPE', 'mae': 'MAE', 'rmse': 'RMSE', 'mape': 'MAPE'};
  static const scopes = ['daily_total', 'weekly_total', 'monthly_total'];
  static const scopeLabels = {'daily_total': 'Daily', 'weekly_total': 'Weekly', 'monthly_total': 'Monthly'};

  ModelScore? get best => ranked.isEmpty ? null : ranked.first;

  /// The 7-day-average baseline (the main bar to beat), if it was saved.
  ModelScore? get baseline {
    for (final b in baselines) {
      if (b.key == 'baseline') return b;
    }
    return null;
  }

  /// The baseline with the lowest [m]: the hardest bar to beat.
  ModelScore? bestBaseline([String m = 'wape']) {
    ModelScore? out;
    for (final b in baselines) {
      final v = b.metric(m);
      if (v != null && (out == null || v < out.metric(m)!)) out = b;
    }
    return out;
  }

  /// True / false when both scores exist, else null. Compares with the 7-day baseline.
  bool? beatsBaseline(ModelScore s, [String m = 'wape']) {
    final a = s.metric(m), b = baseline?.metric(m);
    return a == null || b == null ? null : a < b;
  }

  /// True / false when both scores exist, else null. Compares with the best baseline.
  bool? beatsAllBaselines(ModelScore s, [String m = 'wape']) {
    final a = s.metric(m), b = bestBaseline(m)?.metric(m);
    return a == null || b == null ? null : a < b;
  }

  /// Lowest value of [m] among the ranked models (to highlight the best in each column).
  double? bestOf(String m) {
    final v = [for (final s in ranked) if (s.metric(m) != null) s.metric(m)!];
    return v.isEmpty ? null : v.reduce((a, b) => a < b ? a : b);
  }

  ModelRanking sortedBy(String m) => ModelRanking(_sort(ranked, m), baselines, runAt, m, scope);

  static List<ModelScore> _sort(List<ModelScore> list, String by) {
    int cmp(double? a, double? b) => a == null && b == null
        ? 0
        : a == null
            ? 1
            : b == null
                ? -1
                : a.compareTo(b);
    final order = [by, ...metrics.where((m) => m != by)];
    return [...list]..sort((x, y) {
        for (final m in order) {
          final c = cmp(x.metric(m), y.metric(m));
          if (c != 0) return c;
        }
        return 0;
      });
  }

  /// Latest training run only, so every model is scored on the same test days.
  /// Only the 5 models are ranked; the 4 baselines are returned separately.
  /// Any other model_version in the table is ignored.
  static Future<ModelRanking?> loadLatest({String by = 'wape', String scope = 'daily_total'}) async {
    final db = Supabase.instance.client;
    final latest = List<Map<String, dynamic>>.from(await db
        .from('model_metrics')
        .select('run_at')
        .eq('scope', scope)
        .inFilter('model_version', ModelScore.modelKeys)
        .order('run_at', ascending: false)
        .limit(1));
    if (latest.isEmpty) return null;
    final runAt = latest.first['run_at'];
    final rows = List<Map<String, dynamic>>.from(await db
        .from('model_metrics')
        .select('model_version, mae, rmse, mape, wape, n')
        .eq('scope', scope)
        .eq('run_at', runAt));
    double? d(dynamic v) => (v as num?)?.toDouble();
    final baselines = <ModelScore>[];
    final models = <ModelScore>[];
    for (final r in rows) {
      final s = ModelScore(
        key: '${r['model_version']}'.toLowerCase(),
        wape: d(r['wape']),
        mae: d(r['mae']),
        rmse: d(r['rmse']),
        mape: d(r['mape']),
        n: (r['n'] as num?)?.toInt(),
      );
      if (s.isBaseline) {
        baselines.add(s);
      } else if (ModelScore.modelKeys.contains(s.key)) {
        models.add(s);
      }
    }
    if (models.isEmpty) return null;
    final order = ModelScore.baselineLabels.keys.toList();
    baselines.sort((a, b) => order.indexOf(a.key).compareTo(order.indexOf(b.key)));
    return ModelRanking(_sort(models, by), baselines, DateTime.parse('$runAt').toLocal(), by, scope);
  }
}