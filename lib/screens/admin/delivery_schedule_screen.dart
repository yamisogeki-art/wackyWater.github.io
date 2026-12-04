import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../constants/service_areas.dart';
import 'admin_drawer.dart';

/// Admin & Driver: Barangay Delivery Scheduling & Priority Engine
///
/// Municipality Group Order:
///   1. Ipil Group (groupRank = 0)
///   2. RT Lim Group (groupRank = 1)
///   3. Other Barangays (groupRank = 2)
///
/// Priority 1 (Highest) — Active Order + 3-Day Barangay Due: Active order in barangay unvisited for 3+ days.
/// Priority 2 (Medium)  — 3-Day Barangay Due Only: Barangay unvisited for 3+ days without active customer orders.
/// Priority 3 (Lowest)  — Active Customer Order Only: Active order in barangay visited within last 3 days.
class DeliveryScheduleScreen extends StatefulWidget {
  const DeliveryScheduleScreen({super.key});

  @override
  State<DeliveryScheduleScreen> createState() => _DeliveryScheduleScreenState();
}

class _DeliveryScheduleScreenState extends State<DeliveryScheduleScreen> {
  static const int _minTargetGallons = 400;
  static const int _maxTargetGallons = 800;
  static const int _overdueDays = 3;

  // Score weights combining urgency, predicted demand, and active pending order volume
  static const double _overdueWeight = 10.0;
  static const double _forecastWeight = 1.0;
  static const double _pendingWeight = 1.5;

  // Barangays of Ipil, Zamboanga Sibugay (normalized lowercase with common variants)
  static const Set<String> _ipilBarangays = {
    'bacalan',
    'bangkerohan',
    'buluan',
    'bulu-an',
    'caparan',
    'domandan',
    'don andres',
    'dona josefa',
    'doña josefa',
    'guituan',
    'ipil heights',
    'labi',
    'labe',
    'logan',
    'lower ipil heights',
    'tirso babiera',
    'lower taway',
    'lumbia',
    'maasin',
    'magdaup',
    'makilas',
    'pangi',
    'poblacion',
    'ruiz',
    'sanito',
    'suclema',
    'taway',
    'tenan',
    'tiayon',
    'timalang',
    'tomitom',
    'upper pangi',
    "veteran's village",
    'veterans village',
  };

  // Barangays of Roseller T. Lim (RT Lim), Zamboanga Sibugay
  static const Set<String> _rtLimBarangays = {
    'ali alsree',
    'balansag',
    'calula',
    'casacon',
    'don perfecto',
    'gango',
    'katipunan',
    'kulambugan',
    'mabini',
    'magsaysay',
    'malubal',
    'new antique',
    'new sagay',
    'palmera',
    'pres. roxas',
    'president roxas',
    'remedios',
    'san antonio',
    'san fernandino',
    'san jose',
    'santo rosario',
    'siawang',
    'silingan',
    'surabay',
    'taruc',
    'tilasan',
    'tupilac',
  };

  bool _isLoading = true;
  String? _errorMessage;

  List<_BarangayScheduleItem> _scheduleItems = [];
  double _todaysPlannedGallons = 0;
  final Map<String, String> _customerNames = {};

  double? _totalPredictedGallons;
  String? _modelSummaryLabel;

  @override
  void initState() {
    super.initState();
    _buildSchedule();
  }

