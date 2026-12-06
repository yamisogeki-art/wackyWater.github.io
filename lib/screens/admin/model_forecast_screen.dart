// Admin "Forecast" screen: one tab per model (LSTM, LightGBM, XGBoost, ARIMA,
// Linear Regression).
//
// Data flow
//   daily_sales --(forecasting/wacky_forecast.py)--> forecasts, model_metrics,
//                                                    forecast_summaries, area_forecasts
//   This screen reads:
//     daily_sales_totals  actual gallons per day
//     forecasts           stored daily forecasts, one row per (date, model)
//     model_metrics       backtest scores of the last training run (+ 7-day baseline)
//     daily_sales         each barangay's share of the last 28 days of sales
//   All 5 models are shown the same way; no model is marked as primary here.
//   Weekly / 30-day totals and the barangay plan come from each model's own forecast.
//   "Live" accuracy is computed here: stored forecast vs. the actual gallons.

import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../constants/ops_config.dart';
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
      'Recurrent neural network that reads the last 14 days of gallons plus the weekday, '
      'holidays and weather of the day being forecast.'),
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
  final List<ModelPoint> chartPoints; // last 14 days + next 7
  final List<ModelPoint> history; // past days with forecast and actual, newest first
  final Map<DateTime, double> upcoming; // tomorrow onward, this model only
  final double? todayForecast, tomorrowForecast, sevenDayTotal;
  final double? liveMae, liveRmse, liveMape;
  final int comparedDays;
  final BacktestScore? backtest;
  final BacktestScore? baseline;
  final String? warningMessage;

  const ModelForecastResult({
    required this.model,
    required this.chartPoints,
    required this.history,
    this.upcoming = const {},
    required this.todayForecast,
    required this.tomorrowForecast,
    required this.sevenDayTotal,
    required this.liveMae,
    required this.liveRmse,
    required this.liveMape,
    required this.comparedDays,
    required this.backtest,
    required this.baseline,
    required this.warningMessage,
  });

  double? get avgDaily => sevenDayTotal == null ? null : sevenDayTotal! / 7;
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

// ---------------------------------------------------------------------------
// Service: stored forecasts + actuals -> ModelForecastResult
// ---------------------------------------------------------------------------

class ModelForecastService {
  final ModelForecastRepository _repo;
  ModelForecastService(this._repo);

  Future<ModelForecastResult> run(ForecastModelType model, Map<DateTime, double> actuals) async {
    final today = _day(DateTime.now());
    final forecasts = await _repo.fetchForecasts(model, _addDays(today, -kAccuracyWindowDays));
    BacktestScore? backtest, baseline;
    try {
      (backtest, baseline) = await _repo.fetchBacktest(model);
    } catch (_) {} // scores are optional

    if (forecasts.isEmpty) {
      return ModelForecastResult(
        model: model,
        chartPoints: const [],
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
            '(or run wacky_forecast.py) to train the models.'
            '${model == ForecastModelType.lstm ? ' LSTM needs TensorFlow on the computer or server that runs it.' : ''}',
      );
    }

    // Live accuracy: finished days only (today is still partial).
    var n = 0, pctN = 0;
    var absSum = 0.0, sqSum = 0.0, pctSum = 0.0;
    final history = <ModelPoint>[];
    forecasts.forEach((d, p) {
      final a = actuals[d];
      if (a == null || !d.isBefore(today)) return;
      final e = p - a;
      n++;
      absSum += e.abs();
      sqSum += e * e;
      if (a > 0) {
        pctSum += e.abs() / a;
        pctN++;
      }
      history.add(ModelPoint(d, p, a));
    });
    history.sort((x, y) => y.date.compareTo(x.date));

    final tomorrow = _addDays(today, 1);
    double? sevenTotal = 0;
    for (var i = 1; i <= 7; i++) {
      final v = forecasts[_addDays(today, i)];
      if (v == null) {
        sevenTotal = null;
        break;
      }
      sevenTotal = sevenTotal! + v;
    }

    final chartStart = _addDays(today, -13), chartEnd = _addDays(today, 7);
    final dates = forecasts.keys.toList()..sort();
    final chart = [
      for (final d in dates)
        if (!d.isBefore(chartStart) && !d.isAfter(chartEnd)) ModelPoint(d, forecasts[d]!, actuals[d]),
    ];

    final warnings = <String>[];
    if (forecasts[tomorrow] == null) {
      warnings.add('Stored forecasts end on ${formatShortDate(dates.last)}. Run a new forecast to extend them.');
    }
    if (actuals.isNotEmpty) {
      final lastLog = actuals.keys.reduce((a, b) => a.isAfter(b) ? a : b);
      if (_daysBetween(lastLog, today) > 1) {
        warnings.add('The latest recorded sale is from ${formatShortDate(lastLog)}, so later forecasts '
            'are made without newer data.');
      }
    }
    if (n < 14) {
      warnings.add('Only $n past days have both a stored forecast and an actual, so the live accuracy '
          'is not reliable yet. Use the backtest scores for now.');
    }

    return ModelForecastResult(
      model: model,
      chartPoints: chart,
      history: history.take(kHistoryRows).toList(),
      upcoming: {for (final e in forecasts.entries) if (e.key.isAfter(today)) e.key: e.value},
      todayForecast: forecasts[today],
      tomorrowForecast: forecasts[tomorrow],
      sevenDayTotal: sevenTotal,
      liveMae: n == 0 ? null : absSum / n,
      liveRmse: n == 0 ? null : math.sqrt(sqSum / n),
      liveMape: pctN == 0 ? null : pctSum / pctN * 100,
      comparedDays: n,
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
        return _service.run(model, actuals);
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
  final Future<void> Function() onRefresh;

  const _ModelTab({
    super.key,
    required this.model,
    required this.future,
    required this.areaFuture,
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
          child: _ModelContent(result: snap.data!, areaFuture: widget.areaFuture),
        );
      },
    );
  }
}

