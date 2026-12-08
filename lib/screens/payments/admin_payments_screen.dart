import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'date_range_filter_bar.dart';
import 'scan_remittance_screen.dart';
import 'schema_config.dart';

/// Owner dashboard: Expected vs Collected vs Remitted, who has paid, and what each driver
/// still has to hand over. Payments are recorded by the drivers; remittances are recorded only
/// by scanning the driver's QR (no manual Receive button). Nothing can be edited or deleted.
class AdminPaymentsScreen extends StatefulWidget {
  const AdminPaymentsScreen({super.key});

  @override
  State<AdminPaymentsScreen> createState() => _AdminPaymentsScreenState();
}

class _Bal {
  _Bal(this.name);
  String name;
  double collected = 0;
  double remitted = 0;
  double get outstanding => collected - remitted;
}

class _AdminData {
  _AdminData(this.orders, this.paidAt, this.collectedInRange, this.remittedInRange, this.balances);
  final List<OrderRow> orders;
  final Map<String, DateTime> paidAt; // order_id -> time the driver confirmed payment
  final double collectedInRange;
  final double remittedInRange;
  final Map<String, _Bal> balances; // driver_id -> totals (all time)
}

class _AdminPaymentsScreenState extends State<AdminPaymentsScreen> {
  DateTimeRange? _range = DateRangeFilterBar.lastDays(1);
  String _filter = 'all'; // all | paid | unpaid
  late Future<_AdminData> _future;

  SupabaseClient get _db => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  bool _inRange(DateTime t) {
    if (_range == null) return true;
    final end = DateTime(_range!.end.year, _range!.end.month, _range!.end.day + 1);
    return !t.isBefore(_range!.start) && t.isBefore(end);
  }

  Future<_AdminData> _load() async {
    var oq = _db.from(kOrdersTable).select('*').eq(kOrderStatusCol, kOrderDeliveredValue);
    if (_range != null) {
      oq = oq.gte(kOrderDeliveredAtCol, rangeStartUtc(_range!)).lt(kOrderDeliveredAtCol, rangeEndExclusiveUtc(_range!));
    }
    final orders = orderRows(await oq.order(kOrderDeliveredAtCol, ascending: false));

    final pays = List<Map<String, dynamic>>.from(
        await _db.from('payments').select('order_id, driver_id, driver_name, collected_amount, collected_at'));
    final remits = List<Map<String, dynamic>>.from(
        await _db.from('remittances').select('driver_id, driver_name, amount, remitted_at'));

    final paidAt = <String, DateTime>{};
    final balances = <String, _Bal>{};
    double collectedInRange = 0, remittedInRange = 0;

    for (final p in pays) {
      final t = DateTime.parse('${p['collected_at']}').toLocal();
      final amt = toD(p['collected_amount']);
      paidAt['${p['order_id']}'] = t;
      final b = balances.putIfAbsent('${p['driver_id']}', () => _Bal('${p['driver_name'] ?? 'Driver'}'));
      b.collected += amt;
      if (_inRange(t)) collectedInRange += amt;
    }
    for (final r in remits) {
      final t = DateTime.parse('${r['remitted_at']}').toLocal();
      final amt = toD(r['amount']);
      final b = balances.putIfAbsent('${r['driver_id']}', () => _Bal('${r['driver_name'] ?? 'Driver'}'));
      b.remitted += amt;
      if (_inRange(t)) remittedInRange += amt;
    }
    return _AdminData(orders, paidAt, collectedInRange, remittedInRange, balances);
  }

  void _reload() => setState(() => _future = _load());

