import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/service_areas.dart';
import '../../services/delivery_fee_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../utils/validators.dart';
import 'barangay_filter.dart';
import 'date_range_filter_bar.dart';

const String kWalkInTable = 'walk_in_sales';
const String _walkInCols =
    'id, customer_name, gallons, amount, collected_amount, remitted_amount, confirmed_at, confirm_note, sold_at, area, created_by';

double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;

String _when(dynamic iso) {
  final t = DateTime.tryParse('$iso')?.toLocal();
  return t == null ? '' : '${formatShortDate(t)} · ${formatTime12(t)}';
}

/// Expected / Collected / Remitted row used on both screens.
class _MoneyRow extends StatelessWidget {
  final double expected;
  final double collected;
  final double? remitted;
  const _MoneyRow({required this.expected, required this.collected, this.remitted});

  @override
  Widget build(BuildContext context) {
    Widget cell(String label, String value, {Color? color}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 11, color: AppColors.textMuted, fontWeight: FontWeight.w600)),
              Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: color ?? AppColors.inkDark)),
            ],
          ),
        );
    final short = collected + 0.005 < expected;
    final remitShort = remitted != null && remitted! + 0.005 < collected;
    return Row(children: [
      cell('Expected', money(expected)),
      cell('Collected', money(collected), color: short ? AppColors.warnStrong : null),
      cell('Remitted', remitted == null ? '—' : money(remitted!), color: remitShort ? AppColors.warnStrong : AppColors.statusDelivered),
    ]);
  }
}

class _StatusPill extends StatelessWidget {
  final bool confirmed;
  const _StatusPill(this.confirmed);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: confirmed ? AppColors.statusDeliveredBg : AppColors.statusPendingBg,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(confirmed ? 'Confirmed' : 'Waiting for admin',
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: confirmed ? AppColors.statusDelivered : AppColors.statusPending)),
      );
}

// =====================================================================
// DRIVER: record a walk-in sale (customer buys at the station or on the road).
// =====================================================================

class WalkInScreen extends StatefulWidget {
  const WalkInScreen({super.key});

  @override
  State<WalkInScreen> createState() => _WalkInScreenState();
}

class _WalkInScreenState extends State<WalkInScreen> {
  final _name = TextEditingController();
  final _gallons = TextEditingController();
  final _collected = TextEditingController();
  DateTime _soldAt = DateTime.now();
  String _area = kStationArea;
  bool _saving = false;
  DateTimeRange? _range = DateRangeFilterBar.lastDays(1); // today
  String? _brgy; // barangay key, null = all
  late Future<List<Map<String, dynamic>>> _future;

  SupabaseClient get _db => Supabase.instance.client;
  double get _price => DeliveryFeeService.currentRates.pricePerGallon;
  double get _expected => (double.tryParse(_gallons.text.trim()) ?? 0) * _price;

  @override
  void initState() {
    super.initState();
    _future = _load();
    _gallons.addListener(() => setState(() {}));
    DeliveryFeeService.fetchRates().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _gallons.dispose();
    _collected.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    final uid = _db.auth.currentUser?.id;
    var q = _db.from(kWalkInTable).select(_walkInCols).eq('created_by', uid ?? '');
    if (_range != null) {
      q = q.gte('sold_at', rangeStartUtc(_range!)).lt('sold_at', rangeEndExclusiveUtc(_range!));
    }
    final rows = await q.order('sold_at', ascending: false).limit(500);
    return List<Map<String, dynamic>>.from(rows);
  }

  void _reload() => setState(() => _future = _load());

