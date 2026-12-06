import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../constants/ops_config.dart';
import '../../constants/service_areas.dart';
import '../../services/forecast_service.dart';
import '../../utils/format.dart';
import '../../utils/validators.dart';
import 'admin_drawer.dart';

/// Barangay delivery schedule - the same rules as the Python script
/// (forecasting/wacky_forecast.py, build_delivery_schedule):
///
///   Tier 1: 3+ open orders AND no delivery to the barangay in 3+ days
///   Tier 2: no delivery in 3+ days
///   Tier 3: everything else with open orders
///
/// Inside a tier: higher forecast gallons for the next 3 days first (primary
/// per-barangay model from `area_forecasts`), then the longest wait.
/// Barangays are added whole, in that order, until the 300-gallon daily
/// target is reached (the last one may carry the route past 300). The rest
/// wait for the next day, when their tier rises.
class DeliveryScheduleScreen extends StatefulWidget {
  const DeliveryScheduleScreen({super.key});

  @override
  State<DeliveryScheduleScreen> createState() => _DeliveryScheduleScreenState();
}

class _ScheduleRow {
  final String area;
  final int orders;
  final double gallons;
  final int daysSince; // 999 = never delivered
  final double forecast3d;
  final int tier;
  final List<Map<String, dynamic>> openOrders;
  bool scheduled = false;
  int? rank;

  _ScheduleRow({
    required this.area,
    required this.orders,
    required this.gallons,
    required this.daysSince,
    required this.forecast3d,
    required this.tier,
    required this.openOrders,
  });
}

class _DeliveryScheduleScreenState extends State<DeliveryScheduleScreen> {
  final _db = Supabase.instance.client;
  bool _loading = true;
  String? _error;
  List<_ScheduleRow> _rows = [];
  double _scheduledGallons = 0;
  bool _hasForecast = false;

  @override
  void initState() {
    super.initState();
    _build();
  }

  Future<void> _build() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final today = todayLocal();

      // Open orders that still need a delivery (not yet on the road).
      final orders = List<Map<String, dynamic>>.from(await _db
          .from('delivery_requests')
          .select('id, customer_id, customer_name, area, gallons_requested, requested_at, status')
          .inFilter('status', ['pending', 'assigned'])
          .order('requested_at'));

      // Last delivery per barangay (view over all recorded sales).
      final last = <String, DateTime>{};
      for (final r in List<Map<String, dynamic>>.from(
          await _db.from('area_last_delivery').select('area, last_delivery_date'))) {
        final a = '${r['area'] ?? ''}'.trim();
        final d = DateTime.tryParse('${r['last_delivery_date']}');
        if (a.isNotEmpty && d != null) last[a] = d;
      }

      final forecast = await ForecastService().loadAreaForecasts(from: today, days: kForecastDays);

      final byArea = <String, List<Map<String, dynamic>>>{};
      for (final o in orders) {
        final a = '${o['area'] ?? ''}'.trim();
        byArea.putIfAbsent(a.isEmpty ? 'No barangay' : a, () => []).add(o);
      }

      final rows = <_ScheduleRow>[];
      byArea.forEach((area, list) {
        final lastDate = last[area];
        final daysSince = lastDate == null ? 999 : today.difference(DateTime(lastDate.year, lastDate.month, lastDate.day)).inDays;
        final gallons = list.fold<double>(0, (s, o) => s + ((o['gallons_requested'] as num?)?.toDouble() ?? 0));
        final stale = daysSince >= kStaleDays;
        final tier = (list.length >= kTier1MinOrders && stale) ? 1 : (stale ? 2 : 3);
        rows.add(_ScheduleRow(
          area: area,
          orders: list.length,
          gallons: gallons,
          daysSince: daysSince,
          forecast3d: forecast[area] ?? 0,
          tier: tier,
          openOrders: list,
        ));
      });

      rows.sort((a, b) {
        if (a.tier != b.tier) return a.tier.compareTo(b.tier);
        if (a.forecast3d != b.forecast3d) return b.forecast3d.compareTo(a.forecast3d);
        return b.daysSince.compareTo(a.daysSince);
      });

      var total = 0.0;
      var rank = 0;
      for (final r in rows) {
        if (total < kDailyTargetGallons) {
          r.scheduled = true;
          r.rank = ++rank;
          total += r.gallons;
        }
      }

