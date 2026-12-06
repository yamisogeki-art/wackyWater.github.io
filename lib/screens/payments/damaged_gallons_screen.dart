import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'date_range_filter_bar.dart';
import 'schema_config.dart';

/// Record damaged / defective gallons against a specific customer account, and review them by
/// date and by customer.
class DamagedGallonsScreen extends StatefulWidget {
  const DamagedGallonsScreen({super.key});

  @override
  State<DamagedGallonsScreen> createState() => _DamagedGallonsScreenState();
}

class _DamagedGallonsScreenState extends State<DamagedGallonsScreen> {
  static const _reasons = ['Cracked', 'Leaking', 'Broken cap / seal', 'Dirty / contaminated', 'Lost / not returned', 'Other'];

  final _qty = TextEditingController(text: '1');
  final _note = TextEditingController();
  String _reason = _reasons.first;
  Map<String, dynamic>? _customer;
  bool _saving = false;
  Key _pickerKey = UniqueKey();

  DateTimeRange? _range = DateRangeFilterBar.lastDays(30);
  late Future<List<Map<String, dynamic>>> _future;
  late Future<List<Map<String, dynamic>>> _customers;

  SupabaseClient get _db => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _future = _load();
    _customers = _loadCustomers();
  }

  @override
  void dispose() {
    _qty.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _loadCustomers() async {
    final rows = await _db
        .from(kCustomersTable)
        .select('id, $kCustomerNameCol')
        .eq(kCustomerRoleCol, kCustomerRoleValue)
        .order(kCustomerNameCol);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> _load() async {
    var q = _db.from('damaged_gallons').select('*');
    if (_range != null) {
      q = q.gte('reported_at', rangeStartUtc(_range!)).lt('reported_at', rangeEndExclusiveUtc(_range!));
    }
    final rows = await q.order('reported_at', ascending: false).limit(500);
    return List<Map<String, dynamic>>.from(rows);
  }

  void _reload() => setState(() => _future = _load());

  Future<void> _save() async {
    final qty = int.tryParse(_qty.text.trim());
    if (_customer == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Choose the customer first.')));
      return;
    }
    if (qty == null || qty <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter how many gallons.')));
      return;
    }
    setState(() => _saving = true);
    try {
      await _db.from('damaged_gallons').insert({
        'customer_id': _customer!['id'],
        'customer_name': _customer![kCustomerNameCol],
        'quantity': qty,
        'reason': _reason,
        'note': _note.text.trim().isEmpty ? null : _note.text.trim(),
      });
      if (!mounted) return;
      setState(() {
        _customer = null;
        _pickerKey = UniqueKey(); // clears the customer box
        _qty.text = '1';
        _note.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Damaged gallons recorded.')));
      _reload();
    } on PostgrestException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: ${e.message}'), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Damaged gallons')),
      body: RefreshIndicator(
        onRefresh: () async {
          _reload();
          await _future;
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            FutureBuilder<List<Map<String, dynamic>>>(
              future: _customers,
              builder: (context, snap) {
                final list = snap.data ?? [];
                return Autocomplete<Map<String, dynamic>>(
                  key: _pickerKey,
                  displayStringForOption: (o) => '${o[kCustomerNameCol] ?? ''}',
                  optionsBuilder: (v) {
                    final t = v.text.trim().toLowerCase();
                    if (t.isEmpty) return const Iterable<Map<String, dynamic>>.empty();
                    return list.where((c) => '${c[kCustomerNameCol]}'.toLowerCase().contains(t)).take(8);
                  },
                  onSelected: (o) => _customer = o,
                  fieldViewBuilder: (context, ctrl, focus, _) => TextField(
                    controller: ctrl,
                    focusNode: focus,
                    onChanged: (_) => _customer = null, // must pick from the list
                    decoration: InputDecoration(
                      labelText: 'Customer (responsible for the damage)',
                      border: const OutlineInputBorder(),
                      helperText: snap.hasError ? 'Could not load customers: ${snap.error}' : 'Start typing, then pick from the list',
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _qty,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Gallons', border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<String>(
                  initialValue: _reason,
                  decoration: const InputDecoration(labelText: 'Problem', border: OutlineInputBorder()),
                  items: [for (final r in _reasons) DropdownMenuItem(value: r, child: Text(r))],
                  onChanged: (v) => setState(() => _reason = v ?? _reason),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            TextField(controller: _note, decoration: const InputDecoration(labelText: 'Note (optional)', border: OutlineInputBorder())),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.report_problem_outlined),
              label: const Text('Record damaged gallons'),
            ),
            const SizedBox(height: 24),
            const Text('Records', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            DateRangeFilterBar(
              range: _range,
              onChanged: (r) {
                _range = r;
                _reload();
              },
            ),
            const SizedBox(height: 8),
            FutureBuilder<List<Map<String, dynamic>>>(
              future: _future,
              builder: (context, snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
                }
                if (snap.hasError) {
                  return Text('Could not load: ${snap.error}', style: TextStyle(color: Colors.red.shade700));
                }
                final rows = snap.data ?? [];
                if (rows.isEmpty) return const Padding(padding: EdgeInsets.all(16), child: Text('No damaged gallons in this period.'));

                final perCustomer = <String, int>{};
                for (final r in rows) {
                  final n = '${r['customer_name'] ?? 'Unknown'}';
                  perCustomer[n] = (perCustomer[n] ?? 0) + ((r['quantity'] as num?)?.toInt() ?? 0);
                }
                final ranked = perCustomer.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
                final total = ranked.fold<int>(0, (s, e) => s + e.value);

                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('$total damaged gallons · ${ranked.length} customers', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    for (final e in ranked.take(8)) Chip(label: Text('${e.key}: ${e.value}')),
                  ]),
                  Card(
                    child: ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: rows.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final r = rows[i];
                        final t = DateTime.tryParse('${r['reported_at']}')?.toLocal();
                        return ListTile(
                          dense: true,
                          title: Text('${r['customer_name'] ?? 'Unknown'}'),
                          subtitle: Text([
                            '${r['reason']}',
                            if (t != null) '${DateRangeFilterBar.fmt(t)} ${hhmm(t)}',
                            if ((r['note'] ?? '').toString().isNotEmpty) '${r['note']}',
                          ].join(' · ')),
                          trailing: Text('${r['quantity']} gal', style: const TextStyle(fontWeight: FontWeight.bold)),
                        );
                      },
                    ),
                  ),
                ]);
              },
            ),
          ],
        ),
      ),
    );
  }
}
