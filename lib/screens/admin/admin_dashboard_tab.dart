import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../services/admin_notification_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/delivery_fee_service.dart';
import '../../services/forecast_service.dart';
import '../../widgets/logout_confirm.dart';
import 'admin_announcements_screen.dart';
import 'admin_drawer.dart';
import '../../widgets/demand_chart.dart';

import '../../constants/ops_config.dart';
import '../../utils/validators.dart';

const Color _navy = Color(0xFF03223F);
const Color _blue = Color(0xFF1C5FD6);
const Color _titleBlue = Color(0xFF1E40AF);
const Color _pageBg = Color(0xFFF3F6FB);
const Color _line = Color(0xFFE3E8F0);
const Color _ink = Color(0xFF0F172A);
const Color _muted = Color(0xFF64748B);
const Color _green = Color(0xFF15803D);

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
String _md(DateTime d) => '${_months[d.month - 1]} ${d.day}';
String _mdy(DateTime d) => '${_months[d.month - 1]} ${d.day}, ${d.year}';
String _num(num v) =>
    v.round().toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ',');

class _Pair {
  final DateTime date;
  final double actual;
  final double predicted;
  const _Pair(this.date, this.actual, this.predicted);
  double get error => (actual - predicted).abs();
  double? get ape => actual > 0 ? error / actual * 100 : null;
}

class _DashboardData {
  final ForecastResult forecast;
  final List openOrders;
  final int driverCount;
  final int onlineDrivers;
  final ModelRanking? ranking; // daily test scores of the latest training run, best first (feeds the cards)
  final ModelRanking? table; // ranking shown in the card: daily, weekly or monthly scope
  _DashboardData(this.forecast, this.openOrders, this.driverCount, this.onlineDrivers, this.ranking, this.table);

  late final Map<DateTime, double> actual = {for (final p in forecast.history) _day(p.date): p.gallons};
  late final Map<DateTime, double> predicted = {for (final p in forecast.forecast) _day(p.date): p.gallons};

  DateTime get today => _day(DateTime.now());
  DateTime get tomorrow => DateTime(today.year, today.month, today.day + 1);

  /// Finished days only: today's sales are still coming in.
  Map<DateTime, double> get finishedActual => {for (final e in actual.entries) if (e.key.isBefore(today)) e.key: e.value};

  /// Forecast for today + the next 6 days (what the Python saves).
  Map<DateTime, double> get next7 => {
    for (var i = 0; i < 7; i++)
      if (predicted[DateTime(today.year, today.month, today.day + i)] != null)
        DateTime(today.year, today.month, today.day + i): predicted[DateTime(today.year, today.month, today.day + i)]!,
  };

  double? get next7Total => next7.isEmpty ? null : next7.values.fold<double>(0, (a, b) => a + b);

  /// Forecasts that were stored for days that are now finished.
  Map<DateTime, double> get pastPredicted => {for (final e in predicted.entries) if (e.key.isBefore(today)) e.key: e.value};

  double? get todayForecast => predicted[today];
  double? get tomorrowForecast => predicted[tomorrow];

  /// Past forecasts that can be checked against what was actually sold.
  late final List<_Pair> pairs = () {
    final list = <_Pair>[];
    predicted.forEach((d, p) {
      final a = actual[d];
      if (a != null && d.isBefore(today)) list.add(_Pair(d, a, p)); // finished days only
    });
    list.sort((a, b) => b.date.compareTo(a.date));
    return list;
  }();

  double? get mae => pairs.isEmpty ? null : pairs.map((p) => p.error).reduce((a, b) => a + b) / pairs.length;
  double? get rmse => pairs.isEmpty
      ? null
      : math.sqrt(pairs.map((p) => p.error * p.error).reduce((a, b) => a + b) / pairs.length);
  /// Total error ÷ total gallons sold: the main score (same as the Python).
  double? get wape {
    if (pairs.isEmpty) return null;
    final sold = pairs.fold<double>(0, (s, p) => s + p.actual);
    return sold <= 0 ? null : pairs.fold<double>(0, (s, p) => s + p.error) / sold * 100;
  }