  Future<void> _pickDateTime() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _soldAt,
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
    final collectedText = _collected.text.trim();
    final collected = collectedText.isEmpty ? null : double.tryParse(collectedText);
    if (collectedText.isNotEmpty && (collected == null || collected < 0)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter a valid amount collected.')));
      return;
    }
    setState(() => _saving = true);
    try {
      await _db.from(kWalkInTable).insert({
        'customer_name': _name.text.trim().isEmpty ? null : _name.text.trim(),
        'gallons': gallons,
        'collected_amount': collected, // blank = the expected amount
        'sold_at': _soldAt.toUtc().toIso8601String(),
        'area': _area,
      });
      if (!mounted) return;
      _name.clear();
      _gallons.clear();
      _collected.clear();
      setState(() => _soldAt = DateTime.now());
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Walk-in sale saved. Remit the cash to the admin.')));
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
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
          children: [
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Customer name (optional)'),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    controller: _gallons,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Gallons',
                      helperText: 'Expected ${money(_expected)}',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _collected,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Collected ₱',
                      helperText: 'Blank = expected',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _area,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Where was it sold?'),
              items: [for (final a in serviceableAreas) DropdownMenuItem(value: a, child: Text(a, overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setState(() => _area = v ?? _area),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _pickDateTime,
              icon: const Icon(Icons.schedule),
              label: Text('${formatLongDate(_soldAt)} · ${formatTime12(_soldAt)}'),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.check),
              label: const Text('Save walk-in sale'),
            ),
            const SizedBox(height: 6),
            Text('₱${_price.toStringAsFixed(0)} per gallon. The admin confirms each sale when you remit the cash.',
                style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
            const SizedBox(height: 24),
            const Text('My walk-in sales', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            DateRangeFilterBar(range: _range, onChanged: (r) {
              _range = r;
              _reload();
            }),
            const SizedBox(height: 8),
            BarangayFilter(areas: serviceableAreas, value: _brgy, onChanged: (v) => setState(() => _brgy = v)),
            const SizedBox(height: 8),
            _WalkInList(future: _future, barangay: _brgy),
          ],
        ),
      ),
    );
  }
}