      if (!mounted) return;
      setState(() {
        _rows = rows;
        _scheduledGallons = total;
        _hasForecast = forecast.isNotEmpty;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not build the schedule: ${friendlyError(e)}';
        _loading = false;
      });
    }
  }

  Widget _tierBadge(int tier) {
    final (label, bg, fg) = switch (tier) {
      1 => ('TIER 1: 3+ orders, 3+ days', const Color(0xFFFEE2E2), const Color(0xFF991B1B)),
      2 => ('TIER 2: 3+ days waiting', const Color(0xFFFEF3C7), const Color(0xFF92400E)),
      _ => ('TIER 3: recently served', const Color(0xFFE0F2FE), const Color(0xFF075985)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: fg)),
    );
  }

  Widget _rowCard(_ScheduleRow r) {
    final town = municipalityOf(r.area);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: r.scheduled ? Colors.white : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: r.scheduled ? const Color(0xFF0284C7) : const Color(0xFFE2E8F0),
          width: r.scheduled ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            if (r.rank != null)
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                margin: const EdgeInsets.only(right: 8),
                decoration: const BoxDecoration(color: Color(0xFF0284C7), shape: BoxShape.circle),
                child: Text('${r.rank}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
              ),
            Expanded(
              child: Text(r.area, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold, color: Color(0xFF0F172A))),
            ),
            _tierBadge(r.tier),
          ]),
          const SizedBox(height: 6),
          Text(
            [
              '${r.orders} order(s) • ${fmtNum(r.gallons)} gal',
              r.daysSince >= 999 ? 'never delivered' : '${r.daysSince} day(s) since last delivery',
              if (town == null && r.area != 'No barangay') 'not in service list',
            ].join(' • '),
            style: const TextStyle(fontSize: 12.5, color: Color(0xFF475569)),
          ),
          if (_hasForecast)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('Forecast next $kForecastDays days: ${fmtNum(r.forecast3d.roundToDouble())} gal',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF026AA7), fontWeight: FontWeight.w600)),
            ),
          const Divider(height: 16),
          for (final o in r.openOrders)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '• ${(o['customer_name'] as String?)?.trim().isNotEmpty == true ? o['customer_name'] : 'Customer'}: '
                '${o['gallons_requested']} gal${o['status'] == 'assigned' ? ' (assigned)' : ''}',
                style: const TextStyle(fontSize: 12, color: Color(0xFF334155)),
              ),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheduled = _rows.where((r) => r.scheduled).toList();
    final deferred = _rows.where((r) => !r.scheduled).toList();
    final reached = _scheduledGallons >= kDailyTargetGallons;

    return Scaffold(
      drawer: const AdminDrawer(selected: AdminNav.schedule),
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Delivery Schedule'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loading ? null : _build, tooltip: 'Rebuild schedule'),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
              : RefreshIndicator(
                  onRefresh: _build,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    children: [
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text("Today's route: ${fmtNum(_scheduledGallons)} gal",
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                            Text('Daily target ${fmtNum(kDailyTargetGallons)} gal',
                                style: const TextStyle(fontSize: 12, color: Colors.grey)),
                            const SizedBox(height: 10),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: LinearProgressIndicator(
                                value: (_scheduledGallons / kDailyTargetGallons).clamp(0.0, 1.0).toDouble(),
                                minHeight: 12,
                                backgroundColor: Colors.grey.shade200,
                                color: reached ? const Color(0xFF10B981) : Colors.orange,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              reached
                                  ? 'Target reached. ${deferred.length} barangay(s) wait for the next route.'
                                  : 'Below target: not enough open orders yet.',
                              style: TextStyle(fontSize: 12, color: reached ? const Color(0xFF15803D) : Colors.orange.shade800),
                            ),
                            if (!_hasForecast)
                              const Padding(
                                padding: EdgeInsets.only(top: 6),
                                child: Text('No per-barangay forecast yet: ordered by tier and waiting time only.',
                                    style: TextStyle(fontSize: 11.5, color: Colors.grey)),
                              ),
                          ]),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (_rows.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: Text('No open orders to schedule.')),
                        ),
                      if (scheduled.isNotEmpty) ...[
                        const Text('Scheduled today', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 8),
                        ...scheduled.map(_rowCard),
                      ],
                      if (deferred.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        const Text('Waiting for the next route', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 8),
                        ...deferred.map(_rowCard),
                      ],
                    ],
                  ),
                ),
    );
  }
}
