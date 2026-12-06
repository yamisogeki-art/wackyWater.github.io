import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'date_range_filter_bar.dart';
import 'schema_config.dart';

/// Driver view: delivered orders waiting for payment, each with ONE button
/// ("Payment received"). There is no edit or delete anywhere; the time is stamped by the server.
class DriverCollectionsScreen extends StatefulWidget {
  const DriverCollectionsScreen({super.key});

  @override
  State<DriverCollectionsScreen> createState() => _DriverCollectionsScreenState();
}

class _DriverData {
  _DriverData(this.unpaid, this.paidToday, this.collected, this.remitted);
  final List<OrderRow> unpaid;
  final List<Map<String, dynamic>> paidToday;
  final double collected;
  final double remitted;
}

class _DriverCollectionsScreenState extends State<DriverCollectionsScreen> {
  late Future<_DriverData> _future;
  String? _busyOrderId;

  SupabaseClient get _db => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<_DriverData> _load() async {
    final uid = _db.auth.currentUser?.id;
    final since = DateTime.now().subtract(const Duration(days: 14)).toUtc().toIso8601String();

    var oq = _db.from(kOrdersTable).select('*').eq(kOrderStatusCol, kOrderDeliveredValue).gte(kOrderDeliveredAtCol, since);
    if (kOrderDriverCol.isNotEmpty && uid != null) oq = oq.eq(kOrderDriverCol, uid);
    final orders = orderRows(await oq.order(kOrderDeliveredAtCol, ascending: false));

    // RLS limits these to this driver's own rows.
    final pays = List<Map<String, dynamic>>.from(await _db
        .from('payments')
        .select('order_id, customer_name, gallons, collected_amount, collected_at')
        .order('collected_at', ascending: false));
    final remits = List<Map<String, dynamic>>.from(await _db.from('remittances').select('amount'));

    final paidIds = pays.map((p) => '${p['order_id']}').toSet();
    final now = DateTime.now();
    final paidToday = pays.where((p) {
      final t = DateTime.tryParse('${p['collected_at']}')?.toLocal();
      return t != null && t.year == now.year && t.month == now.month && t.day == now.day;
    }).toList();

    return _DriverData(
      orders.where((o) => !paidIds.contains(o.id)).toList(),
      paidToday,
      pays.fold<double>(0, (s, p) => s + toD(p['collected_amount'])),
      remits.fold<double>(0, (s, r) => s + toD(r['amount'])),
    );
  }

  void _reload() => setState(() => _future = _load());

  Future<void> _confirm(OrderRow o) async {
    final amountC = TextEditingController(text: o.amount.toStringAsFixed(2));
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Confirm payment received'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${o.customerName}\nExpected ${peso(o.amount)}  (${o.gallons.round()} gal)'),
          const SizedBox(height: 12),
          TextField(
            controller: amountC,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Amount received ₱', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          const Text('Saved with the current time. It cannot be edited or deleted.',
              style: TextStyle(fontSize: 11, color: Colors.grey)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Payment received')),
        ],
      ),
    );
    final amount = double.tryParse(amountC.text.trim());
    amountC.dispose();
    if (ok != true) return;
    if (amount == null || amount < 0) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter a valid amount.')));
      return;
    }

    setState(() => _busyOrderId = o.id);
    try {
      // Server function: checks the order is yours and delivered, stamps the time.
      await _db.rpc('record_payment', params: {'p_order_id': o.id, 'p_collected': amount});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Payment recorded.')));
      _reload();
    } on PostgrestException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e.code == '23505' ? 'This order was already paid.' : 'Could not save: ${e.message}'),
        backgroundColor: Colors.red,
      ));
      _reload();
    } finally {
      if (mounted) setState(() => _busyOrderId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Collections')),
      body: RefreshIndicator(
        onRefresh: () async {
          _reload();
          await _future;
        },
        child: FutureBuilder<_DriverData>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return ListView(children: [
                Padding(padding: const EdgeInsets.all(24), child: Text('Could not load: ${snap.error}', style: TextStyle(color: Colors.red.shade700))),
              ]);
            }
            final d = snap.data!;
            final toHandOver = d.collected - d.remitted;
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: [
                Row(children: [
                  Expanded(child: statCard('Collected (all)', peso(d.collected), 'from customers', const Color(0xFF0284C7))),
                  const SizedBox(width: 10),
                  Expanded(child: statCard('Remitted', peso(d.remitted), 'received by owner', const Color(0xFF16A34A))),
                  const SizedBox(width: 10),
                  Expanded(child: statCard('To hand over', peso(toHandOver), 'collected − remitted',
                      toHandOver > 0.005 ? const Color(0xFFF59E0B) : const Color(0xFF16A34A))),
                ]),
                const SizedBox(height: 20),
                Text('Waiting for payment (${d.unpaid.length})', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                if (d.unpaid.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Nothing waiting. All deliveries are paid.')),
                for (final o in d.unpaid)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(o.customerName, style: const TextStyle(fontWeight: FontWeight.w600)),
                            Text('${o.gallons.round()} gal · ${peso(o.amount)}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                            if (o.deliveredAt != null)
                              Text('Delivered ${DateRangeFilterBar.fmt(o.deliveredAt!)} ${hhmm(o.deliveredAt!)}',
                                  style: const TextStyle(fontSize: 11, color: Colors.grey)),
                          ]),
                        ),
                        FilledButton(
                          onPressed: _busyOrderId == null ? () => _confirm(o) : null,
                          child: _busyOrderId == o.id
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Text('Payment received'),
                        ),
                      ]),
                    ),
                  ),
                const SizedBox(height: 20),
                Text('Confirmed today (${d.paidToday.length})', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                for (final p in d.paidToday)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.check_circle, color: Colors.green),
                    title: Text('${p['customer_name'] ?? 'Customer'}'),
                    subtitle: Text(hhmm(DateTime.parse('${p['collected_at']}').toLocal())),
                    trailing: Text(peso(toD(p['collected_amount'])), style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
