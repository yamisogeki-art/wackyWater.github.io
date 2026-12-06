import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../payments/barangay_filter.dart';
import '../payments/date_range_filter_bar.dart';

class DriverHistoryTab extends StatefulWidget {
  const DriverHistoryTab({super.key});

  @override
  State<DriverHistoryTab> createState() => _DriverHistoryTabState();
}

class _DriverHistoryTabState extends State<DriverHistoryTab> {
  late final Stream<List> _ordersStream;
  DateTimeRange? _range; // null = all dates
  String? _brgy; // barangay key, null = all
  late final Stream<List> _transactionsStream;

  final Set<String> _collapsedMonths = {};
  final Set<String> _collapsedDays = {};

  static const _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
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

  String _monthKey(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}';
  }

  String _dayKey(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  String _monthLabel(String key) {
    final parts = key.split('-');
    if (parts.length != 2) return key;
    final year = int.tryParse(parts[0]) ?? DateTime.now().year;
    final month = int.tryParse(parts[1]) ?? 1;
    final mName = (month >= 1 && month <= 12) ? _monthNames[month - 1] : parts[1];
    return '$mName $year';
  }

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
      body: StreamBuilder<List>(
      stream: _ordersStream,
      builder: (context, orderSnap) {
        return StreamBuilder<List>(
        stream: _transactionsStream,
        builder: (context, txSnap) {
          if (orderSnap.connectionState == ConnectionState.waiting ||
              txSnap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final rawOrders = (orderSnap.data ?? []).where((d) => d['status'] == 'delivered').toList();
          final rawTx = txSnap.data ?? [];

          final List unified = [];

          // Sales recorded by the server when a delivery was completed.
          for (final tx in rawTx) {
            final dateRaw = tx['created_at'] ?? tx['transaction_date'];
            final dt = (DateTime.tryParse(dateRaw?.toString() ?? '') ?? DateTime.now()).toLocal();
            unified.add({
              'dateTime': dt,
              'customerName': (tx['customer_name'] as String?) ?? 'Customer',
              'quantity': (tx['gallons'] as num?)?.toDouble() ?? 0.0,
              'totalPaid': (tx['total_amount'] as num?)?.toDouble(),
              'location': (tx['area'] as String?) ?? (tx['location'] as String?) ?? '',
              'customerType': tx['source_type'] == 'walk_in' ? 'Walk-in' : 'App Delivery',
            });
          }

          // Delivered orders without a sale row (older data): show the order's own total.
          final recordedReqIds = rawTx.map((t) => t['delivery_request_id']).where((id) => id != null).toSet();
          for (final ord in rawOrders) {
            if (recordedReqIds.contains(ord['id'])) continue;
            final dateRaw = ord['delivered_at'] ?? ord['requested_at'];
            final dt = (DateTime.tryParse(dateRaw?.toString() ?? '') ?? DateTime.now()).toLocal();
            unified.add({
              'dateTime': dt,
              'customerName': (ord['customer_name'] as String?) ?? 'Customer',
              'quantity': (ord['gallons_requested'] as num?)?.toDouble() ?? 0.0,
              'totalPaid': (ord['total_amount'] as num?)?.toDouble(),
              'location': (ord['area'] as String?) ?? '',
              'customerType': 'App Delivery',
            });
          }

          unified.sort((a, b) => (b['dateTime'] as DateTime).compareTo(a['dateTime'] as DateTime));
          final hadAny = unified.isNotEmpty;
          final allAreas = unified.map((i) => i['location'] as String?).toList();
          unified.retainWhere((i) =>
              DateRangeFilterBar.contains(_range, i['dateTime'] as DateTime) &&
              matchesBarangay(_brgy, i['location'] as String?));

          if (!hadAny) {
          return const Center(
          child: Text(
          'No completed deliveries yet.',
          style: TextStyle(color: Color(0xFF64748B), fontSize: 14, fontWeight: FontWeight.w600),
          ),
          );
          }

          final Map<String, Map<String, List>> grouped = {};
          for (final item in unified) {
          final dt = item['dateTime'] as DateTime;
          final mKey = _monthKey(dt);
          final dKey = _dayKey(dt);
          grouped.putIfAbsent(mKey, () => {});
          grouped[mKey]!.putIfAbsent(dKey, () => []).add(item);
          }

          final monthKeys = grouped.keys.toList()..sort((a, b) => b.compareTo(a));

          return Column(children: [
  Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
    child: Column(children: [
      DateRangeFilterBar(range: _range, onChanged: (r) => setState(() => _range = r)),
      const SizedBox(height: 8),
      BarangayFilter(areas: allAreas, value: _brgy, onChanged: (v) => setState(() => _brgy = v)),
    ]),
  ),
  Expanded(child: unified.isEmpty ? const Center(child: Text('No deliveries match these filters.')) : ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: monthKeys.length,
          itemBuilder: (context, mIndex) {
          final mKey = monthKeys[mIndex];
          final daysMap = grouped[mKey]!;
          final dayKeys = daysMap.keys.toList()..sort((a, b) => b.compareTo(a));
          final isMonthCollapsed = _collapsedMonths.contains(mKey);

          return Container(
          margin: const EdgeInsets.only(bottom: 14),
          decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
          child: Column(
          children: [
          ListTile(
          title: Text(
          _monthLabel(mKey),
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
          ),
          trailing: TextButton.icon(
          onPressed: () {
          setState(() {
          if (isMonthCollapsed) {
          _collapsedMonths.remove(mKey);
          } else {
          _collapsedMonths.add(mKey);
          }
          });
          },
          icon: Icon(isMonthCollapsed ? Icons.expand_more : Icons.expand_less),
          label: Text(isMonthCollapsed ? 'Expand' : 'Collapse'),
          ),
          ),
          if (!isMonthCollapsed)
          ...dayKeys.map((dKey) {
          final dayItems = daysMap[dKey]!;
          final isDayCollapsed = _collapsedDays.contains(dKey);
          final sampleDt = dayItems.first['dateTime'] as DateTime;

          return Container(
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: Column(
          children: [
          ListTile(
          dense: true,
          title: Text(
          formatLongDate(sampleDt),
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
          ),
          trailing: TextButton(
          onPressed: () {
          setState(() {
          if (isDayCollapsed) {
          _collapsedDays.remove(dKey);
          } else {
          _collapsedDays.add(dKey);
          }
          });
          },
          child: Text(isDayCollapsed ? 'Expand' : 'Collapse'),
          ),
          ),
          if (!isDayCollapsed)
          ...dayItems.map((item) {
          final dt = item['dateTime'] as DateTime;
          final qty = item['quantity'] as num;
          final totalPaid = item['totalPaid'] as num?;

          return Container(
          margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFCBD5E1)),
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
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
          overflow: TextOverflow.ellipsis,
          ),
          ),
          Text(
          totalPaid == null ? '—' : _money(totalPaid),
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15.5),
          ),
          ],
          ),
          const SizedBox(height: 4),
          Text(
          [ '${_fmtNum(qty)} Gallons', '${item['customerType']}', '${item['location']}' ].where((x) => x.isNotEmpty).join(' • '),
          style: const TextStyle(fontSize: 13, color: Color(0xFF334155)),
          ),
          const SizedBox(height: 4),
          Text(
          '${formatLongDate(dt)} - ${formatTime12(dt)}',
          style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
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
          )),
]);
        },
        );
      },
      ),
    );
  }
}