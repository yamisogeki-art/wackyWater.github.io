import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../utils/validators.dart';
import '../../widgets/watery_button.dart';
import '../payments/barangay_filter.dart';
import '../payments/date_range_filter_bar.dart';
import '../payments/walk_in_screen.dart';

/// Driver's own sales. Every delivery is recorded by the server when the
/// driver completes it (complete_delivery), at the price the customer was
/// charged, so drivers do not type or edit amounts here. At the end of the
/// day the driver submits the day's records; submitted records are locked.
/// Walk-in / on-road sales are recorded in the Walk-in screen.
class DriverTransactionRecordsTab extends StatefulWidget {
  const DriverTransactionRecordsTab({super.key});

  @override
  State<DriverTransactionRecordsTab> createState() => _DriverTransactionRecordsTabState();
}

class _DriverTransactionRecordsTabState extends State<DriverTransactionRecordsTab> {
  late Stream<List<Map<String, dynamic>>> _stream;
  DateTimeRange? _range; // null = all dates
  String? _brgy; // barangay key, null = all
  bool _submitting = false;
  final Set<String> _collapsedDays = {};

  @override
  void initState() {
    super.initState();
    final id = Supabase.instance.client.auth.currentUser?.id;
    _stream = id == null
        ? Stream.value(<Map<String, dynamic>>[])
        : Supabase.instance.client
            .from('customer_transactions')
            .stream(primaryKey: ['id'])
            .eq('driver_id', id)
            .order('created_at', ascending: false)
            .limit(500);
  }

  DateTime _dateOf(Map<String, dynamic> t) =>
      parseLocal(t['created_at']) ?? parseLocal(t['transaction_date']) ?? DateTime.now();

  double _total(Map<String, dynamic> t) => (t['total_amount'] as num?)?.toDouble() ?? 0;
  double _paid(Map<String, dynamic> t) => (t['amount_paid'] as num?)?.toDouble() ?? 0;
  double _gal(Map<String, dynamic> t) => (t['gallons'] as num?)?.toDouble() ?? 0;