  String _normalizeKey(String raw) {
    return raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  String _isoDateOnly(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  String? _extractArea(dynamic row) {
    if (row is! Map) return null;
    final directArea = (row['area'] as String?)?.trim();
    if (directArea != null && directArea.isNotEmpty) return directArea;

    final dr = row['delivery_requests'];
    if (dr is Map) {
      final drArea = (dr['area'] as String?)?.trim();
      if (drArea != null && drArea.isNotEmpty) return drArea;
    }
    return null;
  }

  /// Returns (groupName, groupRank):
  ///   0 = Ipil Group
  ///   1 = RT Lim Group
  ///   2 = Other Barangays
  (String, int) _municipalityGroupFor(String barangay) {
    final normalized = _normalizeKey(barangay);
    if (normalized.startsWith('ipil') || _ipilBarangays.contains(normalized)) {
      return ('Ipil Group', 0);
    }
    if (normalized.startsWith('rt lim') ||
        normalized.startsWith('roseller') ||
        _rtLimBarangays.contains(normalized)) {
      return ('RT Lim Group', 1);
    }
    return ('Other Barangays', 2);
  }

  Future<void> _loadCustomers() async {
    _customerNames.clear();
    try {
      final response = await Supabase.instance.client
          .from('profiles')
          .select('id, full_name')
          .eq('role', 'customer');
      for (final row in List.from(response)) {
        final id = row['id']?.toString();
        final fullName = (row['full_name'] as String?)?.trim();
        if (id != null && id.isNotEmpty && fullName != null && fullName.isNotEmpty) {
          _customerNames[id] = fullName;
        }
      }
    } catch (_) {
      // Optional lookup; fallback to order customer_name or short ID.
    }
  }

  String _nameFor(Map order) {
    final directName = (order['customer_name'] as String?)?.trim();
    if (directName != null && directName.isNotEmpty) {
      return directName;
    }
    final customerId = (order['customer_id'] ?? '').toString();
    if (_customerNames.containsKey(customerId)) {
      return _customerNames[customerId]!;
    }
    return customerId.length > 8 ? customerId.substring(0, 8) : customerId;
  }

  Future _loadBarangayForecasts({
    required List history,
    required List areaDemandRows,
    required List forecastRows,
    required String todayStr,
  }) async {
    final result = <String, _BarangayForecastValues>{};

    // 1. Pick forecast row from `forecasts` for todayStr or earliest upcoming forecast_date
    double? aggregateForecastGallons;
    String? chosenModelVersion;

    if (forecastRows.isNotEmpty) {
      final exactToday = forecastRows.where((r) => r['forecast_date']?.toString() == todayStr).toList();
      final candidates = exactToday.isNotEmpty ? exactToday : forecastRows;
      final firstDate = candidates.first['forecast_date']?.toString();
      final sameDateRows = candidates.where((r) => r['forecast_date']?.toString() == firstDate).toList();

      Map? selected;
      for (final preferred in ['lightgbm', 'xgboost']) {
        final match = sameDateRows.where((r) => (r['model_version']?.toString().toLowerCase() ?? '') == preferred);
        if (match.isNotEmpty) {
          selected = match.first as Map;
          break;
        }
      }
      selected ??= sameDateRows.first as Map;

      aggregateForecastGallons = (selected['predicted_gallons'] as num?)?.toDouble();
      chosenModelVersion = selected['model_version']?.toString();
    }

    // 2. Use latest available `daily_area_demand` rows (`delivery_date`, `area`, `orders`, `gallons`)
    final areaDemandByKey = <String, double>{};
    double areaDemandSum = 0.0;

    if (areaDemandRows.isNotEmpty) {
      final latestDate = areaDemandRows.first['delivery_date']?.toString();
      for (final row in areaDemandRows) {
        if (row['delivery_date']?.toString() != latestDate) continue;
        final area = (row['area'] as String?)?.trim();
        if (area == null || area.isEmpty) continue;
        final gal = (row['gallons'] as num?)?.toDouble() ?? 0.0;
        final key = _normalizeKey(area);
        areaDemandByKey[key] = (areaDemandByKey[key] ?? 0.0) + gal;
        areaDemandSum += gal;
      }
    }

    // 3. Historical fallback from `customer_transactions` (`transaction_date`, `area`, `gallons`)
    final barangayHistTotals = <String, double>{};
    final barangayHistDays = <String, Set<String>>{};

    for (final row in history) {
      final area = _extractArea(row);
      final dateStr = row['transaction_date']?.toString();
      if (area == null || area.isEmpty || dateStr == null) continue;
      final dt = DateTime.tryParse(dateStr);
      if (dt == null) continue;

      final key = _normalizeKey(area);
      final dayKey = '${dt.year}-${dt.month}-${dt.day}';
      final gal = (row['gallons'] as num?)?.toDouble() ??
          ((row['delivery_requests'] is Map)
              ? ((row['delivery_requests']['gallons_requested'] as num?)?.toDouble() ?? 0.0)
              : 0.0);

      barangayHistTotals[key] = (barangayHistTotals[key] ?? 0.0) + gal;
      barangayHistDays.putIfAbsent(key, () => <String>{}).add(dayKey);
    }

    final allKeys = <String>{
      ...areaDemandByKey.keys,
      ...barangayHistTotals.keys,
      for (final a in serviceableAreas) _normalizeKey(a),
    };

    final scaleFactor = (aggregateForecastGallons != null && areaDemandSum > 0)
        ? (aggregateForecastGallons / areaDemandSum)
        : 1.0;

    for (final key in allKeys) {
      if (areaDemandByKey.containsKey(key)) {
        final baseGal = areaDemandByKey[key]!;
        final estGal = aggregateForecastGallons != null ? baseGal * scaleFactor : baseGal;
        result[key] = _BarangayForecastValues(
          predictedGallons: estGal,
          source: chosenModelVersion ?? 'daily_area_demand',
        );
      } else if (barangayHistTotals.containsKey(key)) {
        final daysCount = barangayHistDays[key]?.length ?? 1;
        final avgEstimate = daysCount > 0 ? (barangayHistTotals[key]! / daysCount) : 0.0;
        result[key] = _BarangayForecastValues(
          predictedGallons: avgEstimate,
          source: 'historical_avg',
        );
      }
    }

    _totalPredictedGallons = aggregateForecastGallons;
    _modelSummaryLabel = chosenModelVersion != null
        ? '$chosenModelVersion + daily_area_demand'
        : 'daily_area_demand';

    return result;
  }

  Future<void> _buildSchedule() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      await _loadCustomers();
      final todayStr = _isoDateOnly(DateTime.now());

      // Active pending orders using direct `area` column on `delivery_requests`
      final pendingRaw = await Supabase.instance.client
          .from('delivery_requests')
          .select('id, customer_id, customer_name, area, gallons_requested, requested_at')
          .eq('status', 'pending')
          .order('requested_at');

      // Transaction history using direct `area`, `transaction_date`, and `gallons`
      final historyRaw = await Supabase.instance.client
          .from('customer_transactions')
          .select('transaction_date, area, gallons, delivery_requests(area, gallons_requested)');

      // Area demand from `daily_area_demand`
      final areaDemandRaw = await Supabase.instance.client
          .from('daily_area_demand')
          .select('delivery_date, area, orders, gallons')
          .lte('delivery_date', todayStr)
          .order('delivery_date', ascending: false)
          .limit(300);

      // Model forecasts from `forecasts`
      final forecastRaw = await Supabase.instance.client
          .from('forecasts')
          .select('forecast_date, predicted_gallons, model_version, created_at')
          .gte('forecast_date', todayStr)
          .order('forecast_date', ascending: true);

      final pending = List.from(pendingRaw);
      final history = List.from(historyRaw);
      final areaDemandRows = List.from(areaDemandRaw);
      final forecastRows = List.from(forecastRaw);

      final barangayForecastMap = await _loadBarangayForecasts(
        history: history,
        areaDemandRows: areaDemandRows,
        forecastRows: forecastRows,
        todayStr: todayStr,
      );

      // Track last-served date per normalized barangay key + display label
      final lastServedMap = <String, DateTime>{};
      final displayLabels = <String, String>{
        for (final a in serviceableAreas) _normalizeKey(a): a.trim(),
      };

      for (final row in history) {
        final area = _extractArea(row);
        if (area == null || area.isEmpty) continue;
        final rawDate = row['transaction_date'];
        if (rawDate == null) continue;
        final parsed = DateTime.tryParse(rawDate.toString());
        if (parsed == null) continue;

        final normKey = _normalizeKey(area);
        displayLabels.putIfAbsent(normKey, () => area.trim());
        if (!lastServedMap.containsKey(normKey) || parsed.isAfter(lastServedMap[normKey]!)) {
          lastServedMap[normKey] = parsed;
        }
      }

      // Group active orders by normalized barangay key
      final pendingByBarangay = <String, List>{};
      for (final order in pending) {
        final area = _extractArea(order);
        final cleanArea = (area == null || area.isEmpty) ? 'Unassigned Barangay' : area.trim();
        final normKey = _normalizeKey(cleanArea);
        displayLabels.putIfAbsent(normKey, () => cleanArea);
        pendingByBarangay.putIfAbsent(normKey, () => []).add(order);
      }

      final allKnownKeys = <String>{
        ...displayLabels.keys,
        ...pendingByBarangay.keys,
        ...lastServedMap.keys,
        ...barangayForecastMap.keys,
      };

      final today = DateTime.now();
      final scheduleList = <_BarangayScheduleItem>[];
      var runningPendingGallons = 0.0;
      var runningEstimatedGallons = 0.0;

      for (final key in allKnownKeys) {
        final barangay = displayLabels[key] ?? key;
        final activeOrders = pendingByBarangay[key] ?? [];
        final lastServedDate = lastServedMap[key];
        final daysUnvisited = lastServedDate == null
            ? 9999
            : today.difference(lastServedDate).inDays;
        final is3DayDue = daysUnvisited >= _overdueDays;
        final hasActiveOrder = activeOrders.isNotEmpty;

        // Skip barangays with no active orders AND delivered within last 3 days
        if (!hasActiveOrder && !is3DayDue) continue;

        int priorityTier;
        if (hasActiveOrder && is3DayDue) {
          priorityTier = 1; // Priority 1: Active Order + 3-Day Barangay Due
        } else if (is3DayDue) {
          priorityTier = 2; // Priority 2: 3-Day Barangay Due Only
        } else {
          priorityTier = 3; // Priority 3: Active Customer Order Only
        }

        double pendingGallons = 0;
        for (final o in activeOrders) {
          pendingGallons += (o['gallons_requested'] as num?)?.toDouble() ?? 0;
        }

        final forecastEntry = barangayForecastMap[key] ??
            const _BarangayForecastValues(
              predictedGallons: 0,
              source: 'none',
            );

        final effectiveOverdue = daysUnvisited >= 999 ? 14 : daysUnvisited;
        final combinedScore = (effectiveOverdue * _overdueWeight) +
            (forecastEntry.predictedGallons * _forecastWeight) +
            (pendingGallons * _pendingWeight);

        runningPendingGallons += pendingGallons;
        runningEstimatedGallons += forecastEntry.predictedGallons;

        final (groupName, groupRank) = _municipalityGroupFor(barangay);

        scheduleList.add(_BarangayScheduleItem(
          barangay: barangay,
          municipalityGroup: groupName,
          groupRank: groupRank,
          priorityTier: priorityTier,
          daysUnvisited: daysUnvisited,
          activeOrders: activeOrders,
          totalGallons: pendingGallons,
          predictedGallons: forecastEntry.predictedGallons,
          forecastSource: forecastEntry.source,
          combinedScore: combinedScore,
          lastServedDate: lastServedDate,
        ));
      }

      scheduleList.sort((a, b) {
        if (a.groupRank != b.groupRank) {
          return a.groupRank.compareTo(b.groupRank);
        }
        if (a.priorityTier != b.priorityTier) {
          return a.priorityTier.compareTo(b.priorityTier);
        }
        if (a.combinedScore != b.combinedScore) {
          return b.combinedScore.compareTo(a.combinedScore);
        }
        return b.daysUnvisited.compareTo(a.daysUnvisited);
      });

      if (mounted) {
        setState(() {
          _scheduleItems = scheduleList;
          _todaysPlannedGallons = runningPendingGallons;
          _totalPredictedGallons =
              _totalPredictedGallons ?? (runningEstimatedGallons > 0 ? runningEstimatedGallons : null);
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = 'Failed to generate delivery schedule: $e';
          _isLoading = false;
        });
      }
    }
  }

