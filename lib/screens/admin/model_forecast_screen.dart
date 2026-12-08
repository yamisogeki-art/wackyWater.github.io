// Admin "Forecast" screen: one tab per model (LSTM, LightGBM, XGBoost, ARIMA,
// Linear Regression).
//
// Data flow
//   daily_sales --(forecasting/wacky_forecast.py)--> forecasts, model_metrics,
//                                                    forecast_summaries, area_forecasts
//   This screen reads:
//     daily_sales_totals  actual gallons per day
//     forecasts           stored daily forecasts, one row per (date, model)
//     model_metrics       test scores of the last training run (+ 7-day baseline)
//     daily_sales         each barangay's share of the last 28 days of sales
//   All 5 models are shown the same way; no model is marked as primary here.
//   Every model forecasts 7 days: today + the next 6 (AHEAD in wacky_forecast.py).
//   Test period: kTestStart -> the day before the last training (TEST_START in wacky_forecast.py).
//   Day-by-day comparison (model_backtest, supabase/13): every model's test prediction for each
//   day from kTestStart (Nov 3, 2026) to the last finished day, from the latest training run.
//   All models are tested on the same days, so "Days compared" is the same on every tab.
//   Each model was trained only on days before Nov 3 and predicts each test day from the real
//   sales up to the day before. If model_backtest is empty (scripts not re-run yet), the
//   saved forecasts are compared instead, on the days every model has one.
//   "Saved forecasts" = stored forecast (made before the day) vs. actual: real-use accuracy.
//   MAPE leaves out very low days (< 30% of a normal day), the same rule as the Python.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../constants/ops_config.dart';
import '../../widgets/demand_chart.dart';
import '../../services/forecast_service.dart' as svc;
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../utils/validators.dart';
import '../../widgets/wave_header.dart';
import 'admin_drawer.dart';

/// Past days of stored forecasts compared with actuals for "live" accuracy.
const int kAccuracyWindowDays = 60;

/// Rows shown in the Forecast History card.
const int kHistoryRows = 14;

/// Days of sales used to split a forecast across barangays.
const int kAreaShareWindowDays = 28;

/// Days each model forecasts: today + the next 6 (AHEAD in wacky_forecast.py).
const int kAheadDays = 7;

/// First test day (TEST_START in wacky_forecast.py). Models are tested from here to the day before training.
final DateTime kTestStart = DateTime(2026, 11, 3);

/// MAPE skips days below this share of a normal (median) day: one 5-gallon day would otherwise
/// count as a several-hundred-percent error. Same rule as metrics() in wacky_forecast.py.
const double kMapeMinShare = 0.3;

