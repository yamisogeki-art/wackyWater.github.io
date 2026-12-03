import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';

class DriverHistoryTab extends StatefulWidget {
  const DriverHistoryTab({super.key});

  @override
  State<DriverHistoryTab> createState() => _DriverHistoryTabState();
}

class _DriverHistoryTabState extends State<DriverHistoryTab> {
  late final Stream<List<Map<String, dynamic>>> _ordersStream;
  late final Stream<List<Map<String, dynamic>>> _transactionsStream;

  final Set<String> _collapsedMonths = {};
  final Set<String> _collapsedDays = {};

  static const _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December'
  ];

  @override
  void initState() {
    super.initState();
    final driverId = Supabase.instance.client.auth.currentUser?.id;
    if (driverId != null) {
      _ordersStream = Supabase.instance.client
          .from('delivery_requests')
          .stream(primaryKey: ['id'])
          .eq('driver_id', driverId)
          .order('requested_at', ascending: false);

      _transactionsStream = Supabase.instance.client
          .from('customer_transactions')
          .stream(primaryKey: ['id'])
          .eq('driver_id', driverId)
          .order('created_at', ascending: false);
    } else {
      _ordersStream = Stream.value([]);
      _transactionsStream = Stream.value([]);
    }
  }

  String _fmtNum(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
  String _money(num v) => '₱${v.toStringAsFixed(2)}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Delivery History'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: _ordersStream,
        builder: (context, orderSnap) {
          return StreamBuilder<List<Map<String, dynamic>>>(
            stream: _transactionsStream,
            builder: (context, txSnap) {
              if (orderSnap.connectionState == ConnectionState.waiting ||
                  txSnap.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }

              final rawOrders = (orderSnap.data ?? [])
                  .where((d) => d['status'] == 'delivered' || d['status'] == 'completed')
                  .toList();
              final rawTx = txSnap.data ?? [];

              // Merge into unified history items
              final List<Map<String, dynamic>> unified = [];

              for (final tx in rawTx) {
                final dateRaw = tx['created_at'] ?? tx['transaction_date'];
                final dt = DateTime.tryParse(dateRaw?.toString() ?? '') ?? DateTime.now();
                final gallons = (tx['gallons'] as num?)?.toDouble() ?? 0.0;
                final price = (tx['price_per_gallon'] as num?)?.toDouble() ?? 20.0;
                final fee = (tx['delivery_fee_per_gallon'] as num?)?.toDouble() ?? 5.0;
                final total = (tx['total_amount'] as num?)?.toDouble() ?? (gallons * (price + fee));
                final customerName = (tx['customer_name'] as String?) ?? 'Customer';
                final isWalkIn = tx['customer_id'] == null;
                final location = (tx['location'] as String?) ?? (tx['area'] as String?) ?? 'Tungawan';

                unified.add({
                  'dateTime': dt,
                  'customerName': customerName,
                  'quantity': gallons,
                  'totalPaid': total,
                  'location': location,
                  'customerType': isWalkIn ? 'Walk-in' : 'App Delivery',
                });
              }

              // Also add delivered orders if not already in customer_transactions
              final recordedReqIds = rawTx
                  .map((t) => t['delivery_request_id'])
                  .where((id) => id != null)
                  .toSet();

              for (final ord in rawOrders) {
                if (!recordedReqIds.contains(ord['id'])) {
                  final dateRaw = ord['delivered_at'] ?? ord['requested_at'];
                  final dt = DateTime.tryParse(dateRaw?.toString() ?? '') ?? DateTime.now();
                  final gallons = (ord['gallons_requested'] as num?)?.toDouble() ?? 1.0;
                  final total = gallons * (20.0 + 5.0);

                  unified.add({
                    'dateTime': dt,
                    'customerName': 'App Customer',
                    'quantity': gallons,
                    'totalPaid': total,
                    'location': 'Tungawan',
                    'customerType': 'App Delivery',
                  });
                }
              }

              if (unified.isEmpty) {
                return const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.history, size: 48, color: Color(0xFF94A3B8)),
                      SizedBox(height: 12),
                      Text(
                        'No delivery history found.',
                        style: TextStyle(color: Color(0xFF64748B), fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                );
              }

              // Group by Month & Day
              final Map<String, List<Map<String, dynamic>>> monthGroups = {};
              for (final item in unified) {
                final dt = item['dateTime'] as DateTime;
                final monthKey = '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
                monthGroups.putIfAbsent(monthKey, () => []).add(item);
              }

              final sortedMonthKeys = monthGroups.keys.toList()..sort((a, b) => b.compareTo(a));

              return ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: sortedMonthKeys.length,
                itemBuilder: (context, mIdx) {
                  final monthKey = sortedMonthKeys[mIdx];
                  final monthItems = monthGroups[monthKey]!;
                  final dtMonth = DateTime.tryParse('$monthKey-01') ?? DateTime.now();
                  final monthName = '${_monthNames[dtMonth.month - 1]} ${dtMonth.year}';
                  final isMonthCollapsed = _collapsedMonths.contains(monthKey);

                  final monthGal = monthItems.fold<double>(0, (s, i) => s + (i['quantity'] as double));
                  final monthCash = monthItems.fold<double>(0, (s, i) => s + (i['totalPaid'] as double));

                  // Group by Day
                  final Map<String, List<Map<String, dynamic>>> dayGroups = {};
                  for (final item in monthItems) {
                    final dt = item['dateTime'] as DateTime;
                    final dayKey = '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
                    dayGroups.putIfAbsent(dayKey, () => []).add(item);
                  }

                  final sortedDayKeys = dayGroups.keys.toList()..sort((a, b) => b.compareTo(a));

                  return Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: const Color(0xFFCBD5E1)),
                      boxShadow: const [BoxShadow(color: Color(0x0A000000), blurRadius: 6, offset: Offset(0, 2))],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Month Header with Expand/Collapse
                        InkWell(
                          borderRadius: BorderRadius.vertical(
                            top: const Radius.circular(16),
                            bottom: Radius.circular(isMonthCollapsed ? 16 : 0),
                          ),
                          onTap: () {
                            setState(() {
                              if (isMonthCollapsed) {
                                _collapsedMonths.remove(monthKey);
                              } else {
                                _collapsedMonths.add(monthKey);
                              }
                            });
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.vertical(
                                top: const Radius.circular(16),
                                bottom: Radius.circular(isMonthCollapsed ? 16 : 0),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.calendar_month, color: Colors.white, size: 22),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        monthName,
                                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${monthItems.length} Deliveries • ${_fmtNum(monthGal)} Gal • ${_money(monthCash)}',
                                        style: const TextStyle(fontSize: 11.5, color: Color(0xFF94A3B8), fontWeight: FontWeight.w600),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  isMonthCollapsed ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_up_rounded,
                                  color: Colors.white,
                                  size: 28,
                                ),
                              ],
                            ),
                          ),
                        ),

                        // Day Sections
                        if (!isMonthCollapsed)
                          ...sortedDayKeys.map((dayKey) {
                            final dayItems = dayGroups[dayKey]!;
                            final dtDay = DateTime.tryParse(dayKey) ?? DateTime.now();
                            final dayFormatted = '${_monthNames[dtDay.month - 1]} ${dtDay.day}, ${dtDay.year}';
                            final isDayCollapsed = _collapsedDays.contains(dayKey);

                            final dayGal = dayItems.fold<double>(0, (s, i) => s + (i['quantity'] as double));
                            final dayCash = dayItems.fold<double>(0, (s, i) => s + (i['totalPaid'] as double));

                            return Container(
                              decoration: const BoxDecoration(
                                border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Day Header
                                  InkWell(
                                    onTap: () {
                                      setState(() {
                                        if (isDayCollapsed) {
                                          _collapsedDays.remove(dayKey);
                                        } else {
                                          _collapsedDays.add(dayKey);
                                        }
                                      });
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                                      color: const Color(0xFFF1F5F9),
                                      child: Row(
                                        children: [
                                          const Icon(Icons.today, size: 18, color: Color(0xFF0284C7)),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              dayFormatted,
                                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: Color(0xFF0F172A)),
                                            ),
                                          ),
                                          Text(
                                            '${dayItems.length} Sales • ${_fmtNum(dayGal)} Gal • ${_money(dayCash)}',
                                            style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Color(0xFF0369A1)),
                                          ),
                                          const SizedBox(width: 6),
                                          Icon(
                                            isDayCollapsed ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_up_rounded,
                                            color: const Color(0xFF0284C7),
                                            size: 22,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),

                                  // Individual Item List
                                  if (!isDayCollapsed)
                                    ...dayItems.map((item) {
                                      final dt = item['dateTime'] as DateTime;
                                      final gal = item['quantity'] as double;
                                      final total = item['totalPaid'] as double;
                                      final cType = item['customerType'] as String;

                                      return Container(
                                        padding: const EdgeInsets.all(14),
                                        decoration: const BoxDecoration(
                                          border: Border(top: BorderSide(color: Color(0xFFF1F5F9))),
                                        ),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    item['customerName'] as String,
                                                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: Color(0xFF0F172A)),
                                                  ),
                                                ),
                                                Text(
                                                  _money(total),
                                                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: Color(0xFF15803D)),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 4),
                                            Row(
                                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                              children: [
                                                Text(
                                                  '${_fmtNum(gal)} Gallons • ${item['location']}',
                                                  style: const TextStyle(fontSize: 12.5, color: Color(0xFF475569), fontWeight: FontWeight.w500),
                                                ),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: cType == 'Walk-in' ? const Color(0xFFFEF3C7) : const Color(0xFFE0F2FE),
                                                    borderRadius: BorderRadius.circular(4),
                                                  ),
                                                  child: Text(
                                                    cType,
                                                    style: TextStyle(
                                                      fontSize: 10,
                                                      fontWeight: FontWeight.bold,
                                                      color: cType == 'Walk-in' ? const Color(0xFFB45309) : const Color(0xFF0369A1),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              'Completed at ${formatTime12(dt)}',
                                              style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
                                            ),
                                          ],
                                        ),
                                      );
                                    }),
                                ],
                              ),
                            );
                          }),
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}