  /// MAPE leaves out very low days (under 30% of a normal day): one 5-gallon day would
  /// otherwise count as a several-hundred-percent error. Same rule as the Python.
  double? get mape {
    final sorted = [for (final p in pairs) if (p.actual > 0) p.actual]..sort();
    if (sorted.isEmpty) return null;
    final floor = 0.3 * sorted[sorted.length ~/ 2];
    final apes = [for (final p in pairs) if (p.actual >= floor && p.actual > 0) p.ape!];
    return apes.isEmpty ? null : apes.reduce((a, b) => a + b) / apes.length;
  }

  double? get weeklyAverage {
    if (forecast.history.isEmpty) return null;
    final last = forecast.history.length > 7
        ? forecast.history.sublist(forecast.history.length - 7)
        : forecast.history;
    return last.map((p) => p.gallons).reduce((a, b) => a + b) / last.length;
  }

  int get weeklyDays => math.min(7, forecast.history.length);

  String get modelName => ForecastService.displayName(forecast.modelVersion);

  double get openGallons =>
      openOrders.fold<double>(0, (s, o) => s + ((o['gallons_requested'] as num?)?.toDouble() ?? 0));
  int get openCustomers => openOrders.map((o) => o['customer_id']).toSet().length;
}

/// Admin dashboard: forecast cards, demand chart, delivery plan, accuracy and history.
class AdminDashboardTab extends StatefulWidget {
  const AdminDashboardTab({super.key});

  @override
  State<AdminDashboardTab> createState() => _AdminDashboardTabState();
}

class _AdminDashboardTabState extends State<AdminDashboardTab> {
  final _service = ForecastService();
  final _db = Supabase.instance.client;
  late Future<_DashboardData> _future;
  bool _refreshing = false;
  String _rankBy = 'wape'; // wape | mae | rmse | mape: rank 1 by this score feeds the dashboard
  String _scope = 'daily_total'; // daily_total | weekly_total | monthly_total: ranking shown in the card

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<_DashboardData> _load() async {
    // Rank the 5 models on their daily test scores; the daily rank-1 model's forecast is shown below.
    ModelRanking? ranking;
    try {
      ranking = await ModelRanking.loadLatest(by: _rankBy);
    } catch (_) {} // no scores yet: fall back to the model marked primary
    // The ranking card can also show the weekly (7-day total) or monthly (30-day total) test.
    ModelRanking? table = ranking;
    if (_scope != 'daily_total') {
      try {
        table = await ModelRanking.loadLatest(by: _rankBy, scope: _scope);
      } catch (_) {
        table = null;
      }
    }
    final f = await _service.load(historyDays: 45, modelKey: ranking?.best?.key);

    List open = [];
    try {
      open = List.from(await _db
          .from('delivery_requests')
          .select('customer_id, gallons_requested')
          .inFilter('status', ['pending', 'assigned', 'in_transit']));
    } catch (_) {}

    var drivers = 0;
    var online = 0;
    try {
      final d = await _db.from('profiles').select('id').eq('role', 'driver').eq('is_active', true);
      drivers = (d as List).length;
      final cutoff = DateTime.now().toUtc().subtract(kDriverOnlineWindow);
      final locs = await _db.from('driver_locations').select('driver_id, updated_at');
      online = List.from(locs).where((r) {
        final t = DateTime.tryParse('${r['updated_at']}');
        return t != null && t.isAfter(cutoff);
      }).length;
    } catch (_) {}

    return _DashboardData(f, open, drivers, online, ranking, table);
  }