const _green = Color(0xFF15803D);
const _lineBlue = AppColors.deepOcean;
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
DateTime _addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);
int _daysBetween(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

DateTime _parseDay(dynamic v) {
  final s = v.toString();
  return _day(DateTime.parse(s.length > 10 ? s.substring(0, 10) : s));
}

String _long(DateTime d) => '${_weekdays[d.weekday - 1]}, ${formatShortDate(d)}';
String _g(double? v) => v == null ? '—' : v.toStringAsFixed(0);
double? _num(dynamic v) => (v as num?)?.toDouble();

// ---------------------------------------------------------------------------
// Models
// ---------------------------------------------------------------------------

enum ForecastModelType {
  lstm('lstm', 'LSTM',
      'Recurrent neural network that reads the last 14 days of gallons, the weekday, holidays and '
          'weather, and predicts how far each day will be above or below the 28-day average. '
          'The average of 5 networks.'),
  lightgbm('lightgbm', 'LightGBM',
      'Gradient-boosted trees on lagged gallons, rolling averages and calendar features. '
          'Forecasts further ahead by feeding its own predictions back in.'),
  xgboost('xgboost', 'XGBoost',
      'Gradient-boosted trees with the same features as LightGBM, used as a comparison model.'),
  arima('arima', 'ARIMA',
      'Seasonal ARIMA with a 7-day cycle. A classical statistical model that uses only the past '
          'daily gallon totals.'),
  linear('linear', 'Linear Regression',
      'Linear regression on yesterday, last week, the 7- and 28-day averages and the weekday. '
          'The simplest learned model.');

  final String key;
  final String label;
  final String description;
  const ForecastModelType(this.key, this.label, this.description);
}

class ModelPoint {
  final DateTime date;
  final double predicted;
  final double? actual;
  const ModelPoint(this.date, this.predicted, this.actual);
  double? get error => actual == null ? null : predicted - actual!;
}

/// One row of model_metrics (scope daily_total).
class BacktestScore {
  final double? mae, rmse, mape, wape;
  final int? n;
  final DateTime? runAt;
  const BacktestScore({this.mae, this.rmse, this.mape, this.wape, this.n, this.runAt});

  factory BacktestScore.fromRow(Map<String, dynamic> r) => BacktestScore(
    mae: _num(r['mae']),
    rmse: _num(r['rmse']),
    mape: _num(r['mape']),
    wape: _num(r['wape']),
    n: (r['n'] as num?)?.toInt(),
    runAt: DateTime.tryParse('${r['run_at']}')?.toLocal(),
  );
}

class ModelForecastResult {
  final ForecastModelType model;
  final Map<DateTime, double> actuals; // finished days only
  final Map<DateTime, double> pastForecasts; // stored forecasts for finished days
  final List<ModelPoint> history; // past days with forecast and actual, newest first
  final Map<DateTime, double> upcoming; // today .. today + 6, this model only
  final double? todayForecast, tomorrowForecast, sevenDayTotal;
  final int sevenDayCount; // days of the 7 that have a forecast
  final double? liveMae, liveRmse, liveMape, liveWape;
  final int mapeSkipped; // finished days left out of MAPE (very low sales)
  final int comparedDays;
  final int comparedModels; // models that share the compared days
  final bool fromBacktest; // day rows = test predictions from Nov 3 (else saved forecasts)
  final int savedDays; // saved forecasts compared (real use), same days for every model
  final double? savedWape;
  final BacktestScore? backtest;
  final BacktestScore? baseline;
  final String? warningMessage;

  const ModelForecastResult({
    required this.model,
    this.actuals = const {},
    this.pastForecasts = const {},
    required this.history,
    this.upcoming = const {},
    required this.todayForecast,
    required this.tomorrowForecast,
    required this.sevenDayTotal,
    this.sevenDayCount = 7,
    required this.liveMae,
    required this.liveRmse,
    required this.liveMape,
    this.liveWape,
    this.mapeSkipped = 0,
    required this.comparedDays,
    this.comparedModels = 1,
    this.fromBacktest = false,
    this.savedDays = 0,
    this.savedWape,
    required this.backtest,
    required this.baseline,
    required this.warningMessage,
  });

  double? get avgDaily => sevenDayTotal == null || sevenDayCount == 0 ? null : sevenDayTotal! / sevenDayCount;
}

// ---------------------------------------------------------------------------
// Repository
// ---------------------------------------------------------------------------

class ModelForecastRepository {
  final SupabaseClient _db;
  ModelForecastRepository([SupabaseClient? client]) : _db = client ?? Supabase.instance.client;

  static const _page = 1000; // Supabase returns at most 1000 rows per request

  Future<List<Map<String, dynamic>>> _paged(
      Future<List<Map<String, dynamic>>> Function(int from, int to) query) async {
    final all = <Map<String, dynamic>>[];
    var from = 0;
    while (true) {
      final rows = await query(from, from + _page - 1);
      all.addAll(rows);
      if (rows.length < _page) break;
      from += _page;
    }
    return all;
  }

  /// Actual gallons per day (every channel). Days with no sales are absent.
  Future<Map<DateTime, double>> fetchActuals(DateTime from) async {
    final rows = await _paged((a, b) async => List<Map<String, dynamic>>.from(await _db
        .from('daily_sales_totals')
        .select('sale_date, gallons')
        .gte('sale_date', isoDate(from))
        .order('sale_date', ascending: true)
        .range(a, b)));
    return {
      for (final r in rows)
        if (r['sale_date'] != null && r['gallons'] != null) _parseDay(r['sale_date']): (r['gallons'] as num).toDouble(),
    };
  }

  /// Stored forecasts for one model, date -> gallons.
  Future<Map<DateTime, double>> fetchForecasts(ForecastModelType model, DateTime from) async {
    final rows = await _paged((a, b) async => List<Map<String, dynamic>>.from(await _db
        .from('forecasts')
        .select('forecast_date, predicted_gallons')
        .eq('model_version', model.key)
        .gte('forecast_date', isoDate(from))
        .order('forecast_date', ascending: true)
        .range(a, b)));
    return {
      for (final r in rows)
        if (r['forecast_date'] != null && r['predicted_gallons'] != null)
          _parseDay(r['forecast_date']): (r['predicted_gallons'] as num).toDouble(),
    };
  }

  /// Latest backtest score of [model] and the baseline from the same run.
  Future<(BacktestScore?, BacktestScore?)> fetchBacktest(ForecastModelType model) async {
    final rows = List<Map<String, dynamic>>.from(await _db
        .from('model_metrics')
        .select('run_at, mae, rmse, mape, wape, n')
        .eq('model_version', model.key)
        .eq('scope', 'daily_total')
        .order('run_at', ascending: false)
        .limit(1));
    if (rows.isEmpty) return (null, null);
    final mine = BacktestScore.fromRow(rows.first);
    final base = List<Map<String, dynamic>>.from(await _db
        .from('model_metrics')
        .select('run_at, mae, rmse, mape, wape, n')
        .eq('model_version', 'baseline')
        .eq('scope', 'daily_total')
        .eq('run_at', rows.first['run_at'])
        .limit(1));
    return (mine, base.isEmpty ? null : BacktestScore.fromRow(base.first));
  }

  /// Each barangay's share of delivered gallons over the last [days] days
  /// (deliveries + gallon logs; walk-ins happen at the station). Shares add up to 1.
  Future<Map<String, double>> fetchAreaShares(int days) async {
    final from = _addDays(_day(DateTime.now()), -days);
    final rows = await _paged((a, b) async => List<Map<String, dynamic>>.from(await _db
        .from('daily_sales')
        .select('area, gallons')
        .inFilter('channel', ['delivery', 'manual_log'])
        .gte('sale_date', isoDate(from))
        .range(a, b)));
    final totals = <String, double>{};
    for (final r in rows) {
      final area = '${r['area'] ?? ''}'.trim();
      final g = _num(r['gallons']) ?? 0;
      if (area.isEmpty || g <= 0) continue;
      totals[area] = (totals[area] ?? 0) + g;
    }
    final sum = totals.values.fold<double>(0, (a, b) => a + b);
    return sum <= 0 ? {} : {for (final e in totals.entries) e.key: e.value / sum};
  }
}

/// Sale types (daily_sales.source, supabase/12). Every type is in the daily total the models learn from.
const kSourceLabels = {
  'app_order': 'App orders',
  'direct_order': 'Direct orders',
  'walk_in': 'Walk-ins',
  'gallon_log': 'Gallon logs',
};

extension BacktestDays on ModelForecastRepository {
  /// Latest training run's day-by-day test results: model key -> date -> (predicted, actual).
  /// Empty when supabase/13 is not run or the scripts have not saved any yet.
  Future<Map<String, Map<DateTime, (double, double)>>> fetchBacktestDays() async {
    final db = Supabase.instance.client;
    final latest = List<Map<String, dynamic>>.from(
        await db.from('model_backtest').select('run_at').order('run_at', ascending: false).limit(1));
    if (latest.isEmpty) return {};
    final rows = await _paged((a, b) async => List<Map<String, dynamic>>.from(await db
        .from('model_backtest')
        .select('model_version, forecast_date, predicted_gallons, actual_gallons')
        .eq('run_at', latest.first['run_at'])
        .gte('forecast_date', isoDate(kTestStart))
        .order('forecast_date', ascending: true)
        .range(a, b)));
    final out = <String, Map<DateTime, (double, double)>>{};
    for (final r in rows) {
      final p = _num(r['predicted_gallons']), a = _num(r['actual_gallons']);
      if (p == null || a == null || r['forecast_date'] == null) continue;
      out.putIfAbsent('${r['model_version']}', () => {})[_parseDay(r['forecast_date'])] = (p, a);
    }
    return out;
  }
}

extension SourceShares on ModelForecastRepository {
  /// Each sale type's share of all gallons over the last [days] days. Shares add up to 1.
  Future<Map<String, double>> fetchSourceShares(int days) async {
    final from = _addDays(_day(DateTime.now()), -days);
    final rows = List<Map<String, dynamic>>.from(await Supabase.instance.client
        .from('daily_sales_by_source')
        .select('source, gallons')
        .gte('sale_date', isoDate(from))
        .lt('sale_date', isoDate(_day(DateTime.now())))
        .limit(1000));
    final totals = <String, double>{};
    for (final r in rows) {
      final g = _num(r['gallons']) ?? 0;
      if (g > 0) totals['${r['source']}'] = (totals['${r['source']}'] ?? 0) + g;
    }
    final sum = totals.values.fold<double>(0, (a, b) => a + b);
    return sum <= 0 ? {} : {for (final e in totals.entries) e.key: e.value / sum};
  }
}

// ---------------------------------------------------------------------------
// Service: stored forecasts + actuals -> ModelForecastResult
// ---------------------------------------------------------------------------

class ModelForecastService {
  final ModelForecastRepository _repo;
  ModelForecastService(this._repo);

  /// [forecasts] = this model's stored forecasts; [commonDays] = finished days on which every model
  /// with forecasts has one. [testDays] = this model's day-by-day test predictions from Nov 3
  /// (date -> (predicted, actual)), already limited to the days every model has; when given,
  /// the scores and history use these, else the saved forecasts on [commonDays].
  Future<ModelForecastResult> run(ForecastModelType model, Map<DateTime, double> actuals,
      Map<DateTime, double> forecasts, Set<DateTime> commonDays, int comparedModels,
      {Map<DateTime, (double, double)>? testDays, int testModels = 0}) async {
    final today = _day(DateTime.now());
    BacktestScore? backtest, baseline;
    try {
      (backtest, baseline) = await _repo.fetchBacktest(model);
    } catch (_) {} // scores are optional

    if (forecasts.isEmpty) {
      return ModelForecastResult(
        model: model,
        actuals: {for (final e in actuals.entries) if (e.key.isBefore(today)) e.key: e.value},
        history: const [],
        todayForecast: null,
        tomorrowForecast: null,
        sevenDayTotal: null,
        liveMae: null,
        liveRmse: null,
        liveMape: null,
        comparedDays: 0,
        backtest: backtest,
        baseline: baseline,
        warningMessage: 'No ${model.label} forecasts are stored yet. Press "Run new forecast" '
            '(or run wacky_forecast.py on your laptop).'
            '${model == ForecastModelType.lstm ? ' LSTM needs TensorFlow on the computer or server that runs it.' : ''}',
      );
    }

    // Finished days only (today is still partial). The history card shows all of this model's days;
    // the live scores use only the days shared by every model.
    final history = <ModelPoint>[];
    forecasts.forEach((d, p) {
      final a = actuals[d];
      if (a != null && d.isBefore(today)) history.add(ModelPoint(d, p, a));
    });
    history.sort((x, y) => y.date.compareTo(x.date));
    final saved = [for (final h in history) if (commonDays.contains(h.date)) h];
    final savedAbs = saved.fold<double>(0, (a, h) => a + h.error!.abs());
    final savedAct = saved.fold<double>(0, (a, h) => a + h.actual!);
    final fromTest = testDays != null && testDays.isNotEmpty;
    final scored = fromTest
        ? ([for (final e in testDays.entries) ModelPoint(e.key, e.value.$1, e.value.$2)]
          ..sort((x, y) => y.date.compareTo(x.date)))
        : saved;
    final n = scored.length;
    var absSum = 0.0, sqSum = 0.0, actSum = 0.0;
    for (final h in scored) {
      final e = h.error!;
      absSum += e.abs();
      sqSum += e * e;
      actSum += h.actual!;
    }
    // MAPE: skip very low days (closed / half days, sales not logged), like the Python.
    final sorted = [for (final h in scored) if (h.actual! > 0) h.actual!]..sort();
    final median = sorted.isEmpty ? 0.0 : sorted[sorted.length ~/ 2];
    var pctSum = 0.0, pctN = 0;
    for (final h in scored) {
      if (h.actual! > 0 && h.actual! >= kMapeMinShare * median) {
        pctSum += h.error!.abs() / h.actual!;
        pctN++;
      }
    }

    final tomorrow = _addDays(today, 1);
    // Next 7 days = today + the next 6 (what the Python saves).
    var sevenSum = 0.0, sevenDays = 0;
    for (var i = 0; i < kAheadDays; i++) {
      final v = forecasts[_addDays(today, i)];
      if (v != null) {
        sevenSum += v;
        sevenDays++;
      }
    }
    final double? sevenTotal = sevenDays == 0 ? null : sevenSum;

    final warnings = <String>[];
    if (forecasts[today] == null && forecasts[tomorrow] == null) {
      warnings.add('No forecast for today yet. Press "Run new forecast" to make the next 7 days.');
    }
    if (actuals.isNotEmpty) {
      final lastLog = actuals.keys.reduce((a, b) => a.isAfter(b) ? a : b);
      if (_daysBetween(lastLog, today) > 1) {
        warnings.add('The latest recorded sale is from ${formatShortDate(lastLog)}, so later forecasts '
            'are made without newer data.');
      }
    }
    if (n < 7 && !fromTest) {
      warnings.add('Only $n past day${n == 1 ? '' : 's'} have a stored forecast from every model and an actual, so '
          'the live accuracy is not reliable yet. Use the test scores for now.');
    }

    return ModelForecastResult(
      model: model,
      actuals: {for (final e in actuals.entries) if (e.key.isBefore(today)) e.key: e.value},
      pastForecasts: {for (final e in forecasts.entries) if (e.key.isBefore(today)) e.key: e.value},
      history: scored, // same days as every other model
      upcoming: {
        for (var i = 0; i < kAheadDays; i++)
          if (forecasts[_addDays(today, i)] != null) _addDays(today, i): forecasts[_addDays(today, i)]!,
      },
      todayForecast: forecasts[today],
      tomorrowForecast: forecasts[tomorrow],
      sevenDayTotal: sevenTotal,
      sevenDayCount: sevenDays,
      liveMae: n == 0 ? null : absSum / n,
      liveRmse: n == 0 ? null : math.sqrt(sqSum / n),
      liveMape: pctN == 0 ? null : pctSum / pctN * 100,
      liveWape: actSum <= 0 ? null : absSum / actSum * 100,
      mapeSkipped: n - pctN,
      comparedDays: n,
      comparedModels: fromTest ? testModels : comparedModels,
      fromBacktest: fromTest,
      savedDays: saved.length,
      savedWape: savedAct <= 0 ? null : savedAbs / savedAct * 100,
      backtest: backtest,
      baseline: baseline,
      warningMessage: warnings.isEmpty ? null : warnings.join('\n'),
    );
  }
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

class ModelForecastScreen extends StatefulWidget {
  const ModelForecastScreen({super.key});

  @override
  State<ModelForecastScreen> createState() => _ModelForecastScreenState();
}

class _ModelForecastScreenState extends State<ModelForecastScreen> with SingleTickerProviderStateMixin {
  final _repo = ModelForecastRepository();
  late final ModelForecastService _service = ModelForecastService(_repo);
  final Map<ForecastModelType, Future<ModelForecastResult>> _cache = {};
  late final TabController _tabController;
  late Future<Map<DateTime, double>> _actualsFuture;
  late Future<Map<String, double>> _areaFuture; // barangay shares
  late Future<Map<ForecastModelType, Map<DateTime, double>>> _forecastsFuture; // every model
  late Future<Map<String, double>> _sourceFuture; // sale-type shares
  late Future<Map<String, Map<DateTime, (double, double)>>> _testFuture; // day-by-day test from Nov 3
  bool _running = false;
  int _generation = 0; // bumps on reload so tabs rebuild their content

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: ForecastModelType.values.length, vsync: this);
    _fetchShared();
  }

  void _fetchShared() {
    final today = _day(DateTime.now());
    _actualsFuture = _repo.fetchActuals(_addDays(today, -(kAccuracyWindowDays + 30)));
    _areaFuture = _repo.fetchAreaShares(kAreaShareWindowDays);
    _forecastsFuture = _fetchAllForecasts(_addDays(today, -kAccuracyWindowDays));
    _sourceFuture = _repo.fetchSourceShares(kAreaShareWindowDays);
    _testFuture = _repo.fetchBacktestDays().catchError((_) => <String, Map<DateTime, (double, double)>>{});
  }

  Future<Map<ForecastModelType, Map<DateTime, double>>> _fetchAllForecasts(DateTime from) async {
    final lists = await Future.wait([for (final m in ForecastModelType.values) _repo.fetchForecasts(m, from)]);
    return {for (var i = 0; i < lists.length; i++) ForecastModelType.values[i]: lists[i]};
  }

  /// Finished days with an actual on which EVERY model that has past forecasts has one.
  /// A model with no past forecasts at all (e.g. LSTM never ran) is left out, otherwise
  /// nothing could be compared; its tab shows no live scores.
  static (Set<DateTime>, int) _commonDays(
      Map<ForecastModelType, Map<DateTime, double>> all, Map<DateTime, double> actuals) {
    final today = _day(DateTime.now());
    Set<DateTime>? common;
    var models = 0;
    for (final f in all.values) {
      final days = {for (final d in f.keys) if (d.isBefore(today) && actuals[d] != null) d};
      if (days.isEmpty) continue;
      models++;
      common = common == null ? days : common.intersection(days);
    }
    return (common ?? <DateTime>{}, models);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _reloadAll() async {
    setState(() {
      _cache.clear();
      _generation++;
      _fetchShared();
    });
    await _actualsFuture.catchError((_) => <DateTime, double>{});
  }

  Future<void> _runForecast() async {
    if (!svc.ForecastService.canRunFromApp) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Run new forecast'),
          content: const Text(svc.ForecastService.notRunnableHere),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );
      return;
    }
    setState(() => _running = true);
    try {
      await svc.ForecastService().triggerServerForecast();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Training started on the server. Pull down to refresh in a few minutes.'),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendlyError(e)), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<ModelForecastResult> _load(ForecastModelType model) => _cache.putIfAbsent(model, () async {
    final actuals = await _actualsFuture;
    final all = await _forecastsFuture;
    final (common, models) = _commonDays(all, actuals);
    // Day-by-day test from Nov 3: keep only days every tested model has (normally all test days).
    final test = await _testFuture;
    Set<DateTime>? testCommon;
    var testModels = 0;
    for (final m in ForecastModelType.values) {
      final days = test[m.key]?.keys.toSet();
      if (days == null || days.isEmpty) continue;
      testModels++;
      testCommon = testCommon == null ? days : testCommon.intersection(days);
    }
    final mine = test[model.key];
    return _service.run(model, actuals, all[model] ?? const {}, common, models,
        testDays: mine == null || testCommon == null
            ? null
            : {for (final e in mine.entries) if (testCommon.contains(e.key)) e.key: e.value},
        testModels: testModels);
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: const AdminDrawer(selected: AdminNav.forecast),
      appBar: AppBar(
        title: const Text('Demand Forecast'),
        actions: [
          IconButton(
            tooltip: 'Run new forecast',
            onPressed: _running ? null : _runForecast,
            icon: _running
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.model_training),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: [
            for (final m in ForecastModelType.values)
              Tab(text: m.label),
          ],
        ),
      ),
      body: FutureBuilder<Map<DateTime, double>>(
        future: _actualsFuture,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return _StateMessage(
              icon: Icons.error_outline,
              color: Colors.red,
              text: 'Could not load daily sales.\n${friendlyError(snap.error)}',
              onRetry: _reloadAll,
            );
          }
          if (snap.data == null || snap.data!.isEmpty) {
            return _StateMessage(
              icon: Icons.inbox_outlined,
              color: AppColors.textMuted,
              text: 'No sales recorded yet. Deliveries, walk-in sales and gallon logs appear here.',
              onRetry: _reloadAll,
            );
          }
          return TabBarView(
            controller: _tabController,
            children: [
              for (final m in ForecastModelType.values)
                _ModelTab(
                  key: ValueKey('${m.key}-$_generation'),
                  model: m,
                  future: _load(m),
                  areaFuture: _areaFuture,
                  sourceFuture: _sourceFuture,
                  onRefresh: _reloadAll,
                ),
            ],
          );
        },
      ),
    );
  }
}