  Widget _priorityBadge(int tier) {
    String label;
    Color bg;
    Color fg;

    switch (tier) {
      case 1:
        label = 'PRIORITY 1: Active Order + 3-Day Due';
        bg = const Color(0xFFFEE2E2);
        fg = const Color(0xFF991B1B);
        break;
      case 2:
        label = 'PRIORITY 2: 3-Day Barangay Due Only';
        bg = const Color(0xFFFEF3C7);
        fg = const Color(0xFF92400E);
        break;
      case 3:
      default:
        label = 'PRIORITY 3: Active Order Only';
        bg = const Color(0xFFE0F2FE);
        fg = const Color(0xFF075985);
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: fg),
      ),
    );
  }

  Widget _groupHeader(String groupName, List<_BarangayScheduleItem> items) {
    final pendingGal = items.fold<double>(0, (sum, item) => sum + item.totalGallons);
    final forecastGal = items.fold<double>(0, (sum, item) => sum + item.predictedGallons);

    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            '$groupName (${items.length})',
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Color(0xFF0F172A),
            ),
          ),
          Text(
            'Orders: ${pendingGal.toInt()} Gal • Est: ${forecastGal.toInt()} Gal',
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
              color: Color(0xFF0284C7),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildGroupedScheduleWidgets() {
    if (_scheduleItems.isEmpty) {
      return [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 16),
          child: Center(
            child: Text(
              'All barangays delivered within last 3 days and no active orders.',
              style: TextStyle(color: Color(0xFF64748B)),
            ),
          ),
        ),
      ];
    }

    final groupedMap = <String, List<_BarangayScheduleItem>>{};
    for (final item in _scheduleItems) {
      groupedMap.putIfAbsent(item.municipalityGroup, () => []).add(item);
    }

    final widgets = <Widget>[];
    for (final entry in groupedMap.entries) {
      widgets.add(_groupHeader(entry.key, entry.value));

      for (final item in entry.value) {
        final unvisitedStr = item.daysUnvisited >= 999
            ? 'Never delivered'
            : '${item.daysUnvisited} days since last delivery';

        widgets.add(
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: item.priorityTier == 1
                    ? const Color(0xFFFCA5A5)
                    : (item.priorityTier == 2
                    ? const Color(0xFFFDE68A)
                    : const Color(0xFFE2E8F0)),
                width: item.priorityTier == 1 ? 1.5 : 1,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x0A000000),
                  blurRadius: 6,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          item.barangay,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _priorityBadge(item.priorityTier),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Icon(Icons.schedule, size: 14, color: Color(0xFF64748B)),
                      const SizedBox(width: 4),
                      Text(
                        unvisitedStr,
                        style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
                      ),
                      const Spacer(),
                      if (item.totalGallons > 0)
                        Text(
                          '${item.activeOrders.length} Order(s) • ${item.totalGallons.toInt()} Gal',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF0284C7),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Est. Volume: ${item.predictedGallons.toStringAsFixed(0)} Gal (${item.forecastSource})',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF0F766E),
                        ),
                      ),
                      Text(
                        'Score: ${item.combinedScore.toStringAsFixed(0)}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF475569),
                        ),
                      ),
                    ],
                  ),
                  if (item.activeOrders.isNotEmpty) ...[
                    const Divider(height: 16),
                    ...item.activeOrders.map((ord) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          '• ${_nameFor(ord as Map)}: ${ord['gallons_requested']} Gal',
                          style: const TextStyle(fontSize: 12, color: Color(0xFF334155)),
                        ),
                      );
                    }),
                  ],
                ],
              ),
            ),
          ),
        );
      }
    }

    return widgets;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: const AdminDrawer(selected: AdminNav.schedule),
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Barangay Delivery Schedule'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _isLoading ? null : _buildSchedule,
            tooltip: 'Rebuild schedule',
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _errorMessage != null
          ? Center(child: Text(_errorMessage!))
          : ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _TargetGauge(
            total: _todaysPlannedGallons,
            min: _minTargetGallons.toDouble(),
            max: _maxTargetGallons.toDouble(),
            predicted: _totalPredictedGallons,
            modelVersion: _modelSummaryLabel,
          ),
          const SizedBox(height: 16),
          Text(
            'Prioritized Barangay Queue (${_scheduleItems.length} Barangays)',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 4),
          ..._buildGroupedScheduleWidgets(),
        ],
      ),
    );
  }
}

