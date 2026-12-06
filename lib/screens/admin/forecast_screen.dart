import 'package:fl_chart/fl_chart.dart';
import 'admin_drawer.dart';
import 'forecast_period_cards.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../widgets/logout_confirm.dart';
import '../../constants/auth_config.dart';
import '../../services/forecast_service.dart';

import '../../constants/ops_config.dart';
import '../../utils/validators.dart';

/// Daily delivery target (gallons). Drawn as the red line and used for the check/warning icons.
const double kDailyTargetGal = kDailyTargetGallons;

/// Width of one day on the scrollable chart. Raise it to spread the days further apart.
const double kChartPxPerDay = 30;

/// Width of the fixed Y-axis column drawn beside the scrolling chart.
const double kYAxisWidth = 40;

class ForecastScreen extends StatefulWidget {
  const ForecastScreen({super.key});

  @override
  State<ForecastScreen> createState() => _ForecastScreenState();
}

class _ForecastScreenState extends State<ForecastScreen> {
  late Future<ForecastResult> _forecastFuture;
  bool _isGenerating = false;
  String? _serverError;

  final ScrollController _chartScroll = ScrollController();
  String? _scrolledFor; // remembers which data the chart was last scrolled to the end for

  @override
  void initState() {
    super.initState();
    _loadForecast();
  }

  @override
  void dispose() {
    _chartScroll.dispose();
    super.dispose();
  }

  void _loadForecast() {
    _forecastFuture = ForecastService().load(historyDays: 365);
  }

  Future<void> _handleRefresh() async {
    setState(() {
      _serverError = null;
      _loadForecast();
    });
    await _forecastFuture;
  }

  Future<void> _runNewForecastServer() async {
    setState(() {
      _isGenerating = true;
      _serverError = null;
    });

    try {
      await ForecastService().triggerServerForecast();
      final updatedResult = await ForecastService().load(historyDays: 365);
      if (!mounted) return;
      setState(() {
        _forecastFuture = Future.value(updatedResult);
      });
      _showTodayTomorrow(updatedResult);
    } catch (e) {
      if (!mounted) return;
      final errorMsg = friendlyError(e);
      setState(() {
        _serverError = errorMsg;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Forecast generation failed: $errorMsg'),
          backgroundColor: Colors.red,
          duration: const Duration(seconds: 5),
          action: SnackBarAction(
            label: 'Retry',
            textColor: Colors.white,
            onPressed: _runNewForecastServer,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isGenerating = false;
        });
      }
    }
  }

  // ---------------------------------------------------------------- helpers
  bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  double? _forecastFor(ForecastResult res, DateTime day) {
    for (final p in res.forecast) {
      if (_sameDay(p.date, day)) return p.gallons;
    }
    return null;
  }

  double? _actualFor(ForecastResult res, DateTime day) {
    for (final p in res.history) {
      if (_sameDay(p.date, day)) return p.gallons;
    }
    return null;
  }