class _StateMessage extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;
  final VoidCallback onRetry;
  const _StateMessage({required this.icon, required this.color, required this.text, required this.onRetry});

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 44, color: color),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// One tab per model
// ---------------------------------------------------------------------------

class _ModelTab extends StatefulWidget {
  final ForecastModelType model;
  final Future<ModelForecastResult> future;
  final Future<Map<String, double>> areaFuture;
  final Future<Map<String, double>> sourceFuture;
  final Future<void> Function() onRefresh;

  const _ModelTab({
    super.key,
    required this.model,
    required this.future,
    required this.areaFuture,
    required this.sourceFuture,
    required this.onRefresh,
  });

  @override
  State<_ModelTab> createState() => _ModelTabState();
}

class _ModelTabState extends State<_ModelTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return FutureBuilder<ModelForecastResult>(
      future: widget.future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snap.hasError || snap.data == null) {
          return _StateMessage(
            icon: Icons.error_outline,
            color: Colors.red,
            text: 'Failed to load the ${widget.model.label} forecast.\n${friendlyError(snap.error)}',
            onRetry: widget.onRefresh,
          );
        }
        return RefreshIndicator(
          onRefresh: widget.onRefresh,
          child: _ModelContent(result: snap.data!, areaFuture: widget.areaFuture, sourceFuture: widget.sourceFuture),
        );
      },
    );
  }
}

