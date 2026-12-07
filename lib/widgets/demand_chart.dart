// Daily gallon demand chart used by the admin Dashboard and the Demand Forecast screen.
//
//   * drag left / right with one finger to move through the days
//   * pinch with two fingers to zoom in or out
//   * 7D / 14D / 30D / All chips, zoom buttons and a slider do the same without gestures
//   * tap a point to see the date and the values
//
// Lines: actual gallons sold (finished days), the 7-day forecast (today + 6),
// the forecasts that were stored for past days (to compare with actual), and the daily target.

import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
int _between(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;
String _short(DateTime d) => '${_months[d.month - 1]} ${d.day}';
String _long(DateTime d) => '${_weekdays[d.weekday - 1]}, ${_months[d.month - 1]} ${d.day}';

class DemandChart extends StatefulWidget {
  /// Gallons actually sold, finished days only (today is still partial).
  final Map<DateTime, double> actual;

  /// Forecast for today and the next days.
  final Map<DateTime, double> forecast;

  /// Forecasts that were stored for days that are now finished (optional).
  final Map<DateTime, double> pastForecast;

  final double? target;
  final String forecastLabel;
  final double height;
  final int initialDays;

  final Color actualColor;
  final Color forecastColor;
  final Color pastForecastColor;
  final Color targetColor;
  final Color mutedColor;
  final Color accentColor;

  const DemandChart({
    super.key,
    required this.actual,
    required this.forecast,
    this.pastForecast = const {},
    this.target,
    this.forecastLabel = 'Forecast',
    this.height = 230,
    this.initialDays = 21,
    this.actualColor = const Color(0xFF1C5FD6),
    this.forecastColor = const Color(0xFF15803D),
    this.pastForecastColor = const Color(0xFF94A3B8),
    this.targetColor = const Color(0xFFEA580C),
    this.mutedColor = const Color(0xFF64748B),
    this.accentColor = const Color(0xFF03223F),
  });

  @override
  State<DemandChart> createState() => _DemandChartState();
}

class _DemandChartState extends State<DemandChart> {
  late DateTime _origin; // x = 0
  double _maxX = 1; // x of the last day
  double _span = 21; // days visible
  double _end = 1; // x at the right edge
  int? _chip;

  // Gestures (Listener: does not fight with the chart's own tap / tooltip handling)
  final Map<int, Offset> _pointers = {};
  double? _pinchStartDistance;
  double _pinchStartSpan = 21;

  static const _chips = <(String, double?)>[('7D', 7), ('14D', 14), ('30D', 30), ('All', null)];

  @override
  void initState() {
    super.initState();
    _setup();
  }

  @override
  void didUpdateWidget(covariant DemandChart old) {
    super.didUpdateWidget(old);
    if (old.actual != widget.actual || old.forecast != widget.forecast) _setup();
  }

  void _setup() {
    final dates = [...widget.actual.keys, ...widget.forecast.keys, ...widget.pastForecast.keys].map(_day).toList();
    final today = _day(DateTime.now());
    _origin = dates.isEmpty ? today : dates.reduce((a, b) => a.isBefore(b) ? a : b);
    final last = dates.isEmpty ? today : dates.reduce((a, b) => a.isAfter(b) ? a : b);
    _maxX = math.max(1, _between(_origin, last)).toDouble();
    _span = math.min(widget.initialDays.toDouble(), _maxX);
    _end = _maxX; // open on the newest days, so the forecast is visible
    _chip = _chips.indexWhere((c) => c.$2 == widget.initialDays.toDouble());
    if (_chip == -1) _chip = null;
  }

  double get _minSpan => math.min(5, _maxX);
  double _x(DateTime d) => _between(_origin, d).toDouble();
  DateTime _date(double x) => DateTime(_origin.year, _origin.month, _origin.day + x.round());

  void _zoomTo(double span, {bool toEnd = false}) => setState(() {
    _span = span.clamp(_minSpan, _maxX).toDouble();
    if (toEnd) _end = _maxX;
    _end = _end.clamp(_span, _maxX).toDouble();
  });

  void _panBy(double dx, double width) {
    if (width <= 0) return;
    setState(() {
      _chip = null;
      _end = (_end - dx / width * _span).clamp(_span, _maxX).toDouble();
    });
  }

  List<FlSpot> _spots(Map<DateTime, double> m) {
    final keys = m.keys.map(_day).toSet().toList()..sort();
    final byDay = {for (final e in m.entries) _day(e.key): e.value};
    return [for (final d in keys) FlSpot(_x(d), byDay[d]!)];
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final muted = TextStyle(fontSize: 10.5, color: w.mutedColor);
    if (w.actual.isEmpty && w.forecast.isEmpty) {
      return SizedBox(height: 140, child: Center(child: Text('No data yet.', style: TextStyle(color: w.mutedColor))));
    }

    final today = _day(DateTime.now());
    final values = [...w.actual.values, ...w.forecast.values, ...w.pastForecast.values, if (w.target != null) w.target!];
    final maxY = math.max(50.0, (values.reduce(math.max) * 1.15 / 50).ceil() * 50.0);
    final minX = _end - _span;
    final interval = _span <= 10 ? 1.0 : (_span <= 21 ? 3.0 : (_span <= 45 ? 7.0 : 14.0));

    // Join the forecast line to yesterday's actual so the two lines connect.
    final forecastMap = {for (final e in w.forecast.entries) _day(e.key): e.value};
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final yActual = w.actual[yesterday];
    if (yActual != null && forecastMap.containsKey(today)) forecastMap[yesterday] = yActual;

    LineChartBarData line(List<FlSpot> spots, Color c, {List<int>? dash, double width = 2.5, bool dots = true}) =>
        LineChartBarData(
          spots: spots,
          color: c,
          barWidth: width,
          dashArray: dash,
          dotData: FlDotData(
            show: dots && _span <= 31,
            getDotPainter: (s, p, b, i) =>
                FlDotCirclePainter(radius: 3, color: Colors.white, strokeWidth: 2, strokeColor: c),
          ),
        );

    final bars = [
      line(_spots(w.pastForecast), w.pastForecastColor, dash: [3, 3], width: 1.5, dots: false),
      line(_spots(w.actual), w.actualColor),
      line(_spots(forecastMap), w.forecastColor, dash: [6, 4]),
    ];
    final names = ['Past forecast', 'Actual', w.forecastLabel];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(spacing: 14, runSpacing: 6, children: [
          _Legend(color: w.actualColor, label: 'Actual', muted: w.mutedColor),
          _Legend(color: w.forecastColor, label: w.forecastLabel, dashed: true, muted: w.mutedColor),
          if (w.pastForecast.isNotEmpty)
            _Legend(color: w.pastForecastColor, label: 'Past forecast', dashed: true, muted: w.mutedColor),
          if (w.target != null)
            _Legend(color: w.targetColor, label: 'Target ${w.target!.round()}', dashed: true, muted: w.mutedColor),
        ]),
        const SizedBox(height: 12),
        LayoutBuilder(builder: (context, c) {
          return Listener(
            onPointerDown: (e) {
              _pointers[e.pointer] = e.localPosition;
              if (_pointers.length == 2) {
                final p = _pointers.values.toList();
                _pinchStartDistance = (p[0] - p[1]).distance;
                _pinchStartSpan = _span;
              }
            },
            onPointerMove: (e) {
              if (!_pointers.containsKey(e.pointer)) return;
              _pointers[e.pointer] = e.localPosition;
              if (_pointers.length == 1) {
                _panBy(e.delta.dx, c.maxWidth);
              } else if (_pointers.length == 2 && _pinchStartDistance != null && _pinchStartDistance! > 0) {
                final p = _pointers.values.toList();
                final d = (p[0] - p[1]).distance;
                if (d > 0) {
                  _chip = null;
                  _zoomTo(_pinchStartSpan * _pinchStartDistance! / d);
                }
              }
            },
            onPointerUp: (e) {
              _pointers.remove(e.pointer);
              _pinchStartDistance = null;
            },
            onPointerCancel: (e) {
              _pointers.remove(e.pointer);
              _pinchStartDistance = null;
            },
            child: SizedBox(
              height: w.height,
              child: LineChart(
                duration: Duration.zero, // follow the finger without animation lag
                LineChartData(
                  minX: minX,
                  maxX: _end,
                  minY: 0,
                  maxY: maxY,
                  clipData: const FlClipData.all(),
                  lineBarsData: bars,
                  borderData: FlBorderData(show: false),
                  gridData: FlGridData(
                    drawVerticalLine: false,
                    horizontalInterval: maxY / 4,
                    getDrawingHorizontalLine: (_) => const FlLine(color: Color(0xFFE3E8F0), strokeWidth: 1),
                  ),
                  extraLinesData: ExtraLinesData(
                    horizontalLines: [
                      if (w.target != null)
                        HorizontalLine(
                            y: w.target!, color: w.targetColor.withValues(alpha: 0.8), strokeWidth: 1.5, dashArray: [6, 4]),
                    ],
                    verticalLines: [
                      if (_x(today) >= minX && _x(today) <= _end)
                        VerticalLine(
                          x: _x(today),
                          color: Colors.black38,
                          strokeWidth: 1,
                          dashArray: [4, 4],
                          label: VerticalLineLabel(
                            show: true,
                            alignment: Alignment.topRight,
                            labelResolver: (_) => 'Today',
                            style: muted,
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
                        getTitlesWidget: (v, _) => Text(v.toStringAsFixed(0), style: muted),
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 28,
                        interval: interval,
                        getTitlesWidget: (v, _) {
                          if (v != v.roundToDouble() || v < minX - 0.01 || v > _end + 0.01) return const SizedBox();
                          final d = _date(v);
                          final isToday = d == today;
                          return Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(_short(d),
                                style: muted.copyWith(
                                    color: isToday ? w.accentColor : w.mutedColor,
                                    fontWeight: isToday ? FontWeight.w800 : FontWeight.w400)),
                          );
                        },
                      ),
                    ),
                  ),
                  lineTouchData: LineTouchData(
                    touchTooltipData: LineTouchTooltipData(
                      getTooltipColor: (_) => Colors.white,
                      tooltipBorder: const BorderSide(color: Color(0xFFE3E8F0)),
                      fitInsideHorizontally: true,
                      fitInsideVertically: true,
                      getTooltipItems: (spots) => [
                        for (var i = 0; i < spots.length; i++)
                          LineTooltipItem(
                            '${i == 0 ? '${_long(_date(spots[i].x))}\n' : ''}'
                                '${names[spots[i].barIndex]}: ${spots[i].y.toStringAsFixed(0)} gal',
                            TextStyle(color: spots[i].bar.color, fontSize: 11.5, fontWeight: FontWeight.w700),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }),
        if (_span < _maxX)
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(
              value: _end.clamp(_span, _maxX).toDouble(),
              min: _span,
              max: _maxX,
              activeColor: w.accentColor,
              inactiveColor: w.accentColor.withValues(alpha: 0.15),
              onChanged: (v) => setState(() {
                _chip = null;
                _end = v;
              }),
            ),
          ),
        Row(children: [
          for (var i = 0; i < _chips.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(_chips[i].$1),
                selected: _chip == i,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                selectedColor: w.accentColor.withValues(alpha: 0.12),
                labelStyle: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w700, color: _chip == i ? w.accentColor : w.mutedColor),
                onSelected: (_) {
                  _chip = i;
                  _zoomTo(_chips[i].$2 ?? _maxX, toEnd: true);
                },
              ),
            ),
          const Spacer(),
          IconButton(
            tooltip: 'Zoom out',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.zoom_out, color: w.mutedColor),
            onPressed: () {
              _chip = null;
              _zoomTo(_span * 1.5);
            },
          ),
          IconButton(
            tooltip: 'Zoom in',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.zoom_in, color: w.mutedColor),
            onPressed: () {
              _chip = null;
              _zoomTo(_span / 1.5);
            },
          ),
        ]),
        Text('Drag to move · pinch to zoom · tap a point for values',
            style: TextStyle(fontSize: 10.5, color: w.mutedColor)),
      ],
    );
  }
}

class _Legend extends StatelessWidget {
  final Color color;
  final String label;
  final bool dashed;
  final Color muted;
  const _Legend({required this.color, required this.label, this.dashed = false, required this.muted});

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
    if (dashed) ...[
      Container(width: 6, height: 2.5, color: color),
      const SizedBox(width: 2),
      Container(width: 6, height: 2.5, color: color),
    ] else
      Container(width: 14, height: 2.5, color: color),
    const SizedBox(width: 6),
    Text(label, style: TextStyle(fontSize: 11.5, color: muted)),
  ]);
}