class _BarangayForecastValues {
  final double predictedGallons;
  final String source;

  const _BarangayForecastValues({
    required this.predictedGallons,
    required this.source,
  });
}

class _BarangayScheduleItem {
  final String barangay;
  final String municipalityGroup;
  final int groupRank;
  final int priorityTier;
  final int daysUnvisited;
  final List activeOrders;
  final double totalGallons;
  final double predictedGallons;
  final String forecastSource;
  final double combinedScore;
  final DateTime? lastServedDate;

  const _BarangayScheduleItem({
    required this.barangay,
    required this.municipalityGroup,
    required this.groupRank,
    required this.priorityTier,
    required this.daysUnvisited,
    required this.activeOrders,
    required this.totalGallons,
    required this.predictedGallons,
    required this.forecastSource,
    required this.combinedScore,
    this.lastServedDate,
  });
}

class _TargetGauge extends StatelessWidget {
  final double total;
  final double min;
  final double max;
  final double? predicted;
  final String? modelVersion;

  const _TargetGauge({
    required this.total,
    required this.min,
    required this.max,
    this.predicted,
    this.modelVersion,
  });

  @override
  Widget build(BuildContext context) {
    final fraction = (total / max).clamp(0.0, 1.0);
    final belowMin = total < min;
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    "Today's Planned Volume: ${total.toStringAsFixed(0)} gal",
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                  ),
                ),
                Text(
                  'Target ${min.toStringAsFixed(0)}-${max.toStringAsFixed(0)} gal',
                  style: const TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600),
                ),
              ],
            ),
            if (predicted != null) ...[
              const SizedBox(height: 4),
              Text(
                'Forecasted Need: ${predicted!.toStringAsFixed(0)} gal (${modelVersion ?? 'daily_area_demand'})',
                style: const TextStyle(fontSize: 12, color: Color(0xFF0284C7), fontWeight: FontWeight.bold),
              ),
            ],
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: fraction,
                minHeight: 14,
                backgroundColor: Colors.grey.shade200,
                color: belowMin ? Colors.orange : const Color(0xFF10B981),
              ),
            ),
            const SizedBox(height: 6),
            if (belowMin)
              const Text(
                'Below target - not enough pending orders right now.',
                style: TextStyle(color: Colors.orange, fontSize: 12),
              )
            else
              const Text(
                'Within target delivery range.',
                style: TextStyle(color: Color(0xFF15803D), fontSize: 12, fontWeight: FontWeight.w600),
              ),
          ],
        ),
      ),
    );
  }
}