class _ModelContent extends StatelessWidget {
  final ModelForecastResult result;
  final Future<Map<String, double>> areaFuture;
  final Future<Map<String, double>> sourceFuture;
  const _ModelContent({required this.result, required this.areaFuture, required this.sourceFuture});

  @override
  Widget build(BuildContext context) {
    final today = result.todayForecast;
    final tomorrow = result.tomorrowForecast;
    final double? change = (today == null || tomorrow == null || today == 0) ? null : (tomorrow - today) / today * 100;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      children: [
        _Card(
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: AppColors.mist, borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.psychology_alt, color: AppColors.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(result.model.description, style: const TextStyle(fontSize: 13, height: 1.4)),
              ),
            ],
          ),
        ),
        if (result.warningMessage != null) ...[
          const SizedBox(height: 12),
          _Banner(text: result.warningMessage!),
        ],
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: _KpiCard(title: "TODAY'S FORECAST", value: _g(today), icon: Icons.calendar_today),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _KpiCard(
              title: "TOMORROW'S FORECAST",
              value: _g(tomorrow),
              icon: Icons.event,
              chip: change == null ? null : '${change >= 0 ? '▲' : '▼'} ${change.abs().toStringAsFixed(1)}% vs today',
              chipColor: (change ?? 0) >= 0 ? _green : Colors.red,
            ),
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: _KpiCard(
              title: 'NEXT 7 DAYS TOTAL',  // today + 6
              value: _g(result.sevenDayTotal),
              icon: Icons.water_drop_outlined,
              chip: result.sevenDayTotal != null && result.sevenDayCount < 7
                  ? 'only ${result.sevenDayCount} of 7 days forecast'
                  : null,
              chipColor: AppColors.warnStrong,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: _KpiCard(title: 'AVG DAILY (NEXT 7 DAYS)', value: _g(result.avgDaily), icon: Icons.bar_chart)),
        ]),
        const SizedBox(height: 12),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionLabel('Daily gallon demand'),
              const SizedBox(height: 10),
              DemandChart(
                actual: result.actuals,
                forecast: result.upcoming,
                pastForecast: result.pastForecasts,
                target: kDailyTargetGallons,
                forecastLabel: 'Forecast (${result.model.label})',
                height: 240,
                actualColor: _lineBlue,
                forecastColor: _green,
                targetColor: AppColors.warnStrong,
                mutedColor: AppColors.textMuted,
                accentColor: AppColors.primary,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _SevenDayCard(model: result.model, upcoming: result.upcoming),
        const SizedBox(height: 12),
        _SourceSplitCard(result: result, sourceFuture: sourceFuture),
        const SizedBox(height: 12),
        _DeliveryPlanCard(tomorrowForecast: tomorrow, areaFuture: areaFuture),
        const SizedBox(height: 12),
        _AccuracyCard(result: result),
        const SizedBox(height: 12),
        _ForecastHistoryCard(rows: result.history),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Accuracy: backtest (from Python) + live (stored forecast vs actual)
// ---------------------------------------------------------------------------

class _AccuracyCard extends StatelessWidget {
  final ModelForecastResult result;
  const _AccuracyCard({required this.result});

  String _v(double? v, String unit, [int digits = 1]) => v == null ? '—' : '${v.toStringAsFixed(digits)}$unit';

  @override
  Widget build(BuildContext context) {
    final b = result.backtest;
    final base = result.baseline;
    final beats = (b?.wape != null && base?.wape != null) ? b!.wape! < base!.wape! : null;

    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionLabel('Forecast accuracy'),
          const SizedBox(height: 4),
          Text(
            b?.runAt == null
                ? 'Test: not trained yet. Press "Run new forecast".'
                : 'Test: ${formatShortDate(kTestStart)} – ${formatShortDate(_addDays(_day(b!.runAt!), -1))} '
                '(${b.n ?? 0} days with sales) · trained ${formatShortDate(b.runAt!)}',
            style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
          const SizedBox(height: 8),
          const Row(children: [
            Expanded(flex: 3, child: SizedBox()),
            Expanded(flex: 2, child: Text('MODEL', textAlign: TextAlign.right, style: _head)),
            Expanded(flex: 2, child: Text('BASELINE', textAlign: TextAlign.right, style: _head)),
          ]),
          _cmp('WAPE', _v(b?.wape, '%'), _v(base?.wape, '%'), bold: true),
          _cmp('MAE', _v(b?.mae, ' gal'), _v(base?.mae, ' gal')),
          _cmp('RMSE', _v(b?.rmse, ' gal'), _v(base?.rmse, ' gal')),
          _cmp('MAPE', _v(b?.mape, '%'), _v(base?.mape, '%')),
          if (beats != null)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: (beats ? _green : AppColors.warnStrong).withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                beats
                    ? '${result.model.label} beats the 7-day-average baseline '
                    '(${(base!.wape! - b!.wape!).toStringAsFixed(1)} points lower WAPE).'
                    : '${result.model.label} does NOT beat the 7-day-average baseline on the test days.',
                style: TextStyle(
                    color: beats ? _green : AppColors.warnStrong, fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ),
          const Divider(height: 28),
          Text(
              result.fromBacktest
                  ? 'Day by day from ${formatShortDate(kTestStart)}, ${kTestStart.year}'
                      '${result.history.isEmpty ? '' : ' to ${formatShortDate(result.history.first.date)}'} '
                      '(test days with sales). Same days for all ${result.comparedModels} models, so the tabs '
                      'can be compared. Each day was predicted from the real sales up to the day before; '
                      'the model was trained only on days before ${formatShortDate(kTestStart)}.'
                  : 'Saved forecasts vs. actual, last $kAccuracyWindowDays days (finished days only). Same days '
                      'for all ${result.comparedModels} model${result.comparedModels == 1 ? '' : 's'} with forecasts. '
                      'Run the forecast again to compare every model day by day from '
                      '${formatShortDate(kTestStart)}, ${kTestStart.year}.',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
          _row('WAPE', _v(result.liveWape, '%')),
          _row('MAE', _v(result.liveMae, ' gal', 1)),
          _row('RMSE', _v(result.liveRmse, ' gal', 1)),
          _row('MAPE', _v(result.liveMape, '%')),
          _row('Days compared (same for every model)', '${result.comparedDays}'),
          if (result.fromBacktest)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 4),
              child: Text(
                result.savedDays == 0
                    ? 'Saved forecasts (made before each day, real use): none to compare yet.'
                    : 'Saved forecasts (made before each day, real use): ${result.savedDays} '
                        'day${result.savedDays == 1 ? '' : 's'} in common, WAPE '
                        '${result.savedWape == null ? '—' : '${result.savedWape!.toStringAsFixed(1)}%'}.',
                style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted),
              ),
            ),
          const SizedBox(height: 6),
          Text(
            'WAPE = total error ÷ total gallons sold: the main score. MAE = average miss in gallons. '
                'RMSE = like MAE but punishes big misses more. MAPE = average % miss; it leaves out very '
                'low days (under 30% of a normal day)${result.mapeSkipped > 0 ? ', ${result.mapeSkipped} here' : ''}, '
                'because one 5-gallon day can push it over 100%. Baseline = average of the previous 7 days.',
            style: const TextStyle(fontSize: 11, color: AppColors.textMuted, height: 1.35),
          ),
        ],
      ),
    );
  }

  static const _head = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.textMuted);

  Widget _cmp(String label, String a, String b, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(children: [
      Expanded(flex: 3, child: Text(label, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600))),
      Expanded(
          flex: 2,
          child: Text(a, textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w800))),
      Expanded(
          flex: 2,
          child: Text(b, textAlign: TextAlign.right, style: const TextStyle(color: AppColors.textMuted))),
    ]),
  );

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      Text(value, style: const TextStyle(fontWeight: FontWeight.w800)),
    ]),
  );
}

