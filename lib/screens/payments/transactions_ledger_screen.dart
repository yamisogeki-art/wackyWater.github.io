import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'date_range_filter_bar.dart';
import 'schema_config.dart';

/// Cash ledger: walk-in sales + confirmed delivery payments (view
/// `transactions_ledger`). Opens on TODAY; use the filter for earlier days.
class TransactionsLedgerScreen extends StatefulWidget {
  const TransactionsLedgerScreen({super.key});

  @override
  State<TransactionsLedgerScreen> createState() => _TransactionsLedgerScreenState();
}

class _TransactionsLedgerScreenState extends State<TransactionsLedgerScreen> {
  DateTimeRange? _range = DateRangeFilterBar.lastDays(1);
  late Future<List<Map<String, dynamic>>> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    var q = Supabase.instance.client.from('transactions_ledger').select('*');
    if (_range != null) {
      q = q.gte('occurred_at', rangeStartUtc(_range!)).lt('occurred_at', rangeEndExclusiveUtc(_range!));
    }
    final rows = await q.order('occurred_at', ascending: false).limit(500);
    return List<Map<String, dynamic>>.from(rows);
  }

  void _reload() => setState(() => _future = _load());

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Transactions Ledger')),
      body: RefreshIndicator(
        onRefresh: () async {
          _reload();
          await _future;
        },
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _future,
          builder: (context, snap) {
            final header = Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: DateRangeFilterBar(
                range: _range,
                onChanged: (r) {
                  _range = r;
                  _reload();
                },
              ),
            );
            if (snap.connectionState == ConnectionState.waiting) {
              return ListView(children: [header, const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))]);
            }
            if (snap.hasError) {
              return ListView(children: [
                header,
                Padding(padding: const EdgeInsets.all(16), child: Text('Could not load: ${snap.error}', style: TextStyle(color: Colors.red.shade700))),
              ]);
            }
            final rows = snap.data ?? [];
            final gallons = rows.fold<double>(0, (s, r) => s + toD(r['gallons']));
            final collected = rows.fold<double>(0, (s, r) => s + toD(r['collected_amount']));
            final label = _range == null
                ? 'All dates'
                : (_range!.start == _range!.end
                    ? DateRangeFilterBar.fmt(_range!.start)
                    : '${DateRangeFilterBar.fmt(_range!.start)} – ${DateRangeFilterBar.fmt(_range!.end)}');

            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                header,
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Row(children: [
                    Expanded(child: statCard('Transactions', '${rows.length}', label, const Color(0xFF0284C7))),
                    const SizedBox(width: 10),
                    Expanded(child: statCard('Gallons', '${gallons.round()}', 'sold / delivered', const Color(0xFF16A34A))),
                    const SizedBox(width: 10),
                    Expanded(child: statCard('Collected', peso(collected), 'cash in', const Color(0xFFF59E0B))),
                  ]),
                ),
                if (rows.isEmpty)
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No transactions for this period.'))),
                for (final r in rows) _tile(r),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _tile(Map<String, dynamic> r) {
    final isWalkIn = r['txn_type'] == 'walk_in';
    final t = DateTime.tryParse('${r['occurred_at']}')?.toLocal();
    final shortfall = toD(r['expected_amount']) - toD(r['collected_amount']);
    return ListTile(
      dense: true,
      leading: CircleAvatar(
        radius: 16,
        backgroundColor: isWalkIn ? const Color(0xFFFEF3C7) : const Color(0xFFE0F2FE),
        child: Icon(isWalkIn ? Icons.storefront : Icons.local_shipping, size: 16,
            color: isWalkIn ? const Color(0xFFB45309) : const Color(0xFF026AA7)),
      ),
      title: Text('${r['customer_name'] ?? 'Customer'}'),
      subtitle: Text([
        isWalkIn ? 'Walk-in' : 'Delivery',
        if (t != null) '${DateRangeFilterBar.fmt(t)} ${hhmm(t)}',
        if (r['gallons'] != null) '${toD(r['gallons']).round()} gal',
      ].join(' · ')),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(peso(toD(r['collected_amount'])), style: const TextStyle(fontWeight: FontWeight.bold)),
          if (shortfall > 0.005)
            Text('short ${peso(shortfall)}', style: TextStyle(fontSize: 10, color: Colors.orange.shade800)),
        ],
      ),
    );
  }
}