class _ModelContent extends StatelessWidget {
  final ModelForecastResult result;
  final Future<Map<String, double>> areaFuture;
  const _ModelContent({required this.result, required this.areaFuture});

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
          Expanded(child: _KpiCard(title: 'NEXT 7 DAYS TOTAL', value: _g(result.sevenDayTotal), icon: Icons.water_drop_outlined)),
          const SizedBox(width: 12),
          Expanded(child: _KpiCard(title: 'AVG DAILY (NEXT 7)', value: _g(result.avgDaily), icon: Icons.bar_chart)),
        ]),
        const SizedBox(height: 12),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionLabel('Daily gallon demand'),
              const SizedBox(height: 8),
              Wrap(spacing: 16, children: [
                const _LegendDot(color: _lineBlue, label: 'Actual'),
                _LegendDot(color: _green, label: 'Forecast (${result.model.label})'),
                _LegendDot(color: AppColors.warnStrong, label: 'Target ${kDailyTargetGallons.toStringAsFixed(0)}'),
              ]),
              const SizedBox(height: 12),
              SizedBox(height: 240, child: _ForecastChart(points: result.chartPoints)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _PeriodTotalsCard(model: result.model, upcoming: result.upcoming),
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
                ? 'Backtest: not trained yet.'
                : 'Backtest from the last training (${formatShortDate(b!.runAt!)}, ${b.n ?? 0} test days)',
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
                    : '${result.model.label} does NOT beat the 7-day-average baseline on this data.',
                style: TextStyle(
                    color: beats ? _green : AppColors.warnStrong, fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ),
          const Divider(height: 28),
          Text('Live: stored forecast vs. actual, last $kAccuracyWindowDays days (finished days only)',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
          _row('MAE', _v(result.liveMae, ' gal', 2)),
          _row('RMSE', _v(result.liveRmse, ' gal', 2)),
          _row('MAPE', _v(result.liveMape, '%')),
          _row('Days compared', '${result.comparedDays}'),
          const SizedBox(height: 6),
          const Text(
            'WAPE = total error ÷ total gallons. It is the fairest single score here because MAPE '
            'blows up on low-sales days. Baseline = average of the previous 7 days.',
            style: TextStyle(fontSize: 11, color: AppColors.textMuted),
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
// Weekly / 30-day totals from this model's own daily forecasts
// ---------------------------------------------------------------------------

class _PeriodTotalsCard extends StatelessWidget {
  final ForecastModelType model;
  final Map<DateTime, double> upcoming;
  const _PeriodTotalsCard({required this.model, required this.upcoming});

  @override
  Widget build(BuildContext context) {
    final tomorrow = _addDays(_day(DateTime.now()), 1);
    const periods = [('Next 7 days', 0, 7), ('Week 2', 7, 14), ('Week 3', 14, 21), ('Week 4', 21, 28), ('Next 30 days', 0, 30)];
    final rows = <(String, DateTime, DateTime, double, int, int)>[];
    for (final (label, a, b) in periods) {
      var sum = 0.0, have = 0;
      for (var i = a; i < b; i++) {
        final v = upcoming[_addDays(tomorrow, i)];
        if (v != null) {
          sum += v;
          have++;
        }
      }
      if (have > 0) rows.add((label, _addDays(tomorrow, a), _addDays(tomorrow, b - 1), sum, have, b - a));
    }
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionLabel('${model.label} · weekly and monthly totals'),
          const SizedBox(height: 10),
          if (rows.isEmpty)
            const Text('No future forecasts stored for this model yet.')
          else
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.55,
              children: [
                for (final (label, start, end, sum, have, days) in rows)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: label == 'Next 30 days' ? AppColors.primary : AppColors.paleSurface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.borderSoft),
                    ),
                    child: DefaultTextStyle.merge(
                      style: TextStyle(color: label == 'Next 30 days' ? Colors.white : AppColors.inkDark),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                          Text('${sum.round()} gal',
                              style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  color: label == 'Next 30 days' ? Colors.white : AppColors.primary)),
                          Text(
                            '${formatShortDate(start)} – ${formatShortDate(end)} · ~${(sum / have).round()}/day'
                            '${have < days ? '\nonly $have of $days days forecast' : ''}',
                            style: TextStyle(
                                fontSize: 11.5,
                                height: 1.3,
                                color: label == 'Next 30 days' ? Colors.white70 : AppColors.textMuted),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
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
          const Text('Stored forecast vs. what was actually sold',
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
            for (final r in rows) _HistoryRow(point: r),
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
// Chart
// ---------------------------------------------------------------------------

class _ForecastChart extends StatelessWidget {
  final List<ModelPoint> points;
  const _ForecastChart({required this.points});

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) return const Center(child: Text('No data'));

    final today = _day(DateTime.now());
    final start = points.first.date;
    final span = _daysBetween(start, points.last.date);

    final actual = <FlSpot>[];
    final predicted = <FlSpot>[];
    var maxY = kDailyTargetGallons;
    for (final p in points) {
      final x = _daysBetween(start, p.date).toDouble();
      predicted.add(FlSpot(x, p.predicted));
      maxY = math.max(maxY, p.predicted);
      if (p.actual != null && p.date.isBefore(today)) {
        // today's actual is still incomplete, so it is not drawn
        actual.add(FlSpot(x, p.actual!));
        maxY = math.max(maxY, p.actual!);
      }
    }
    maxY = (maxY * 1.15).ceilToDouble();
    final todayX = _daysBetween(start, today).toDouble();

    LineChartBarData line(List<FlSpot> spots, Color c, {bool dashed = false}) => LineChartBarData(
          spots: spots,
          color: c,
          barWidth: 2.5,
          dashArray: dashed ? [6, 4] : null,
          dotData: FlDotData(
            show: true,
            getDotPainter: (s, p, b, i) =>
                FlDotCirclePainter(radius: 3.5, color: Colors.white, strokeColor: c, strokeWidth: 2),
          ),
        );

    return LineChart(
      LineChartData(
        minX: 0,
        maxX: math.max(span, 1).toDouble(),
        minY: 0,
        maxY: maxY,
        gridData: FlGridData(
          drawVerticalLine: false,
          horizontalInterval: maxY / 4,
          getDrawingHorizontalLine: (_) => const FlLine(color: Colors.black12, strokeWidth: 1),
        ),
        borderData: FlBorderData(show: false),
        extraLinesData: ExtraLinesData(
          horizontalLines: [
            HorizontalLine(y: kDailyTargetGallons, color: AppColors.warnStrong.withValues(alpha: 0.7), strokeWidth: 1.5, dashArray: [6, 4]),
          ],
          verticalLines: [
            if (todayX >= 0 && todayX <= span)
              VerticalLine(
                x: todayX,
                color: Colors.black38,
                strokeWidth: 1,
                dashArray: [4, 4],
                label: VerticalLineLabel(
                  show: true,
                  alignment: Alignment.topRight,
                  labelResolver: (_) => 'Today',
                  style: const TextStyle(fontSize: 10, color: AppColors.textMuted),
                ),
              ),
          ],
        ),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 36,
              interval: maxY / 4,
              getTitlesWidget: (v, _) =>
                  Text(v.toStringAsFixed(0), style: const TextStyle(fontSize: 10, color: AppColors.textMuted)),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              interval: 3,
              reservedSize: 28,
              getTitlesWidget: (v, _) {
                final i = v.toInt();
                if (i < 0 || i > span) return const SizedBox();
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(formatShortDate(_addDays(start, i)),
                      style: const TextStyle(fontSize: 10, color: AppColors.textMuted)),
                );
              },
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipItems: (spots) => spots
                .map((s) => LineTooltipItem(
                      s.y.toStringAsFixed(0),
                      TextStyle(color: s.bar.color, fontWeight: FontWeight.bold),
                    ))
                .toList(),
          ),
        ),
        lineBarsData: [
          line(predicted, _green, dashed: true),
          if (actual.isNotEmpty) line(actual, _lineBlue),
        ],
      ),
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

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white, border: Border.all(color: color, width: 2)),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12)),
      ]);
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