class _WalkInList extends StatelessWidget {
  final Future<List<Map<String, dynamic>>> future;
  final String? barangay;
  const _WalkInList({required this.future, this.barangay});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: future,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
        }
        if (snap.hasError) return Text('Could not load: ${friendlyError(snap.error)}');
        final rows = (snap.data ?? []).where((r) => matchesBarangay(barangay, r['area'] as String?)).toList();
        if (rows.isEmpty) {
          return const Padding(padding: EdgeInsets.all(16), child: Text('No walk-in sales match these filters.'));
        }
        final gal = rows.fold<double>(0, (s, r) => s + _n(r['gallons']));
        final col = rows.fold<double>(0, (s, r) => s + _n(r['collected_amount']));
        final waiting = rows.where((r) => r['confirmed_at'] == null).length;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${rows.length} sales · ${fmtNum(gal)} gal · ${money(col)} collected · $waiting waiting for admin',
                style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
            const SizedBox(height: 6),
            for (final r in rows)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Expanded(
                          child: Text('${r['customer_name'] ?? 'Walk-in customer'} · ${fmtNum(_n(r['gallons']))} gal',
                              style: const TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        _StatusPill(r['confirmed_at'] != null),
                      ]),
                      Text(_when(r['sold_at']), style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
                      const SizedBox(height: 10),
                      _MoneyRow(
                        expected: _n(r['amount']),
                        collected: _n(r['collected_amount']),
                        remitted: r['remitted_amount'] == null ? null : _n(r['remitted_amount']),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

// =====================================================================
// ADMIN: no adding. Check Expected / Collected, enter what the driver
// remitted, and Confirm. Confirmed sales are locked for good.
// =====================================================================

class AdminWalkInScreen extends StatefulWidget {
  const AdminWalkInScreen({super.key});

  @override
  State<AdminWalkInScreen> createState() => _AdminWalkInScreenState();
}

class _AdminWalkInScreenState extends State<AdminWalkInScreen> {
  DateTimeRange? _range = DateRangeFilterBar.lastDays(1); // today
  bool _onlyWaiting = false;
  String? _brgy; // barangay key, null = all
  String? _driverId; // null = all drivers
  Map<String, String> _drivers = {};
  late Future<List<Map<String, dynamic>>> _future = _load();

  SupabaseClient get _db => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _db.from('profiles').select('id, full_name').eq('role', 'driver').then((rows) {
      if (!mounted) return;
      setState(() => _drivers = {
            for (final r in List<Map<String, dynamic>>.from(rows)) '${r['id']}': '${r['full_name'] ?? 'Driver'}',
          });
    });
  }

  Future<List<Map<String, dynamic>>> _load() async {
    var q = _db.from(kWalkInTable).select(_walkInCols);
    if (_range != null) {
      q = q.gte('sold_at', rangeStartUtc(_range!)).lt('sold_at', rangeEndExclusiveUtc(_range!));
    }
    if (_driverId != null) q = q.eq('created_by', _driverId!);
    if (_onlyWaiting) q = q.isFilter('confirmed_at', null);
    final rows = await q.order('sold_at', ascending: false).limit(1000);
    return List<Map<String, dynamic>>.from(rows);
  }

  void _reload() => setState(() => _future = _load());

  Future<bool> _confirmOne(Map<String, dynamic> r, double remitted, String? note) async {
    try {
      await _db.rpc('confirm_walk_in', params: {'p_id': r['id'], 'p_remitted': remitted, 'p_note': note});
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendlyError(e)), backgroundColor: Colors.red),
        );
      }
      return false;
    }
  }

  Future<void> _confirmDialog(Map<String, dynamic> r) async {
    final expected = _n(r['amount']);
    final collected = _n(r['collected_amount']);
    final amount = TextEditingController(text: collected.toStringAsFixed(2));
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final remitted = double.tryParse(amount.text.trim());
          final diff = remitted == null ? 0 : remitted - expected;
          return AlertDialog(
            title: const Text('Confirm walk-in sale'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${r['customer_name'] ?? 'Walk-in customer'} · ${fmtNum(_n(r['gallons']))} gal\n'
                      '${_drivers[r['created_by']] ?? 'Driver'} · ${_when(r['sold_at'])}',
                      style: const TextStyle(fontSize: 13, color: AppColors.textMuted)),
                  const SizedBox(height: 12),
                  _MoneyRow(expected: expected, collected: collected),
                  const SizedBox(height: 14),
                  TextField(
                    controller: amount,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Amount received from driver ₱'),
                    onChanged: (_) => setD(() {}),
                  ),
                  if (remitted != null && diff.abs() >= 0.01) ...[
                    const SizedBox(height: 8),
                    Text(
                      diff < 0 ? 'Short by ${money(-diff)} from expected.' : 'Over by ${money(diff)} from expected.',
                      style: const TextStyle(color: AppColors.warnStrong, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    TextField(controller: note, decoration: const InputDecoration(labelText: 'Note (reason)')),
                  ],
                  const SizedBox(height: 10),
                  const Text('Once confirmed, this record can no longer be changed or deleted.',
                      style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(
                onPressed: remitted == null || remitted < 0 ? null : () => Navigator.pop(ctx, true),
                child: const Text('Confirm'),
              ),
            ],
          );
        },
      ),
    );
    final remitted = double.tryParse(amount.text.trim());
    final noteText = note.text.trim();
    amount.dispose();
    note.dispose();
    if (ok != true || remitted == null) return;
    if (await _confirmOne(r, remitted, noteText.isEmpty ? null : noteText)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Walk-in sale confirmed.')));
      _reload();
    }
  }

  /// Confirm every waiting sale whose collected amount equals the expected amount,
  /// using the collected amount as the remitted amount.
  Future<void> _confirmAllMatching(List<Map<String, dynamic>> rows) async {
    final ready = rows
        .where((r) => r['confirmed_at'] == null && (_n(r['collected_amount']) - _n(r['amount'])).abs() < 0.01)
        .toList();
    if (ready.isEmpty) return;
    final total = ready.fold<double>(0, (s, r) => s + _n(r['collected_amount']));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm all that match?'),
        content: Text('${ready.length} sales where Collected = Expected.\n'
            'You received ${money(total)} in total for these from the driver.\n\n'
            'They will be locked and cannot be changed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Confirm ${ready.length}')),
        ],
      ),
    );
    if (ok != true) return;
    var done = 0;
    for (final r in ready) {
      if (await _confirmOne(r, _n(r['collected_amount']), null)) done++;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$done of ${ready.length} confirmed.')));
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Walk-in Sales')),
      body: RefreshIndicator(
        onRefresh: () async {
          _reload();
          await _future;
        },
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _future,
          builder: (context, snap) {
            final allRows = snap.data ?? const <Map<String, dynamic>>[];
            final rows = allRows.where((r) => matchesBarangay(_brgy, r['area'] as String?)).toList();
            final expected = rows.fold<double>(0, (s, r) => s + _n(r['amount']));
            final collected = rows.fold<double>(0, (s, r) => s + _n(r['collected_amount']));
            final remitted = rows.fold<double>(0, (s, r) => s + _n(r['remitted_amount']));
            final waiting = rows.where((r) => r['confirmed_at'] == null).toList();
            final matching = waiting.where((r) => (_n(r['collected_amount']) - _n(r['amount'])).abs() < 0.01).length;

            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
              children: [
                DateRangeFilterBar(range: _range, onChanged: (r) {
                  _range = r;
                  _reload();
                }),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: _driverId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Driver', isDense: true),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('All drivers')),
                        for (final e in _drivers.entries) DropdownMenuItem<String?>(value: e.key, child: Text(e.value)),
                      ],
                      onChanged: (v) {
                        _driverId = v;
                        _reload();
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilterChip(
                    label: const Text('Waiting only'),
                    selected: _onlyWaiting,
                    onSelected: (v) {
                      _onlyWaiting = v;
                      _reload();
                    },
                  ),
                ]),
                const SizedBox(height: 10),
                BarangayFilter(
                  areas: [...serviceableAreas, ...allRows.map((r) => r['area'] as String?)],
                  value: _brgy,
                  onChanged: (v) => setState(() => _brgy = v),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: AppColors.softShadow,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _MoneyRow(expected: expected, collected: collected, remitted: remitted),
                      const SizedBox(height: 8),
                      Text(
                        '${rows.length} sales · ${waiting.length} waiting for confirmation'
                        '${collected - remitted > 0.005 ? ' · ${money(collected - remitted)} not yet remitted' : ''}',
                        style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                      ),
                      if (matching > 0) ...[
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: () => _confirmAllMatching(rows),
                          icon: const Icon(Icons.done_all),
                          label: Text('Confirm all that match ($matching)'),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (snap.connectionState == ConnectionState.waiting)
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                else if (snap.hasError)
                  Text('Could not load: ${friendlyError(snap.error)}')
                else if (rows.isEmpty)
                  const Padding(padding: EdgeInsets.all(16), child: Text('No walk-in sales for this filter.'))
                else
                  for (final r in rows) _adminCard(r),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _adminCard(Map<String, dynamic> r) {
    final confirmed = r['confirmed_at'] != null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(
                child: Text('${r['customer_name'] ?? 'Walk-in customer'} · ${fmtNum(_n(r['gallons']))} gal',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
              _StatusPill(confirmed),
            ]),
            Text('${_drivers[r['created_by']] ?? 'Driver'} · ${_when(r['sold_at'])}',
                style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
            const SizedBox(height: 10),
            _MoneyRow(
              expected: _n(r['amount']),
              collected: _n(r['collected_amount']),
              remitted: r['remitted_amount'] == null ? null : _n(r['remitted_amount']),
            ),
            if (confirmed)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Confirmed ${_when(r['confirmed_at'])}${r['confirm_note'] != null ? ' · ${r['confirm_note']}' : ''}',
                  style: const TextStyle(fontSize: 12, color: AppColors.statusDelivered, fontWeight: FontWeight.w600),
                ),
              )
            else ...[
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: () => _confirmDialog(r),
                icon: const Icon(Icons.verified_outlined),
                label: const Text('Confirm'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