  Future<void> _runForecast({bool silent = false}) async {
    if (!ForecastService.canRunFromApp) {
      // No server key in this build: just reload the saved forecasts.
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text(ForecastService.notRunnableHere)),
        );
      }
      await _reload();
      return;
    }
    if (mounted) setState(() => _refreshing = true);
    try {
      await _service.triggerServerForecast();
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Forecast updated.')),
        );
      }
    } catch (e) {
      final note = friendlyError(e);
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(note)));
      }
    }
    if (mounted) {
      setState(() {
        _refreshing = false;
        _future = _load();
      });
    }
  }

  Future<void> _reload() async {
    setState(() => _future = _load());
    try {
      await _future;
    } catch (_) {}
  }

  Future<void> _editFee() async {
    final current = await DeliveryFeeService.fetchRates(refresh: true);
    if (!mounted) return;

    final priceC = TextEditingController(text: current.pricePerGallon.toStringAsFixed(2));
    final baseC = TextEditingController(text: current.baseTier.toStringAsFixed(2));
    final rtLimC = TextEditingController(text: current.rtLimTier.toStringAsFixed(2));
    final ipilC = TextEditingController(text: current.ipilTier.toStringAsFixed(2));
    String? error;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Prices', style: TextStyle(fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: priceC,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Water price per gallon (₱)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 16),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Delivery fee per gallon, by town', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: baseC,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Tungawan (₱)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: rtLimC,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'R.T. Lim (₱)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ipilC,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Ipil (₱)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(error!, style: TextStyle(color: Colors.red.shade700, fontSize: 12)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('Cancel', style: TextStyle(color: _muted)),
            ),
            FilledButton(
              onPressed: () {
                final pr = double.tryParse(priceC.text.trim());
                final b = double.tryParse(baseC.text.trim());
                final r = double.tryParse(rtLimC.text.trim());
                final i = double.tryParse(ipilC.text.trim());
                if (pr == null || pr <= 0 || b == null || r == null || i == null || b < 0 || r < 0 || i < 0) {
                  setDialogState(() => error = 'Enter valid non-negative amounts.');
                  return;
                }
                Navigator.pop(dialogCtx, true);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    final priceVal = double.tryParse(priceC.text.trim());
    final baseVal = double.tryParse(baseC.text.trim());
    final rtLimVal = double.tryParse(rtLimC.text.trim());
    final ipilVal = double.tryParse(ipilC.text.trim());
    priceC.dispose();
    baseC.dispose();
    rtLimC.dispose();
    ipilC.dispose();

    if (saved == true && mounted && baseVal != null && rtLimVal != null && ipilVal != null) {
      try {
        await DeliveryFeeService.saveRates(
          base: baseVal,
          rtLim: rtLimVal,
          ipil: ipilVal,
          pricePerGallon: priceVal,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Prices updated. New orders use them right away.')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not save prices: ${friendlyError(e)}')),
          );
        }
      }
    }
  }

  Future<void> _logout() => logoutWithConfirmation(context);

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _pageBg,
      drawer: const AdminDrawer(selected: AdminNav.dashboard),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: _ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: const Border(bottom: BorderSide(color: _line)),
        title: const Text(
          'WACKY WATER DELIVERY\nREFILLING STATION',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, height: 1.2, letterSpacing: 0.3),
        ),
        actions: [
          const AdminNotificationBell(color: _ink),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'refresh') _runForecast();
              if (v == 'fee') _editFee();
              if (v == 'logout') _logout();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'refresh', child: Text('Refresh forecast')),
              PopupMenuItem(value: 'fee', child: Text('Prices and delivery fees')),
              PopupMenuItem(value: 'logout', child: Text('Log out')),
            ],
            child: const Padding(
              padding: EdgeInsets.only(right: 12),
              child: Row(
                children: [
                  CircleAvatar(radius: 15, backgroundColor: _navy, child: Icon(Icons.person, color: Colors.white, size: 18)),
                  SizedBox(width: 6),
                  Text('Admin', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  Icon(Icons.arrow_drop_down, size: 20),
                ],
              ),
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _reload,
        child: FutureBuilder<_DashboardData>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              final errorMsg = friendlyError(snap.error);
              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(24),
                children: [
                  const SizedBox(height: 60),
                  const Icon(Icons.cloud_off, size: 48, color: _muted),
                  const SizedBox(height: 12),
                  Text(errorMsg, textAlign: TextAlign.center, style: const TextStyle(color: _muted)),
                  const SizedBox(height: 16),
                  Center(child: FilledButton(onPressed: _reload, child: const Text('Try again'))),
                ],
              );
            }
            return _content(snap.data!);
          },
        ),
      ),
    );
  }

  Widget _content(_DashboardData d) {
    final today = d.todayForecast;
    final tomorrow = d.tomorrowForecast;
    final ref = today ?? d.actual[d.today] ?? (d.forecast.history.isEmpty ? null : d.forecast.history.last.gallons);
    final refLabel = today != null || d.actual[d.today] != null ? 'vs Today' : 'vs last recorded day';
    final change = (tomorrow != null && ref != null && ref > 0) ? (tomorrow - ref) / ref * 100 : null;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        if (_refreshing) const Padding(padding: EdgeInsets.only(bottom: 10), child: LinearProgressIndicator()),
        Material(
          color: const Color(0xFFEA580C),
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AdminAnnouncementsScreen()),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(children: [
                Icon(Icons.campaign, color: Colors.white, size: 30),
                SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('ANNOUNCE TO CUSTOMERS',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 14.5, letterSpacing: 0.4)),
                    SizedBox(height: 2),
                    Text('Delays, no delivery, emergencies', style: TextStyle(color: Colors.white70, fontSize: 12)),
                  ]),
                ),
                Icon(Icons.arrow_forward_rounded, color: Colors.white),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(
            child: _Kpi(
              title: "TODAY'S FORECAST",
              value: today == null ? '—' : _num(today),
              icon: Icons.calendar_month_outlined,
              iconBg: const Color(0xFFE3EBFA),
              iconColor: _blue,
              footer: today != null
                  ? Text('Rank 1 model: ${d.modelName}', style: const TextStyle(fontSize: 11.5, color: _muted))
                  : const Text('No forecast saved for today', style: TextStyle(fontSize: 11.5, color: _muted)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _Kpi(
              title: "TOMORROW'S FORECAST",
              value: tomorrow == null ? '—' : _num(tomorrow),
              icon: Icons.event_outlined,
              iconBg: const Color(0xFFE3EBFA),
              iconColor: _blue,
              footer: change == null
                  ? const Text('Not available yet', style: TextStyle(fontSize: 11.5, color: _muted))
                  : Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                _Pill('${change >= 0 ? '▲' : '▼'} ${change.abs().toStringAsFixed(1)}%',
                    change >= 0 ? _green : Colors.red.shade700,
                    change >= 0 ? const Color(0xFFE8F6EC) : const Color(0xFFFDECEC)),
                Text(refLabel, style: const TextStyle(fontSize: 11.5, color: _muted)),
              ]),
            ),
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: _Kpi(
              title: 'WEEKLY AVERAGE DEMAND',
              value: d.weeklyAverage == null ? '—' : _num(d.weeklyAverage!),
              icon: Icons.bar_chart_rounded,
              iconBg: const Color(0xFFEDE9FB),
              iconColor: const Color(0xFF6D4AD8),
              footer: Text(d.weeklyDays == 0 ? 'No sales recorded' : 'Last ${d.weeklyDays} Days',
                  style: const TextStyle(fontSize: 11.5, color: _muted)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _Kpi(
              title: 'NEXT 7 DAYS (FORECAST)',
              value: d.next7Total == null ? '—' : _num(d.next7Total!),
              icon: Icons.water_drop_outlined,
              iconBg: const Color(0xFFE3F4E8),
              iconColor: _green,
              footer: Text(
                  d.next7.isEmpty
                      ? 'No forecast yet'
                      : 'Today – ${_md(d.next7.keys.reduce((a, b) => a.isAfter(b) ? a : b))}',
                  style: const TextStyle(fontSize: 11.5, color: _muted)),
            ),
          ),
        ]),
        const SizedBox(height: 16),
        _chartCard(d),
        const SizedBox(height: 16),
        _rankingCard(d),
        const SizedBox(height: 16),
        _planCard(d),
        const SizedBox(height: 16),
        _accuracyCard(d),
        const SizedBox(height: 16),
        _historyCard(d),
        const SizedBox(height: 20),
        Center(
          child: Text('© ${DateTime.now().year} Wacky Water Delivery Refilling Station. All rights reserved.',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: _muted)),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  // ---------------------------------------------------------------- chart

  Widget _chartCard(_DashboardData d) {
    final hist = d.forecast.history;
    final Widget body = hist.isEmpty && d.next7.isEmpty
        ? const SizedBox(height: 160, child: Center(child: Text('No sales history yet.', style: TextStyle(color: _muted))))
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      DemandChart(
        actual: d.finishedActual,
        forecast: d.next7,
        pastForecast: d.pastPredicted,
        target: kDailyTargetGallons,
        forecastLabel: 'Forecast (${d.modelName})',
        initialDays: 21,
        actualColor: _blue,
        forecastColor: _green,
        mutedColor: _muted,
        accentColor: _navy,
      ),
      if (d.next7.isEmpty)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('The dashed forecast line appears once a forecast has been generated.',
              style: TextStyle(fontSize: 11.5, color: _muted)),
        ),
    ]);
    return _Card(
      title: d.ranking?.best == null
          ? 'DAILY GALLON DEMAND: ACTUAL AND 7-DAY FORECAST'
          : 'DAILY GALLON DEMAND: ACTUAL AND 7-DAY FORECAST (RANK 1: ${d.modelName.toUpperCase()})',
      child: body,
    );
  }

  // ---------------------------------------------------------------- model ranking

  /// Daily / Weekly / Monthly switch for the ranking card.
  Widget _scopePicker() => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SegmentedButton<String>(
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          segments: [
            for (final s in ModelRanking.scopes)
              ButtonSegment(value: s, label: Text(ModelRanking.scopeLabels[s]!, style: const TextStyle(fontSize: 12))),
          ],
          selected: {_scope},
          onSelectionChanged: (v) => setState(() {
            _scope = v.first;
            _future = _load();
          }),
        ),
      );

  Widget _rankingCard(_DashboardData d) {
    final r = d.table;
    if (r == null) {
      return _Card(
        title: 'MODEL RANKING',
        leadingIcon: Icons.emoji_events_outlined,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (d.ranking != null) ...[_scopePicker(), const SizedBox(height: 10)],
          Text(
              d.ranking == null
                  ? 'No test scores yet. Run the forecast to train and rank the 5 models.'
                  : 'No ${ModelRanking.scopeLabels[_scope]!.toLowerCase()} test scores yet. Run the forecast '
                      'again with the updated script (it tests daily, weekly and monthly). A monthly test also '
                      'needs at least 30 test days.',
              style: const TextStyle(fontSize: 12.5, color: _muted)),
        ]),
      );
    }
    const head = TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: _muted);
    String fmt(String m, double? v) => v == null ? '—' : (m == 'mae' || m == 'rmse') ? v.toStringAsFixed(1) : '${v.toStringAsFixed(1)}%';

    Widget cell(ModelScore s, String m, {bool baseline = false}) {
      final v = s.metric(m);
      final best = !baseline && v != null && v == r.bestOf(m);
      return Expanded(
        flex: 2,
        child: Text(
          fmt(m, v),
          textAlign: TextAlign.right,
          style: TextStyle(
            fontSize: 12,
            fontWeight: best || m == _rankBy ? FontWeight.w800 : FontWeight.w500,
            color: baseline ? _muted : best ? _green : _ink,
          ),
        ),
      );
    }

    Widget row(String rank, ModelScore s, {bool baseline = false}) {
      final beats = baseline ? null : r.beatsBaseline(s, _rankBy);
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 8),
        decoration: BoxDecoration(
          color: rank == '1' ? const Color(0xFFE8F6EC) : null,
          border: const Border(bottom: BorderSide(color: _line)),
        ),
        child: Row(children: [
          SizedBox(
            width: 26,
            child: Text(rank, style: TextStyle(fontWeight: FontWeight.w900, color: rank == '1' ? _green : _ink)),
          ),
          Expanded(
            flex: 4,
            child: Row(children: [
              Flexible(
                child: Text(s.label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: baseline ? _muted : _ink)),
              ),
              if (beats == false) ...[
                const SizedBox(width: 4),
                Tooltip(
                  message: 'Does not beat the 7-day baseline on ${ModelRanking.metricLabels[_rankBy]}',
                  child: Icon(Icons.warning_amber_rounded, size: 15, color: Colors.orange.shade800),
                ),
              ],
            ]),
          ),
          for (final m in ModelRanking.metrics) cell(s, m, baseline: baseline),
        ]),
      );
    }

    final bestBeats = r.best == null ? null : r.beatsBaseline(r.best!, _rankBy);
    final n = r.ranked.first.n;
    final testNote = switch (_scope) {
      'weekly_total' => 'Weekly test: from each test day, every model forecast the next 7 days using only the '
          'days before it; its 7-day total is compared with what was sold (${n ?? '?'} overlapping windows). ',
      'monthly_total' => 'Monthly test: from each test day, every model forecast the next 30 days using only the '
          'days before it; its 30-day total is compared with what was sold (${n ?? '?'} overlapping windows'
          '${(n ?? 0) < 10 ? ', too few for a firm ranking' : ''}). ',
      _ => 'Daily test: every model forecast each test day from the sales up to the day before (${n ?? '?'} days). ',
    };
    return _Card(
      title: 'MODEL RANKING (TEST SCORES, LOWER IS BETTER)',
      leadingIcon: Icons.emoji_events_outlined,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('Test', style: TextStyle(fontSize: 12, color: _muted)),
          const SizedBox(width: 8),
          Expanded(child: _scopePicker()),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          const Text('Rank by', style: TextStyle(fontSize: 12, color: _muted)),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: [
                  for (final m in ModelRanking.metrics)
                    ButtonSegment(value: m, label: Text(ModelRanking.metricLabels[m]!, style: const TextStyle(fontSize: 12))),
                ],
                selected: {_rankBy},
                onSelectionChanged: (v) => setState(() {
                  _rankBy = v.first;
                  _future = _load(); // the new rank-1 model feeds the cards and chart
                }),
              ),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(border: Border.all(color: _line), borderRadius: BorderRadius.circular(10)),
          child: Column(children: [
            Container(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
              color: _pageBg,
              child: Row(children: [
                const SizedBox(width: 26, child: Text('#', style: head)),
                const Expanded(flex: 4, child: Text('MODEL', style: head)),
                for (final m in ModelRanking.metrics)
                  Expanded(
                    flex: 2,
                    child: Text(ModelRanking.metricLabels[m]!,
                        textAlign: TextAlign.right,
                        style: head.copyWith(color: m == _rankBy ? _titleBlue : _muted)),
                  ),
              ]),
            ),
            for (var i = 0; i < r.ranked.length; i++) row('${i + 1}', r.ranked[i]),
            for (final b in r.baselines) row('–', b, baseline: true),
          ]),
        ),
        const SizedBox(height: 10),
        Text(
          '$testNote'
          'All models are scored on the same test days (trained ${_mdy(r.runAt)}). '
          'Ranked by ${ModelRanking.metricLabels[_rankBy]}; ties go to WAPE, then MAE, RMSE, MAPE. '
          'Green = best in that column. Baselines (grey) are not ranked: they are the bars to beat. '
          'The daily rank-1 model (${d.ranking?.best?.label ?? r.best!.label}) feeds the forecast cards, chart and '
          'plan on this page.${bestBeats == false ? ' Note: even the rank-1 model does NOT beat the 7-day baseline on '
              '${ModelRanking.metricLabels[_rankBy]}.' : ''}${r.ranked.length < 5 ? ' Only ${r.ranked.length} of 5 models ran '
              'in the last training (LSTM needs TensorFlow).' : ''}',
          style: const TextStyle(fontSize: 11.5, color: _muted, height: 1.35),
        ),
      ]),
    );
  }

  // ---------------------------------------------------------------- operations plan

  Widget _planCard(_DashboardData d) {
    final predicted = d.tomorrowForecast;
    final production = predicted == null ? null : (predicted * (1 + kProductionBuffer)).ceil();
    final trips = d.openGallons <= 0 ? 0 : (d.openGallons / kTripCapacityGallons).ceil();

    Widget row(IconData icon, String label, String value, {bool last = false}) => Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
      decoration: BoxDecoration(border: last ? null : const Border(bottom: BorderSide(color: _line))),
      child: Row(children: [
        Icon(icon, size: 20, color: _navy),
        const SizedBox(width: 12),
        Expanded(child: Text(label, style: const TextStyle(fontSize: 13, color: _ink))),
        Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _ink)),
      ]),
    );

    return _Card(
      title: 'DAILY DELIVERY OPERATION PLAN',
      leadingIcon: Icons.local_shipping_outlined,
      child: Container(
        decoration: BoxDecoration(border: Border.all(color: _line), borderRadius: BorderRadius.circular(10)),
        child: Column(children: [
          row(Icons.water_drop, 'Predicted Demand', predicted == null ? '—' : '${_num(predicted)} Gallons'),
          row(Icons.factory_outlined, 'Recommended Production', production == null ? '—' : '${_num(production)} Gallons'),
          row(Icons.groups_outlined, 'Expected Deliveries', '${d.openCustomers} Customers'),
          row(Icons.person_outline, 'Delivery Personnel',
              '${d.driverCount} ${d.driverCount == 1 ? 'Driver' : 'Drivers'} (${d.onlineDrivers} online)'),
          row(Icons.local_shipping_outlined, 'Estimated Trips', '$trips ${trips == 1 ? 'Trip' : 'Trips'}', last: true),
        ]),
      ),
    );
  }

  // ---------------------------------------------------------------- accuracy + history

  Widget _accuracyCard(_DashboardData d) {
    final mape = d.mape;
    // Lewis (1982) MAPE scale: < 10% highly accurate, 10-20% good, 20-50% reasonable, > 50% inaccurate.
    String grade;
    Color gradeColor;
    if (mape == null) {
      grade = 'Not enough data yet';
      gradeColor = _muted;
    } else if (mape < 10) {
      grade = 'Highly accurate';
      gradeColor = _green;
    } else if (mape < 20) {
      grade = 'Good';
      gradeColor = const Color(0xFF1D4ED8);
    } else if (mape < 50) {
      grade = 'Reasonable';
      gradeColor = Colors.orange.shade800;
    } else {
      grade = 'Inaccurate';
      gradeColor = Colors.red.shade700;
    }

    Widget row(String label, String value, {bool last = false}) => Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
      decoration: BoxDecoration(border: last ? null : const Border(bottom: BorderSide(color: _line))),
      child: Row(children: [
        Expanded(child: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
        Text(value, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
      ]),
    );

    return _Card(
      title: 'FORECAST ACCURACY (LIVE, FINISHED DAYS)',
      leadingIcon: Icons.track_changes,
      child: Column(children: [
        Container(
          decoration: BoxDecoration(border: Border.all(color: _line), borderRadius: BorderRadius.circular(10)),
          child: Column(children: [
            row('WAPE', d.wape == null ? '—' : '${d.wape!.toStringAsFixed(1)}%'),
            row('MAE', d.mae == null ? '—' : '${d.mae!.toStringAsFixed(1)} gal'),
            row('RMSE', d.rmse == null ? '—' : '${d.rmse!.toStringAsFixed(1)} gal'),
            row('MAPE', mape == null ? '—' : '${mape.toStringAsFixed(1)}%', last: true),
          ]),
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: gradeColor.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10), border: Border.all(color: gradeColor.withValues(alpha: 0.35))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('Model Performance', style: TextStyle(fontWeight: FontWeight.w700, color: gradeColor, fontSize: 13))),
              Text(grade, style: TextStyle(fontWeight: FontWeight.w800, color: gradeColor, fontSize: 13)),
              if (mape != null) ...[const SizedBox(width: 6), Icon(Icons.check_circle, size: 18, color: gradeColor)],
            ]),
            const SizedBox(height: 4),
            Text(
              mape == null
                  ? 'Each day\'s forecast is saved and compared with actual sales once the day has passed.'
                  : 'Based on ${d.pairs.length} finished day${d.pairs.length == 1 ? '' : 's'} with both a saved '
                  'forecast and recorded sales (${d.modelName}). A day keeps the forecast that was saved before '
                  'it started. Grade = Lewis (1982) MAPE scale; MAPE leaves out very low days. '
                  'The test of all 5 models is on the Demand Forecast screen.',
              style: TextStyle(fontSize: 12, color: gradeColor),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _historyCard(_DashboardData d) {
    final shown = d.pairs.take(5).toList();
    return _Card(
      title: 'FORECAST HISTORY',
      leadingIcon: Icons.history,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (shown.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('No past forecasts to compare yet. They will appear here after a forecast date has passed and sales are recorded.',
                style: TextStyle(fontSize: 12.5, color: _muted)),
          )
        else
          _HistoryTable(rows: shown),
        if (d.pairs.length > 5) ...[
          const SizedBox(height: 12),
          OutlinedButton(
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
                    const Text('FORECAST HISTORY', style: TextStyle(fontWeight: FontWeight.w800, color: _titleBlue)),
                    const SizedBox(height: 12),
                    _HistoryTable(rows: d.pairs),
                  ],
                ),
              ),
            ),
            child: const Text('View Full History'),
          ),
        ],
      ]),
    );
  }
}