// ---------------------------------------------------------------------------
// 7-day forecast: today + the next 6, one bar per day
// ---------------------------------------------------------------------------

class _SevenDayCard extends StatelessWidget {
  final ForecastModelType model;
  final Map<DateTime, double> upcoming;
  const _SevenDayCard({required this.model, required this.upcoming});

  @override
  Widget build(BuildContext context) {
    final today = _day(DateTime.now());
    final days = [for (var i = 0; i < kAheadDays; i++) _addDays(today, i)];
    final have = [for (final d in days) if (upcoming[d] != null) upcoming[d]!];
    final top = math.max(kDailyTargetGallons, have.isEmpty ? 0.0 : have.reduce(math.max)) * 1.05;

    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionLabel('${model.label} · next 7 days'),
          const SizedBox(height: 4),
          Text('${formatShortDate(days.first)} – ${formatShortDate(days.last)} · bar = forecast, line = daily target',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
          const SizedBox(height: 12),
          if (have.isEmpty)
            const Text('No forecast for the next 7 days yet.')
          else
            for (final d in days)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  SizedBox(
                    width: 104,
                    child: Text(d == today ? 'Today' : _long(d),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, fontWeight: d == today ? FontWeight.w800 : FontWeight.w500)),
                  ),
                  Expanded(
                    child: LayoutBuilder(builder: (context, c) {
                      final v = upcoming[d];
                      final w = v == null ? 0.0 : c.maxWidth * v / top;
                      final t = c.maxWidth * kDailyTargetGallons / top;
                      return SizedBox(
                        height: 16,
                        child: Stack(children: [
                          Container(
                            decoration: BoxDecoration(color: AppColors.mist, borderRadius: BorderRadius.circular(8)),
                          ),
                          Container(
                            width: w,
                            decoration: BoxDecoration(
                              color: (v ?? 0) >= kDailyTargetGallons ? _green : AppColors.primary,
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          Positioned(
                            left: t - 1,
                            top: 0,
                            bottom: 0,
                            child: Container(width: 2, color: AppColors.warnStrong),
                          ),
                        ]),
                      );
                    }),
                  ),
                  SizedBox(
                    width: 56,
                    child: Text(_g(upcoming[d]),
                        textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                  ),
                ]),
              ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Forecast split by sale type (app orders / direct orders / walk-ins)
// ---------------------------------------------------------------------------

class _SourceSplitCard extends StatelessWidget {
  final ModelForecastResult result;
  final Future<Map<String, double>> sourceFuture;
  const _SourceSplitCard({required this.result, required this.sourceFuture});

  @override
  Widget build(BuildContext context) {
    final tomorrow = result.tomorrowForecast;
    final week = result.sevenDayTotal;
    const head = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.textMuted);
    return _Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SectionLabel('Forecast by sale type'),
        const SizedBox(height: 4),
        const Text('The model learns from ALL sales added up: app orders, direct orders and walk-ins.',
            style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
        const SizedBox(height: 10),
        FutureBuilder<Map<String, double>>(
          future: sourceFuture,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)));
            }
            final shares = snap.data ?? const <String, double>{};
            if (snap.hasError) {
              return const Text('Run supabase/12_sales_report_and_qr_only.sql to see the split by sale type.',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted));
            }
            if (shares.isEmpty) {
              return const Text('No sales in the last 28 days to split the forecast.',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted));
            }
            return Column(children: [
              const Row(children: [
                Expanded(flex: 4, child: Text('SALE TYPE', style: head)),
                Expanded(flex: 2, child: Text('SHARE', textAlign: TextAlign.right, style: head)),
                Expanded(flex: 3, child: Text('TOMORROW', textAlign: TextAlign.right, style: head)),
                Expanded(flex: 3, child: Text('NEXT 7 DAYS', textAlign: TextAlign.right, style: head)),
              ]),
              const Divider(height: 12),
              for (final e in kSourceLabels.entries)
                if (shares[e.key] != null || e.key != 'gallon_log')
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(children: [
                      Expanded(flex: 4, child: Text(e.value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                      Expanded(
                          flex: 2,
                          child: Text('${((shares[e.key] ?? 0) * 100).toStringAsFixed(0)}%',
                              textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
                      Expanded(
                          flex: 3,
                          child: Text(tomorrow == null ? '—' : '${(tomorrow * (shares[e.key] ?? 0)).toStringAsFixed(0)} gal',
                              textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700))),
                      Expanded(
                          flex: 3,
                          child: Text(week == null ? '—' : '${(week * (shares[e.key] ?? 0)).toStringAsFixed(0)} gal',
                              textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700))),
                    ]),
                  ),
            ]);
          },
        ),
        const SizedBox(height: 6),
        Text(
          'Split = this model\'s forecast × each sale type\'s share of the last $kAreaShareWindowDays days. '
          'The model forecasts the daily total; it does not forecast each sale type on its own.',
          style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Delivery Operation Plan
// ---------------------------------------------------------------------------

class _DeliveryPlanCard extends StatelessWidget {
  final double? tomorrowForecast;
  final Future<Map<String, double>> areaFuture;
  const _DeliveryPlanCard({required this.tomorrowForecast, required this.areaFuture});

  @override
  Widget build(BuildContext context) {
    final tomorrow = _addDays(_day(DateTime.now()), 1);
    final f = tomorrowForecast;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionLabel('Delivery operation plan'),
          const SizedBox(height: 4),
          Text(_long(tomorrow), style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
          const SizedBox(height: 12),
          if (f == null)
            const Text('No forecast for tomorrow, so no plan can be made yet.')
          else ...[
            Row(children: [
              Expanded(child: _PlanStat(label: 'Forecast', value: '${f.toStringAsFixed(0)} gal')),
              Expanded(child: _PlanStat(label: 'Daily target', value: '${kDailyTargetGallons.toStringAsFixed(0)} gal')),
              Expanded(
                child: _PlanStat(
                  label: 'Truck trips',
                  value: '${(math.max(f, kDailyTargetGallons) / kTripCapacityGallons).ceil()}',
                ),
              ),
            ]),
            const SizedBox(height: 10),
            _PlanStatus(forecast: f),
            const SizedBox(height: 14),
            const Text('Expected demand by barangay', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            const SizedBox(height: 8),
            FutureBuilder<Map<String, double>>(
              future: areaFuture,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Padding(
                    padding: EdgeInsets.all(8),
                    child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
                  );
                }
                final shares = snap.data ?? const <String, double>{};
                if (snap.hasError || shares.isEmpty) {
                  return const Text('No barangay sales in the last 28 days to split the forecast.',
                      style: TextStyle(fontSize: 12, color: AppColors.textMuted));
                }
                final sorted = shares.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
                final top = sorted.take(6).toList();
                final others = sorted.skip(6).fold<double>(0, (a, e) => a + e.value);
                return Column(children: [
                  for (final e in top) _AreaRow(area: e.key, gallons: f * e.value, share: e.value),
                  if (others > 0) _AreaRow(area: 'Other barangays', gallons: f * others, share: others),
                ]);
              },
            ),
            const SizedBox(height: 6),
            Text(
              'Barangay figures = this model\'s forecast × each barangay\'s share of the last '
                  '$kAreaShareWindowDays days of deliveries. Truck trips = the larger of forecast '
                  'and target ÷ ${kTripCapacityGallons.toStringAsFixed(0)} gal per trip, rounded up. '
                  'The Delivery Schedule picks which barangays go first.',
              style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _PlanStat extends StatelessWidget {
  final String label, value;
  const _PlanStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(fontSize: 11, color: AppColors.textMuted)),
      const SizedBox(height: 2),
      Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
    ],
  );
}

class _PlanStatus extends StatelessWidget {
  final double forecast;
  const _PlanStatus({required this.forecast});

  @override
  Widget build(BuildContext context) {
    final diff = forecast - kDailyTargetGallons;
    final over = diff > 0;
    final color = over ? AppColors.warnStrong : _green;
    final text = over
        ? 'Forecast is ${diff.toStringAsFixed(0)} gal above the daily target. Prepare extra stock and trips.'
        : 'Forecast is ${(-diff).toStringAsFixed(0)} gal under the daily target. The schedule adds the next '
        'barangays in the queue until ${kDailyTargetGallons.toStringAsFixed(0)} gal is reached.';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(12)),
      child: Text(text, style: TextStyle(color: color, fontSize: 12.5, fontWeight: FontWeight.w600)),
    );
  }
}

