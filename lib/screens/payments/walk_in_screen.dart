import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/service_areas.dart';
import '../../services/delivery_fee_service.dart';
import '../../utils/validators.dart';
import 'date_range_filter_bar.dart';

const String kWalkInTable = 'walk_in_sales';

/// Record a walk-in sale (customer buys at the station, or from the driver on the
/// road, no app order) and see recent ones. These count in the daily sales the
/// forecast learns from. No delivery fee is added.
class WalkInScreen extends StatefulWidget {
  const WalkInScreen({super.key});

  @override
  State<WalkInScreen> createState() => _WalkInScreenState();
}

class _WalkInScreenState extends State<WalkInScreen> {
  final _name = TextEditingController();
  final _gallons = TextEditingController();
  final _amount = TextEditingController();
  DateTime _soldAt = DateTime.now();
  String _area = kStationArea;
  bool _saving = false;
  DateTimeRange? _range = DateRangeFilterBar.lastDays(1); // default: today
  late Future<List<Map<String, dynamic>>> _future;

  SupabaseClient get _db => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _future = _load();
    DeliveryFeeService.fetchRates().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _gallons.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    var q = _db.from(kWalkInTable).select('id, customer_name, gallons, amount, sold_at');
    if (_range != null) {
      q = q.gte('sold_at', rangeStartUtc(_range!)).lt('sold_at', rangeEndExclusiveUtc(_range!));
    }
    final rows = await q.order('sold_at', ascending: false).limit(200);
    return List<Map<String, dynamic>>.from(rows);
  }

  void _reload() => setState(() => _future = _load());

  Future<void> _pickDateTime() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _soldAt,
      // Older sales can only be entered by the admin (checked by the server).
      firstDate: DateTime.now().subtract(const Duration(days: 2)),
      lastDate: DateTime.now(),
    );
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_soldAt));
    if (t == null) return;
    setState(() => _soldAt = DateTime(d.year, d.month, d.day, t.hour, t.minute));
  }

  Future<void> _save() async {
    final gallons = double.tryParse(_gallons.text.trim());
    if (gallons == null || gallons <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter the gallons sold.')));
      return;
    }
    setState(() => _saving = true);
    try {
      await _db.from(kWalkInTable).insert({
        'customer_name': _name.text.trim().isEmpty ? null : _name.text.trim(),
        'gallons': gallons,
        'amount': double.tryParse(_amount.text.trim()),
        'sold_at': _soldAt.toUtc().toIso8601String(),
        'area': _area,
      });
      if (!mounted) return;
      _name.clear();
      _gallons.clear();
      _amount.clear();
      setState(() => _soldAt = DateTime.now());
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Walk-in sale saved.')));
      _reload();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save failed: ${friendlyError(e)}'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Walk-in sale')),
      body: RefreshIndicator(
        onRefresh: () async {
          _reload();
          await _future;
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Customer name (optional)', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _gallons,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Gallons', border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _amount,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Amount ₱ (optional)',
                      helperText: 'Blank = ₱${DeliveryFeeService.currentRates.pricePerGallon.toStringAsFixed(0)}/gal',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _area,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Where was it sold?', border: OutlineInputBorder()),
              items: [for (final a in serviceableAreas) DropdownMenuItem(value: a, child: Text(a, overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setState(() => _area = v ?? _area),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _pickDateTime,
              icon: const Icon(Icons.schedule),
              label: Text('${DateRangeFilterBar.fmt(_soldAt)}  '
                  '${_soldAt.hour.toString().padLeft(2, '0')}:${_soldAt.minute.toString().padLeft(2, '0')}'),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.check),
              label: const Text('Save walk-in sale'),
            ),
            const SizedBox(height: 24),
            const Text('Walk-in records', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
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
                final total = rows.fold<double>(0, (s, r) => s + ((r['gallons'] as num?)?.toDouble() ?? 0));
                if (rows.isEmpty) {
                  return const Padding(padding: EdgeInsets.all(16), child: Text('No walk-in sales in this range.'));
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${rows.length} sales · ${total.round()} gal',
                        style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    Card(
                      child: ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: rows.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, i) {
                          final r = rows[i];
                          final t = DateTime.tryParse('${r['sold_at']}')?.toLocal();
                          return ListTile(
                            dense: true,
                            title: Text('${r['customer_name'] ?? 'Walk-in customer'}'),
                            subtitle: t == null
                                ? null
                                : Text('${DateRangeFilterBar.fmt(t)} '
                                    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}'),
                            trailing: Text('${(r['gallons'] as num?)?.round() ?? 0} gal',
                                style: const TextStyle(fontWeight: FontWeight.bold)),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