  Future<void> _submitToday(List<Map<String, dynamic>> pending, double gal, double cash) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Submit today's records", style: TextStyle(fontWeight: FontWeight.bold)),
        content: Text(
          '${pending.length} sales · ${fmtNum(gal)} gal · ${money(cash)} collected\n\n'
          'After submitting, these records are locked. Contact the admin to correct a mistake.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Submit')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _submitting = true);
    try {
      final n = await Supabase.instance.client.rpc('submit_today_batch');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(backgroundColor: const Color(0xFF10B981), content: Text('$n record(s) submitted.')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not submit: ${friendlyError(e)}')));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _stat(String title, String value, Color color) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.2)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
            const SizedBox(height: 4),
            Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: color)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Sales records'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: 'Walk-in / on-road sale',
            icon: const Icon(Icons.storefront_outlined),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const WalkInScreen())),
          ),
        ],
      ),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: _stream,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(child: Text('Could not load sales: ${friendlyError(snap.error)}'));
          }
          final rows = snap.data ?? [];
          final today = todayLocal();
          final todayRows = rows.where((t) {
            final d = _dateOf(t);
            return DateTime(d.year, d.month, d.day) == today;
          }).toList();
          final pending = todayRows.where((t) => t['batch_status'] != 'submitted').toList();
          final todayGal = todayRows.fold<double>(0, (s, t) => s + _gal(t));
          final todayCash = todayRows.fold<double>(0, (s, t) => s + _paid(t));
          final todayUnpaid = todayRows.fold<double>(0, (s, t) => s + (_total(t) - _paid(t)).clamp(0, double.infinity).toDouble());

          final byDay = <String, List<Map<String, dynamic>>>{};
          for (final t in rows) {
            if (!DateRangeFilterBar.contains(_range, _dateOf(t))) continue;
            if (!matchesBarangay(_brgy, (t['area'] ?? t['location']) as String?)) continue;
            byDay.putIfAbsent(isoDate(_dateOf(t)), () => []).add(t);
          }
          final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));

          return Column(
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                color: Colors.white,
                child: Column(children: [
                  Row(children: [
                    _stat('Today: gallons', fmtNum(todayGal), const Color(0xFF0284C7)),
                    const SizedBox(width: 8),
                    _stat('Today: cash', money(todayCash), const Color(0xFF16A34A)),
                    const SizedBox(width: 8),
                    _stat('Today: unpaid', money(todayUnpaid), const Color(0xFFD97706)),
                  ]),
                  const SizedBox(height: 12),
                  WateryButton(
                    label: _submitting
                        ? 'SUBMITTING...'
                        : (pending.isEmpty ? 'Nothing to submit today' : "Submit today's records (${pending.length})"),
                    icon: Icons.send_rounded,
                    startColor: const Color(0xFF16A34A),
                    endColor: const Color(0xFF15803D),
                    onPressed: (_submitting || pending.isEmpty) ? null : () => _submitToday(pending, todayGal, todayCash),
                  ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Column(children: [
                  DateRangeFilterBar(
                    range: _range,
                    onChanged: (r) => setState(() {
                      _range = r;
                      if (r != null) _collapsedDays.remove(isoDate(r.start)); // open the picked day
                    }),
                  ),
                  const SizedBox(height: 8),
                  BarangayFilter(
                    areas: rows.map((t) => (t['area'] ?? t['location']) as String?),
                    value: _brgy,
                    onChanged: (v) => setState(() => _brgy = v),
                  ),
                ]),
              ),
              Expanded(
                child: rows.isEmpty
                    ? const Center(child: Text('No sales recorded yet. Completed deliveries appear here.'))
                    : days.isEmpty
                    ? const Center(child: Text('No sales match these filters.'))
                    : ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          for (final day in days) _dayCard(day, byDay[day]!, day == isoDate(today)),
                        ],
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _dayCard(String day, List<Map<String, dynamic>> items, bool isToday) {
    final collapsed = _collapsedDays.contains(day);
    final dt = DateTime.parse(day);
    final gal = items.fold<double>(0, (s, t) => s + _gal(t));
    final cash = items.fold<double>(0, (s, t) => s + _paid(t));
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFCBD5E1)),
      ),
      child: Column(children: [
        ListTile(
          title: Text(isToday ? 'Today (${formatLongDate(dt)})' : formatLongDate(dt),
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
          subtitle: Text('${items.length} sales · ${fmtNum(gal)} gal · ${money(cash)} collected'),
          trailing: Icon(collapsed ? Icons.expand_more : Icons.expand_less),
          onTap: () => setState(() => collapsed ? _collapsedDays.remove(day) : _collapsedDays.add(day)),
        ),
        if (!collapsed)
          for (final t in items) _saleTile(t),
      ]),
    );
  }

  Widget _saleTile(Map<String, dynamic> t) {
    final total = _total(t);
    final paid = _paid(t);
    final unpaid = paid + 0.005 < total;
    final submitted = t['batch_status'] == 'submitted';
    final walkIn = t['source_type'] == 'walk_in';
    return ListTile(
      dense: true,
      leading: Icon(walkIn ? Icons.storefront : Icons.local_shipping, color: const Color(0xFF0284C7)),
      title: Text('${t['customer_name'] ?? 'Customer'} • ${fmtNum(_gal(t))} gal',
          style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text([
        '${t['area'] ?? t['location'] ?? ''}',
        formatTime12(_dateOf(t)),
        if (submitted) 'submitted',
      ].where((x) => x.isNotEmpty).join(' • ')),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(money(total), style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF15803D))),
          if (unpaid) Text('unpaid', style: TextStyle(fontSize: 10.5, color: Colors.orange.shade800)),
        ],
      ),
    );
  }
}