// ------------------------------------------------------------------ small widgets

class _Card extends StatelessWidget {
  final String title;
  final IconData? leadingIcon;
  final Widget child;
  const _Card({required this.title, required this.child, this.leadingIcon});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (leadingIcon != null) ...[
            Container(
              width: 34,
              height: 34,
              decoration: const BoxDecoration(
                color: Color(0xFFE3EBFA),
                shape: BoxShape.circle,
              ),
              child: Icon(leadingIcon, size: 18, color: _blue),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(child: Text(title, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: _titleBlue, letterSpacing: 0.2))),
        ]),
        const SizedBox(height: 14),
        child,
      ]),
    );
  }
}

class _Kpi extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color iconBg;
  final Color iconColor;
  final Widget footer;
  const _Kpi({
    required this.title,
    required this.value,
    required this.icon,
    required this.iconBg,
    required this.iconColor,
    required this.footer,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 148),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: _line)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(title, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: _titleBlue, height: 1.25))),
          const SizedBox(width: 6),
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
            child: Icon(icon, size: 18, color: iconColor),
          ),
        ]),
        const SizedBox(height: 10),
        Text(value, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: _ink, height: 1)),
        const SizedBox(height: 2),
        const Text('Gallons', style: TextStyle(fontSize: 14, color: _ink)),
        const SizedBox(height: 8),
        footer,
      ]),
    );
  }
}