class _AreaRow extends StatelessWidget {
  final String area;
  final double gallons, share;
  const _AreaRow({required this.area, required this.gallons, required this.share});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Column(children: [
      Row(children: [
        Expanded(child: Text(area, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
        Text('${gallons.toStringAsFixed(0)} gal  ·  ${(share * 100).toStringAsFixed(0)}%',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
      ]),
      const SizedBox(height: 4),
      ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: LinearProgressIndicator(
          value: share.clamp(0.0, 1.0),
          minHeight: 6,
          backgroundColor: AppColors.mist,
          valueColor: const AlwaysStoppedAnimation(AppColors.primary),
        ),
      ),
    ]),
  );
}

// ---------------------------------------------------------------------------
// Forecast History
// ---------------------------------------------------------------------------

class _ForecastHistoryCard extends StatelessWidget {
  final List<ModelPoint> rows;
  const _ForecastHistoryCard({required this.rows});

  @override
  Widget build(BuildContext context) {
    const head = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.textMuted);
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionLabel('Forecast history'),
          const SizedBox(height: 4),
          const Text('Forecast vs. what was actually sold, on the days compared above',
              style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
          const SizedBox(height: 10),
          if (rows.isEmpty)
            const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('No past forecasts to compare yet.'))
          else ...[
            const Row(children: [
              Expanded(flex: 3, child: Text('DATE', style: head)),
              Expanded(flex: 2, child: Text('FORECAST', textAlign: TextAlign.right, style: head)),
              Expanded(flex: 2, child: Text('ACTUAL', textAlign: TextAlign.right, style: head)),
              Expanded(flex: 2, child: Text('ERROR', textAlign: TextAlign.right, style: head)),
            ]),
            const Divider(height: 12),
            for (final r in rows.take(kHistoryRows)) _HistoryRow(point: r),
            if (rows.length > kHistoryRows) ...[
              const SizedBox(height: 8),
              Center(
                child: OutlinedButton(
                  onPressed: () => showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
                    builder: (_) => DraggableScrollableSheet(
                      expand: false,
                      initialChildSize: 0.8,
                      builder: (_, controller) => ListView(
                        controller: controller,
                        padding: const EdgeInsets.all(16),
                        children: [
                          Text('Forecast history · ${rows.length} days',
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                          const SizedBox(height: 12),
                          for (final r in rows) _HistoryRow(point: r),
                        ],
                      ),
                    ),
                  ),
                  child: Text('View all ${rows.length} days'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  final ModelPoint point;
  const _HistoryRow({required this.point});

  @override
  Widget build(BuildContext context) {
    final err = point.error ?? 0;
    final pct = (point.actual ?? 0) > 0 ? err / point.actual! * 100 : null;
    final bad = pct != null && pct.abs() > 25; // misses over 25% are highlighted
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Expanded(
            flex: 3,
            child: Text('${_weekdays[point.date.weekday - 1]} ${formatShortDate(point.date)}',
                style: const TextStyle(fontSize: 12.5))),
        Expanded(flex: 2, child: Text(_g(point.predicted), textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
        Expanded(flex: 2, child: Text(_g(point.actual), textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
        Expanded(
          flex: 2,
          child: Text(
            '${err >= 0 ? '+' : ''}${err.toStringAsFixed(0)}',
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: bad ? Colors.red : AppColors.inkDark),
          ),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Small reusable widgets
// ---------------------------------------------------------------------------

class _Card extends StatelessWidget {
  final Widget child;
  const _Card({required this.child});

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: AppColors.borderSoft),
    ),
    child: child,
  );
}

class _KpiCard extends StatelessWidget {
  final String title, value;
  final IconData icon;
  final String? chip;
  final Color? chipColor;
  const _KpiCard({required this.title, required this.value, required this.icon, this.chip, this.chipColor});

  @override
  Widget build(BuildContext context) => _Card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Text(title,
                style: const TextStyle(color: AppColors.labelBlue, fontWeight: FontWeight.w800, fontSize: 11)),
          ),
          CircleAvatar(radius: 16, backgroundColor: AppColors.mist, child: Icon(icon, size: 16, color: AppColors.primary)),
        ]),
        const SizedBox(height: 8),
        Text(value, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: AppColors.primary)),
        const Text('Gallons', style: TextStyle(color: AppColors.textMuted)),
        const SizedBox(height: 6),
        if (chip != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: (chipColor ?? _green).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(chip!, style: TextStyle(color: chipColor, fontSize: 11, fontWeight: FontWeight.w700)),
          )
        else
          const SizedBox(height: 22),
      ],
    ),
  );
}

class _Banner extends StatelessWidget {
  final String text;
  const _Banner({required this.text});

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppColors.warnBg,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: const Color(0xFFFED7AA)),
    ),
    child: Text(text, style: const TextStyle(color: AppColors.warnText, fontSize: 13)),
  );
}