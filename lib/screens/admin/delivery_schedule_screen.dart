import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../constants/service_areas.dart';
import '../../services/forecast_service.dart';
import 'admin_drawer.dart';

/// Admin & Driver: Barangay Delivery Scheduling & Priority Engine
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

  bool _isLoading = true;
  String? _errorMessage;

  List<_BarangayScheduleItem> _scheduleItems = [];
  double _todaysTotalGallons = 0;
  List<Map<String, dynamic>> _customers = [];

  double? _predictedGallons;
  String? _modelVersion;

  @override
  void initState() {
    super.initState();
    _buildSchedule();
  }

  Future<void> _loadCustomers() async {
    final response = await Supabase.instance.client
        .from('profiles')
        .select('id, full_name')
        .eq('role', 'customer');
    _customers = List<Map<String, dynamic>>.from(response);
  }

  String _nameFor(String customerId) {
    final match = _customers.where((c) => c['id'] == customerId);
    if (match.isEmpty) return customerId.length > 8 ? customerId.substring(0, 8) : customerId;
    final name = match.first['full_name'] as String?;
    return (name != null && name.trim().isNotEmpty) ? name : (customerId.length > 8 ? customerId.substring(0, 8) : customerId);
  }

  Future<void> _buildSchedule() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      await _loadCustomers();

      // Load forecast demand if available
      try {
        final forecastRes = await ForecastService().load();
        if (forecastRes.forecast.isNotEmpty) {
          _predictedGallons = forecastRes.forecast.first.gallons;
          _modelVersion = forecastRes.modelVersion;
        }
      } catch (_) {}

      // Active pending orders with customer addresses
      final pendingRaw = await Supabase.instance.client
          .from('delivery_requests')
          .select('id, customer_id, address_id, gallons_requested, requested_at, '
          'customer_addresses(area, label)')
          .eq('status', 'pending')
          .order('requested_at');

      // Delivery history
      final historyRaw = await Supabase.instance.client
          .from('customer_transactions')
          .select('transaction_date, delivery_requests(address_id, customer_addresses(area))');

      final pending = List<Map<String, dynamic>>.from(pendingRaw);
      final history = List<Map<String, dynamic>>.from(historyRaw);

      // Track last-served timestamp per barangay
      final lastServedMap = <String, DateTime>{};
      for (final row in history) {
        final deliveryRequest = row['delivery_requests'];
        if (deliveryRequest == null) continue;
        final area = deliveryRequest['customer_addresses']?['area'] as String?;
        if (area == null || area.trim().isEmpty) continue;
        final date = DateTime.tryParse(row['transaction_date'] as String);
        if (date == null) continue;
        final cleanArea = area.trim();
        if (!lastServedMap.containsKey(cleanArea) || date.isAfter(lastServedMap[cleanArea]!)) {
          lastServedMap[cleanArea] = date;
        }
      }

      // Group active orders by barangay
      final pendingByBarangay = <String, List<Map<String, dynamic>>>{};
      for (final order in pending) {
        final area = (order['customer_addresses']?['area'] as String?)?.trim();
        final key = (area == null || area.isEmpty) ? 'Unassigned Barangay' : area;
        pendingByBarangay.putIfAbsent(key, () => []).add(order);
      }

      // Build comprehensive list across all serviceable barangays + unassigned active orders
      final allKnownBarangays = <String>{
        ...serviceableAreas,
        ...pendingByBarangay.keys,
        ...lastServedMap.keys,
      };

      final today = DateTime.now();
      final scheduleList = <_BarangayScheduleItem>[];
      var runningVolume = 0.0;

      for (final barangay in allKnownBarangays) {
        final activeOrders = pendingByBarangay[barangay] ?? [];
        final lastServedDate = lastServedMap[barangay];
        final daysUnvisited = lastServedDate == null ? 9999 : today.difference(lastServedDate).inDays;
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

        double totalGallons = 0;
        for (final o in activeOrders) {
          totalGallons += (o['gallons_requested'] as num?)?.toDouble() ?? 0;
        }

        runningVolume += totalGallons;

        scheduleList.add(_BarangayScheduleItem(
          barangay: barangay,
          priorityTier: priorityTier,
          daysUnvisited: daysUnvisited,
          activeOrders: activeOrders,
          totalGallons: totalGallons,
          lastServedDate: lastServedDate,
        ));
      }

      // Sort strictly by Priority Tier (1 -> 2 -> 3), then days unvisited (descending), then gallon volume (descending)
      scheduleList.sort((a, b) {
        if (a.priorityTier != b.priorityTier) return a.priorityTier.compareTo(b.priorityTier);
        if (a.daysUnvisited != b.daysUnvisited) return b.daysUnvisited.compareTo(a.daysUnvisited);
        return b.totalGallons.compareTo(a.totalGallons);
      });

      if (mounted) {
        setState(() {
          _scheduleItems = scheduleList;
          _todaysTotalGallons = runningVolume;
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
                      total: _todaysTotalGallons,
                      min: _minTargetGallons.toDouble(),
                      max: _maxTargetGallons.toDouble(),
                      predicted: _predictedGallons,
                      modelVersion: _modelVersion,
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'Prioritized Barangay Queue (${_scheduleItems.length} Barangays)',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                    ),
                    const SizedBox(height: 8),
                    if (_scheduleItems.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Center(
                          child: Text(
                            'All barangays delivered within last 3 days and no active orders.',
                            style: TextStyle(color: Color(0xFF64748B)),
                          ),
                        ),
                      )
                    else
                      ..._scheduleItems.map((item) {
                        final unvisitedStr = item.daysUnvisited >= 999
                            ? 'Never delivered'
                            : '${item.daysUnvisited} days since last delivery';

                        return Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: item.priorityTier == 1
                                  ? const Color(0xFFFCA5A5)
                                  : (item.priorityTier == 2 ? const Color(0xFFFDE68A) : const Color(0xFFE2E8F0)),
                              width: item.priorityTier == 1 ? 1.5 : 1,
                            ),
                            boxShadow: const [
                              BoxShadow(color: Color(0x0A000000), blurRadius: 6, offset: Offset(0, 2)),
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
                                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                                      ),
                                    ),
                                    _priorityBadge(item.priorityTier),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    const Icon(Icons.schedule, size: 14, color: Color(0xFF64748B)),
                                    const SizedBox(width: 4),
                                    Text(unvisitedStr, style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B))),
                                    const Spacer(),
                                    if (item.totalGallons > 0)
                                      Text(
                                        '${item.activeOrders.length} Order(s) • ${item.totalGallons.toInt()} Gal',
                                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: Color(0xFF0284C7)),
                                      ),
                                  ],
                                ),
                                if (item.activeOrders.isNotEmpty) ...[
                                  const Divider(height: 16),
                                  ...item.activeOrders.map((ord) {
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 2),
                                      child: Text(
                                        '• ${_nameFor(ord['customer_id'] as String)}: ${ord['gallons_requested']} Gal',
                                        style: const TextStyle(fontSize: 12, color: Color(0xFF334155)),
                                      ),
                                    );
                                  }),
                                ],
                              ],
                            ),
                          ),
                        );
                      }),
                  ],
                ),
    );
  }
}

class _BarangayScheduleItem {
  final String barangay;
  final int priorityTier;
  final int daysUnvisited;
  final List<Map<String, dynamic>> activeOrders;
  final double totalGallons;
  final DateTime? lastServedDate;

  _BarangayScheduleItem({
    required this.barangay,
    required this.priorityTier,
    required this.daysUnvisited,
    required this.activeOrders,
    required this.totalGallons,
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
                'Predicted Demand: ${predicted!.toStringAsFixed(0)} gal (${modelVersion ?? 'LightGBM'})',
                style: const TextStyle(fontSize: 12, color: Color(0xFF0284C7), fontWeight: FontWeight.bold),
              ),
            ],
            const SizedBox(height: 10),
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: fraction,
                    minHeight: 14,
                    backgroundColor: Colors.grey.shade200,
                    color: belowMin ? Colors.orange : const Color(0xFF10B981),
                  ),
                ),
              ],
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