class _Pill extends StatelessWidget {
  final String text;
  final Color fg;
  final Color bg;
  const _Pill(this.text, this.fg, this.bg);

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
    child: Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: fg)),
  );
}

class _HistoryTable extends StatelessWidget {
  final List<_Pair> rows;
  const _HistoryTable({required this.rows});

  @override
  Widget build(BuildContext context) {
    const head = TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: _ink);
    const cell = TextStyle(fontSize: 12, color: _ink);

    return Table(
      columnWidths: const {
        0: FlexColumnWidth(1.3),
        1: FlexColumnWidth(1),
        2: FlexColumnWidth(1),
        3: FlexColumnWidth(1),
      },
      border: const TableBorder(
        horizontalInside: BorderSide(color: _line, width: 1),
      ),
      children: [
        const TableRow(
          decoration: BoxDecoration(color: _pageBg),
          children: [
            Padding(padding: EdgeInsets.symmetric(vertical: 8, horizontal: 6), child: Text('DATE', style: head)),
            Padding(padding: EdgeInsets.symmetric(vertical: 8, horizontal: 6), child: Text('ACTUAL', style: head)),
            Padding(padding: EdgeInsets.symmetric(vertical: 8, horizontal: 6), child: Text('FORECAST', style: head)),
            Padding(padding: EdgeInsets.symmetric(vertical: 8, horizontal: 6), child: Text('APE', style: head)),
          ],
        ),
        for (final r in rows)
          TableRow(
            children: [
              Padding(padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6), child: Text(_mdy(r.date), style: cell)),
              Padding(padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6), child: Text(_num(r.actual), style: cell)),
              Padding(padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6), child: Text(_num(r.predicted), style: cell)),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                child: Text(
                  r.ape == null ? '—' : '${r.ape!.toStringAsFixed(1)}%',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _muted),
                ),
              ),
            ],
          ),
      ],
    );
  }
}