  Future<void> _scan() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const ScanRemittanceScreen()));
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Payments'),
        actions: [IconButton(tooltip: 'Scan remittance QR', icon: const Icon(Icons.qr_code_scanner), onPressed: _scan)],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          _reload();
          await _future;
        },
        child: FutureBuilder<_AdminData>(
          future: _future,
          builder: (context, snap) {
            final filterBar = Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: DateRangeFilterBar(
                range: _range,
                onChanged: (r) {
                  _range = r;
                  _reload();
                },
              ),
            );
            if (snap.connectionState == ConnectionState.waiting) {
              return ListView(children: [filterBar, const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))]);
            }
            if (snap.hasError) {
              return ListView(children: [
                filterBar,
                Padding(padding: const EdgeInsets.all(16), child: Text('Could not load: ${snap.error}', style: TextStyle(color: Colors.red.shade700))),
              ]);
            }
            final d = snap.data!;
            final expected = d.orders.fold<double>(0, (s, o) => s + o.amount);
            final shown = d.orders.where((o) {
              final paid = d.paidAt.containsKey(o.id);
              return _filter == 'all' || (_filter == 'paid' ? paid : !paid);
            }).toList();
            final unpaidCount = d.orders.where((o) => !d.paidAt.containsKey(o.id)).length;
            final unremitted = d.balances.values.fold<double>(0, (s, b) => s + b.outstanding);

            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                filterBar,
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(children: [
                    Row(children: [
                      Expanded(child: statCard('Expected', peso(expected), '${d.orders.length} delivered orders', const Color(0xFF0284C7))),
                      const SizedBox(width: 10),
                      Expanded(child: statCard('Collected', peso(d.collectedInRange), 'by drivers', const Color(0xFFF59E0B))),
                    ]),
                    const SizedBox(height: 10),
                    Row(children: [
                      Expanded(child: statCard('Remitted', peso(d.remittedInRange), 'received by owner', const Color(0xFF16A34A))),
                      const SizedBox(width: 10),
                      Expanded(child: statCard('Not yet remitted', peso(unremitted), 'all time, all drivers',
                          unremitted > 0.005 ? Colors.redAccent : const Color(0xFF16A34A))),
                    ]),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: _scan,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Receive cash: scan driver QR'),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 6, 16, 0),
                  child: Text(
                    "Cash is received only by scanning the QR on the driver's Remit cash screen. "
                    'Scanning records it right away.',
                    style: TextStyle(fontSize: 11.5, color: Colors.grey),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 20, 16, 4),
                  child: Text('Driver balances (delivery cash)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                ),
                if (d.balances.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No payments recorded yet.')),
                for (final e in d.balances.entries)
                  ListTile(
                    title: Text(e.value.name),
                    subtitle: Text('Collected ${peso(e.value.collected)} · Remitted ${peso(e.value.remitted)}'),
                    trailing: e.value.outstanding > 0.005
                        ? Text('owes ${peso(e.value.outstanding)}',
                            style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold))
                        : const Icon(Icons.check_circle, color: Colors.green),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                  child: Row(children: [
                    Expanded(child: Text('Customer payments ($unpaidCount unpaid)', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'all', label: Text('All')),
                      ButtonSegment(value: 'paid', label: Text('Paid')),
                      ButtonSegment(value: 'unpaid', label: Text('Unpaid')),
                    ],
                    selected: {_filter},
                    onSelectionChanged: (s) => setState(() => _filter = s.first),
                  ),
                ),
                if (shown.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No orders for this filter.'))),
                for (final o in shown) _orderTile(o, d.paidAt[o.id]),
                const SizedBox(height: 24),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _orderTile(OrderRow o, DateTime? paidAt) {
    final paid = paidAt != null;
    return ListTile(
      dense: true,
      leading: Icon(paid ? Icons.check_circle : Icons.hourglass_bottom, color: paid ? Colors.green : Colors.orange),
      title: Text(o.customerName),
      subtitle: Text(paid
          ? 'Paid ${DateRangeFilterBar.fmt(paidAt)} ${hhmm(paidAt)}'
          : 'Unpaid · delivered ${o.deliveredAt == null ? '' : DateRangeFilterBar.fmt(o.deliveredAt!)}'),
      trailing: Text(peso(o.amount), style: const TextStyle(fontWeight: FontWeight.bold)),
    );
  }
}