  /// Shown right after "Run new forecast" succeeds: today's and tomorrow's forecast.
  void _showTodayTomorrow(ForecastResult res) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));

    final todayForecast = _forecastFor(res, today);
    final todayActual = _actualFor(res, today);
    final tomorrowForecast = _forecastFor(res, tomorrow);
    final modelVersion = ForecastService.displayName(res.modelVersion);

    String todayValue;
    String todaySubtitle = '${today.month}/${today.day}';
    if (todayForecast != null) {
      todayValue = '${todayForecast.round()} gal';
    } else if (todayActual != null) {
      todayValue = '${todayActual.round()} gal';
      todaySubtitle += ' (logged)';
    } else {
      todayValue = 'N/A';
      todaySubtitle += ' (not in forecast)';
    }

    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.check_circle, color: Colors.green),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'New forecast generated',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                Text(
                  'Model: $modelVersion',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: _buildKpiCard(
                        title: 'Today',
                        value: todayValue,
                        subtitle: todaySubtitle,
                        color: const Color(0xFF0284C7),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildKpiCard(
                        title: 'Tomorrow',
                        value: tomorrowForecast == null ? 'N/A' : '${tomorrowForecast.round()} gal',
                        subtitle: '${tomorrow.month}/${tomorrow.day}'
                            '${tomorrowForecast == null ? ' (not in forecast)' : ''}',
                        color: const Color(0xFF16A34A),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Daily target: ${kDailyTargetGal.round()} gal',
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: const AdminDrawer(selected: AdminNav.forecast),
      appBar: AppBar(
        title: const Text('Demand forecast'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _isGenerating ? null : _handleRefresh,
            tooltip: 'Reload forecast',
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            onPressed: () async {
              if (await confirmLogout(context)) {
                await Supabase.instance.client.auth.signOut();
              }
            },
            tooltip: 'Sign out',
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _handleRefresh,
        child: FutureBuilder<ForecastResult>(
          future: _forecastFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting && !_isGenerating) {
              return const Center(child: CircularProgressIndicator());
            }

            if (snapshot.hasError && !snapshot.hasData) {
              return SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(24),
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.wifi_off_rounded, color: Colors.orange, size: 54),
                      const SizedBox(height: 16),
                      const Text(
                        'Connection Error',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        friendlyError(snapshot.error),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.red.shade700, fontSize: 13),
                      ),
                      const SizedBox(height: 20),
                      ElevatedButton.icon(
                        onPressed: _handleRefresh,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry Connection'),
                      ),
                    ],
                  ),
                ),
              );
            }

            final res = snapshot.data;
            if (res == null || res.forecast.isEmpty) {
              return SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(24),
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const SizedBox(height: 40),
                      const Icon(Icons.show_chart, size: 64, color: Colors.grey),
                      const SizedBox(height: 16),
                      const Text(
                        'No forecast yet',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        res == null || res.history.isEmpty
                            ? 'No sales history found yet.'
                            : '${res.history.length} days of sales history are ready. Run the forecast model to create predictions.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Server endpoint: $resolvedApiBaseUrl/forecast',
                        style: const TextStyle(fontSize: 12, color: Colors.grey),
                        textAlign: TextAlign.center,
                      ),
                      if (_serverError != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.red.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.red.shade200),
                          ),
                          child: Text(
                            _serverError!,
                            style: TextStyle(color: Colors.red.shade800, fontSize: 12),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                          backgroundColor: const Color(0xFF0284C7),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _isGenerating ? null : _runNewForecastServer,
                        icon: _isGenerating
                            ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                            : const Icon(Icons.flash_on),
                        label: Text(_isGenerating ? 'Running forecast model...' : 'Run new forecast'),
                      ),
                    ],
                  ),
                ),
              );
            }

            final modelVersion = ForecastService.displayName(res.modelVersion);
            final now = DateTime.now();
            final today = DateTime(now.year, now.month, now.day);
            final upcoming = res.forecast.where((p) => p.date.isAfter(today)).toList();
            final next = upcoming.isNotEmpty ? upcoming.first : null;
            final tomorrowForecast = next?.gallons ?? 0.0;
            final sevenDayTotal = upcoming.take(7).fold<double>(0.0, (sum, p) => sum + p.gallons);

            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16.0),
              children: [
                // Offline Mode Banner if serving from local cache
                if (res.isOfflineCache) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.amber.shade300),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.offline_bolt, color: Colors.amber.shade800, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Offline Mode: Displaying cached forecast'
                                '${res.cachedAt != null ? ' (Saved: ${_formatShortDate(res.cachedAt!)})' : ''}.',
                            style: TextStyle(fontSize: 12, color: Colors.amber.shade900, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                ForecastPeriodCards(key: ObjectKey(res)), // reloads after a new forecast

                // Server Status / Model Info Card
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.blue.shade50,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.blue.shade200),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.memory, color: Colors.blue.shade700, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Model: $modelVersion',
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.blue.shade900),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: resolvedApiBaseUrl.startsWith('https') ? Colors.green.shade100 : Colors.orange.shade100,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              resolvedApiBaseUrl.startsWith('https') ? 'HTTPS Secure' : 'HTTP Dev',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: resolvedApiBaseUrl.startsWith('https') ? Colors.green.shade800 : Colors.orange.shade800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Backend: $resolvedApiBaseUrl',
                        style: TextStyle(fontSize: 11, color: Colors.blue.shade700),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // KPI Cards
                Row(
                  children: [
                    Expanded(
                      child: _buildKpiCard(
                        title: "Tomorrow's Forecast",
                        value: next != null ? '${tomorrowForecast.round()} gal' : 'N/A',
                        subtitle: next != null ? '${next.date.month}/${next.date.day}' : 'No upcoming forecast',
                        color: const Color(0xFF0284C7),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildKpiCard(
                        title: 'Next 7 Days',
                        value: '${sevenDayTotal.round()} gal',
                        subtitle: '${upcoming.length} upcoming forecast days',
                        color: const Color(0xFF16A34A),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 16),

                // Chart Card
                Card(
                  elevation: 2,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Demand History & Forecast',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.grey.shade100,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                modelVersion,
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.grey),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            _buildLegendItem(color: const Color(0xFF0284C7), label: 'Actual', isDashed: false),
                            const SizedBox(width: 16),
                            _buildLegendItem(color: const Color(0xFFF59E0B), label: 'Forecast', isDashed: true),
                            const SizedBox(width: 16),
                            _buildLegendItem(
                              color: Colors.redAccent,
                              label: 'Target (${kDailyTargetGal.round()} gal)',
                              isDashed: true,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Swipe the chart left / right. Tap a point to read its value.',
                          style: TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          height: 260,
                          child: res.history.isEmpty && res.forecast.isEmpty
                              ? const Center(child: Text('No chart data'))
                              : _buildScrollableChart(res),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                if (_serverError != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.red.shade200),
                    ),
                    child: Text(
                      _serverError!,
                      style: TextStyle(color: Colors.red.shade800, fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],

                // Run New Forecast Button
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    backgroundColor: const Color(0xFF0284C7),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _isGenerating ? null : _runNewForecastServer,
                  icon: _isGenerating
                      ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                      : const Icon(Icons.refresh),
                  label: Text(_isGenerating ? 'Running forecast model on server (can take minutes)...' : 'Run new forecast'),
                ),

                const SizedBox(height: 20),

                // Detailed Forecast Breakdown
                if (upcoming.isNotEmpty) ...[
                  Text(
                    'Upcoming Forecast Days',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Card(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    child: ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: upcoming.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = upcoming[index];
                        final dateStr = '${item.date.year}-${item.date.month.toString().padLeft(2, '0')}-${item.date.day.toString().padLeft(2, '0')}';
                        final isAboveTarget = item.gallons >= kDailyTargetGal;

                        return ListTile(
                          dense: true,
                          title: Text(
                            dateStr,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text('Model: $modelVersion'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${item.gallons.round()} gal',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                  color: isAboveTarget ? Colors.green.shade700 : Colors.orange.shade700,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                isAboveTarget ? Icons.check_circle_outline : Icons.warning_amber_rounded,
                                color: isAboveTarget ? Colors.green : Colors.orange,
                                size: 18,
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ chart
  DateTime _chartBase(ForecastResult res) => res.history.isNotEmpty
      ? res.history.first.date
      : (res.forecast.isNotEmpty ? res.forecast.first.date : DateTime.now());

  double _chartMaxY(ForecastResult res) {
    double maxY = 500;
    for (final p in [...res.history, ...res.forecast]) {
      if (p.gallons > maxY) maxY = p.gallons;
    }
    return (maxY * 1.15).clamp(500.0, 5000.0);
  }

  /// Fixed Y axis on the left + a chart that scrolls sideways, so each day gets [kChartPxPerDay] pixels.
  Widget _buildScrollableChart(ForecastResult res) {
    final base = _chartBase(res);
    final lastDate = [
      if (res.history.isNotEmpty) res.history.last.date,
      if (res.forecast.isNotEmpty) res.forecast.last.date,
    ].reduce((a, b) => a.isAfter(b) ? a : b);
    final totalDays = lastDate.difference(base).inDays + 1;
    final maxY = _chartMaxY(res);

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.maxWidth - kYAxisWidth;
        final chartWidth = (totalDays * kChartPxPerDay).clamp(viewport, double.infinity).toDouble();

        // Start scrolled to the newest days (where the forecast is). Only when the data changes.
        final key = '${res.history.length}-${res.forecast.length}-${res.forecast.isNotEmpty ? res.forecast.first.date : ''}';
        if (_scrolledFor != key) {
          _scrolledFor = key;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_chartScroll.hasClients) {
              _chartScroll.jumpTo(_chartScroll.position.maxScrollExtent);
            }
          });
        }

        return Row(
          children: [
            SizedBox(width: kYAxisWidth, child: _buildYAxis(maxY)),
            Expanded(
              child: SingleChildScrollView(
                controller: _chartScroll,
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                child: SizedBox(
                  width: chartWidth,
                  child: _buildChart(res, maxY),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Y-axis labels only. Same minY/maxY and the same reserved bottom space as the scrolling chart,
  /// so the numbers line up with the gridlines.
  Widget _buildYAxis(double maxY) {
    return LineChart(
      LineChartData(
        minX: 0,
        maxX: 1,
        minY: 0,
        maxY: maxY,
        lineBarsData: const [],
        gridData: const FlGridData(show: false),
        borderData: FlBorderData(show: false),
        lineTouchData: const LineTouchData(enabled: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 28,
              getTitlesWidget: (value, meta) => const SizedBox.shrink(),
            ),
          ),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: kYAxisWidth,
              getTitlesWidget: (value, meta) {
                if (value % 100 != 0 && value != 0) return const SizedBox.shrink();
                return Text(
                  '${value.toInt()}',
                  style: const TextStyle(color: Colors.grey, fontSize: 10),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChart(ForecastResult res, double maxY) {
    final base = _chartBase(res);
    double x(DateTime t) => t.difference(base).inDays.toDouble();

    final actualSpots = res.history.map((p) => FlSpot(x(p.date), p.gallons)).toList();

    final forecastSpots = res.forecast.map((p) => FlSpot(x(p.date), p.gallons)).toList();
    if (res.history.isNotEmpty && res.forecast.isNotEmpty) {
      final gapDays = res.forecast.first.date.difference(res.history.last.date).inDays;
      if (gapDays.abs() <= 2) {
        forecastSpots.insert(0, FlSpot(x(res.history.last.date), res.history.last.gallons));
      }
    }

    final hasData = actualSpots.isNotEmpty || forecastSpots.isNotEmpty;
    final allX = [...actualSpots, ...forecastSpots].map((s) => s.x);
    final minX = hasData ? allX.reduce((a, b) => a < b ? a : b) : 0.0;
    final maxX = hasData ? allX.reduce((a, b) => a > b ? a : b) : 1.0;

    return LineChart(
      LineChartData(
        minX: minX,
        maxX: maxX + 1, // a little room so the last point isn't clipped
        minY: 0,
        maxY: hasData ? maxY : 0,
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipItems: (spots) => spots.map((s) {
              final d = base.add(Duration(days: s.x.toInt()));
              return LineTooltipItem(
                '${d.month}/${d.day}\n${s.y.round()} gal',
                const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
              );
            }).toList(),
          ),
        ),
        lineBarsData: hasData
            ? [
          if (actualSpots.isNotEmpty)
            LineChartBarData(
              spots: actualSpots,
              isCurved: false,
              barWidth: 2,
              color: const Color(0xFF0284C7),
              dotData: FlDotData(show: kChartPxPerDay >= 20),
            ),
          if (forecastSpots.isNotEmpty)
            LineChartBarData(
              spots: forecastSpots,
              isCurved: false,
              barWidth: 2,
              color: const Color(0xFFF59E0B),
              dashArray: [6, 4],
              dotData: FlDotData(show: kChartPxPerDay >= 20),
            ),
        ]
            : [],
        extraLinesData: hasData
            ? ExtraLinesData(
          horizontalLines: [
            HorizontalLine(
              y: kDailyTargetGal,
              dashArray: [2, 4],
              color: Colors.redAccent.withValues(alpha: 0.8),
              strokeWidth: 1.5,
            ),
          ],
        )
            : null,
        gridData: hasData
            ? FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: 100,
          getDrawingHorizontalLine: (value) => FlLine(
            color: Colors.grey.withValues(alpha: 0.15),
            strokeWidth: 1,
          ),
        )
            : const FlGridData(show: false),
        titlesData: hasData
            ? FlTitlesData(
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          // Y labels live in the fixed column beside the chart.
          leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 28,
              interval: 7, // one label per week; days are 30px apart so this stays readable
              getTitlesWidget: (value, meta) {
                final date = base.add(Duration(days: value.toInt()));
                return Padding(
                  padding: const EdgeInsets.only(top: 6.0),
                  child: Text(
                    '${date.month}/${date.day}',
                    style: const TextStyle(color: Colors.grey, fontSize: 10, fontWeight: FontWeight.bold),
                  ),
                );
              },
            ),
          ),
        )
            : const FlTitlesData(
          topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
        ),
        borderData: hasData
            ? FlBorderData(
          show: true,
          border: Border(
            bottom: BorderSide(color: Colors.grey.withValues(alpha: 0.3)),
            left: BorderSide(color: Colors.grey.withValues(alpha: 0.3)),
          ),
        )
            : FlBorderData(show: false), // No border when no data
      ),
    );
  }

  Widget _buildKpiCard({
    required String title,
    required String value,
    required String subtitle,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
        boxShadow: const [
          BoxShadow(color: Color(0x0A000000), blurRadius: 8, offset: Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w500)),
          const SizedBox(height: 6),
          Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: color)),
          const SizedBox(height: 2),
          Text(subtitle, style: const TextStyle(fontSize: 11, color: Colors.grey)),
        ],
      ),
    );
  }

  Widget _buildLegendItem({required Color color, required String label, required bool isDashed}) {
    return Row(
      children: [
        Container(
          width: 16,
          height: 3,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.w500)),
      ],
    );
  }

  String _formatShortDate(DateTime dt) {
    return '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }
}