import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/service_areas.dart';
import '../../services/delivery_fee_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../services/walk_in_outbox.dart';
import '../../utils/validators.dart';
import '../../widgets/outbox_banner.dart';
import 'barangay_filter.dart';
import 'date_range_filter_bar.dart';
import 'remit_cash_screen.dart';
import 'scan_remittance_screen.dart';

const String kWalkInTable = 'walk_in_sales';
const String _walkInCols =
    'id, customer_name, gallons, amount, collected_amount, remitted_amount, confirmed_at, confirm_note, sold_at, area, created_by, sale_type';

/// walk_in_sales.sale_type (supabase/11_driver_remittance_module.sql)
const String kSaleWalkIn = 'walk_in';
const String kSaleDirect = 'direct_delivery';

bool _isDirect(Map<String, dynamic> r) => r['sale_type'] == kSaleDirect;

/// "Direct delivery · Juan" / "Walk-in customer"
String _saleTitle(Map<String, dynamic> r) {
  final name = r['customer_name'] as String?;
  if (_isDirect(r)) return name == null ? 'Direct delivery' : 'Direct delivery · $name';
  return name ?? 'Walk-in customer';
}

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
// DRIVER: walk-in sale as a fast cashier checkout.
//   tap gallons -> tap cash given -> see change -> Charge. No typing needed.
// =====================================================================

const List<double> _quickGallons = [1, 2, 3, 4, 5, 10];
const List<double> _bills = [20, 50, 100, 200, 500, 1000];
const Map<String, String> _kLastAreaKeys = {
  kSaleWalkIn: 'walk_in_last_area',
  kSaleDirect: 'direct_delivery_last_area',
};

/// Walk-in sale or direct delivery (delivered without an app order).
class WalkInScreen extends StatefulWidget {
  const WalkInScreen({super.key, this.initialType = kSaleWalkIn});

  /// kSaleWalkIn or kSaleDirect
  final String initialType;

  @override
  State<WalkInScreen> createState() => _WalkInScreenState();
}

class _WalkInScreenState extends State<WalkInScreen> {
  final _name = TextEditingController();
  double _qty = 1;
  double? _tendered; // null = exact amount
  DateTime? _soldAt; // null = now
  late final String _type = widget.initialType; // fixed: no switching inside the screen
  final Map<String, String> _areas = {kSaleWalkIn: kStationArea, kSaleDirect: kStationArea};
  bool _saving = false;
  bool _nameMissing = false; // direct delivery: Charge tapped with no name
  int _lastOutboxCount = WalkInOutbox.instance.pending.value.length;
  DateTimeRange? _range = DateRangeFilterBar.lastDays(1); // today
  String? _brgy; // barangay key, null = all
  late Future<List<Map<String, dynamic>>> _future;
  late Future<List<Map<String, dynamic>>> _todayFuture;

  SupabaseClient get _db => Supabase.instance.client;
  bool get _direct => _type == kSaleDirect;
  // Walk-in sales happen at the station, so there is no location to choose.
  String get _area => _direct ? _areas[_type]! : kStationArea;
  double get _price => DeliveryFeeService.currentRates.pricePerGallon;
  // Direct delivery: water + the town's delivery fee per gallon (the server uses the same rule).
  double get _fee => _direct ? DeliveryFeeService.currentRates.feeForArea(_area) : 0;
  double get _unit => _price + _fee;
  double get _total => _qty * _unit;
  double get _cash => _tendered ?? _total;
  double get _change => _cash - _total;

  @override
  void initState() {
    super.initState();
    _future = _load();
    _todayFuture = _loadToday();
    DeliveryFeeService.fetchRates().then((_) {
      if (mounted) setState(() {});
    });
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        for (final e in _kLastAreaKeys.entries) {
          final a = p.getString(e.value);
          if (a != null && serviceableAreas.contains(a)) _areas[e.key] = a;
        }
      });
    });
    WalkInOutbox.instance.start();
    WalkInOutbox.instance.pending.addListener(_onOutbox);
  }

  /// A sale saved on the phone was sent: refresh the lists.
  void _onOutbox() {
    final n = WalkInOutbox.instance.pending.value.length;
    if (n < _lastOutboxCount && mounted) _reload();
    _lastOutboxCount = n;
  }

  @override
  void dispose() {
    WalkInOutbox.instance.pending.removeListener(_onOutbox);
    _name.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    final uid = _db.auth.currentUser?.id;
    var q = _db.from(kWalkInTable).select(_walkInCols).eq('created_by', uid ?? '').eq('sale_type', _type);
    if (_range != null) {
      q = q.gte('sold_at', rangeStartUtc(_range!)).lt('sold_at', rangeEndExclusiveUtc(_range!));
    }
    final rows = await q.order('sold_at', ascending: false).limit(500);
    return List<Map<String, dynamic>>.from(rows);
  }

  /// Today's sales + every sale (any day) the admin has not confirmed yet.
  Future<List<Map<String, dynamic>>> _loadToday() async {
    final uid = _db.auth.currentUser?.id;
    final since = rangeStartUtc(DateRangeFilterBar.lastDays(1));
    final rows = await _db
        .from(kWalkInTable)
        .select('gallons, collected_amount, confirmed_at, sold_at')
        .eq('created_by', uid ?? '')
        .or('confirmed_at.is.null,sold_at.gte.$since');
    return List<Map<String, dynamic>>.from(rows);
  }

  void _reload() => setState(() {
        _future = _load();
        _todayFuture = _loadToday();
      });

  void _setQty(double q) => setState(() {
        if (q > 0) _qty = q; // half gallons allowed via "Other"
        // A bill smaller than the new total no longer makes sense.
        if (_tendered != null && _tendered! < _total) _tendered = null;
      });

  Future<double?> _askNumber(String title, String label, {double? initial}) async {
    final c = TextEditingController(text: initial == null ? '' : fmtNum(initial));
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) {
        void done() => Navigator.pop(ctx, double.tryParse(c.text.trim().replaceAll(',', '')));
        return AlertDialog(
          title: Text(title),
          content: TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
            decoration: InputDecoration(labelText: label),
            onSubmitted: (_) => done(),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: done, child: const Text('OK')),
          ],
        );
      },
    );
    c.dispose();
    return v;
  }

  Future<void> _otherGallons() async {
    final v = await _askNumber('Gallons sold', 'Gallons', initial: _qty);
    if (v != null && v > 0) _setQty(v);
  }

  Future<void> _otherCash() async {
    final v = await _askNumber('Cash given by the customer', 'Cash ₱', initial: _cash);
    if (v != null && v >= 0) setState(() => _tendered = v);
  }

  Future<void> _pickArea() async {
    final a = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: Text(_direct ? 'Delivered to which barangay?' : 'Where was it sold?',
                style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
          for (final a in serviceableAreas)
            ListTile(
              title: Text(a),
              trailing: a == _area ? const Icon(Icons.check, color: AppColors.deepOcean) : null,
              onTap: () => Navigator.pop(ctx, a),
            ),
        ],
      ),
    );
    if (a == null) return;
    setState(() {
      _areas[_type] = a;
      if (_tendered != null && _tendered! < _total) _tendered = null;
    });
    (await SharedPreferences.getInstance()).setString(_kLastAreaKeys[_type]!, a);
  }

  Future<void> _pickDateTime() async {
    final base = _soldAt ?? DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: base,
      firstDate: DateTime.now().subtract(const Duration(days: 2)),
      lastDate: DateTime.now(),
    );
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(base));
    if (t == null) return;
    setState(() => _soldAt = DateTime(d.year, d.month, d.day, t.hour, t.minute));
  }

  Future<void> _charge() async {
    if (_direct && _name.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Enter the customer name for a direct delivery.'),
        backgroundColor: Colors.red,
      ));
      return;
    }
    final total = _total;
    final cash = _cash;
    final short = cash + 0.005 < total;
    if (short) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Customer paid less'),
          content: Text('Total ${money(total)}, cash ${money(cash)}.\n'
              'Short by ${money(total - cash)}. Save the sale with ${money(cash)} collected?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Back')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save anyway')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _saving = true);
    try {
      // Saved on the phone first, then sent; with no signal it is sent later.
      final result = await WalkInOutbox.instance.add({
        'customer_name': _name.text.trim().isEmpty ? null : _name.text.trim(),
        'gallons': _qty,
        // null = paid in full: the server uses its own price for the expected amount.
        'collected_amount': short ? cash : null,
        'sold_at': (_soldAt ?? DateTime.now()).toUtc().toIso8601String(),
        'area': _area,
        'sale_type': _type,
      }, totalEstimate: total);
      if (!mounted) return;
      if (result == SaleSendResult.rejected) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Not saved: ${WalkInOutbox.instance.lastError ?? 'refused by the server'}'),
          backgroundColor: Colors.red,
        ));
        return;
      }
      final offline = result == SaleSendResult.queued;
      final change = short ? 0.0 : cash - total;
      final soldQty = _qty;
      _name.clear();
      setState(() {
        _qty = 1;
        _tendered = null;
        _soldAt = null;
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          backgroundColor: offline ? AppColors.warnStrong : AppColors.successText,
          duration: Duration(seconds: offline ? 6 : 4),
          content: Text(
            '${offline ? 'No signal: saved on phone, will send later. ' : ''}'
            '${_direct ? 'Delivered' : 'Sold'} ${fmtNum(soldQty)} gal · ${money(short ? cash : total)}'
            '${change > 0.005 ? '  ·  GIVE CHANGE ${money(change)}' : ''}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ));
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

  Future<void> _openRemit() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const RemitCashScreen()));
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.paleSurface,
      appBar: AppBar(
        title: Text(_direct ? 'Direct delivery' : 'Walk-in checkout'),
        actions: [
          TextButton.icon(onPressed: _openRemit, icon: const Icon(Icons.qr_code_2), label: const Text('Remit')),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          _reload();
          await _future;
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            OutboxBanner(onSent: _reload),
            _todayStrip(),
            const SizedBox(height: 12),
            _register(),
            const SizedBox(height: 28),
            Text(_direct ? 'My direct deliveries' : 'My walk-in sales',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            DateRangeFilterBar(range: _range, onChanged: (r) {
              _range = r;
              _reload();
            }),
            if (_direct) ...[
              const SizedBox(height: 8),
              BarangayFilter(areas: serviceableAreas, value: _brgy, onChanged: (v) => setState(() => _brgy = v)),
            ],
            const SizedBox(height: 8),
            _WalkInList(future: _future, barangay: _brgy),
          ],
        ),
      ),
    );
  }

  /// "Today: 6 sales · 14 gal · ₱280 in hand" + Remit button.
  Widget _todayStrip() {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _todayFuture,
      builder: (context, snap) {
        final all = snap.data ?? const <Map<String, dynamic>>[];
        final start = todayLocal();
        final rows = all.where((r) => !(parseLocal(r['sold_at'])?.isBefore(start) ?? true)).toList();
        final gal = rows.fold<double>(0, (s, r) => s + _n(r['gallons']));
        final cash = rows.fold<double>(0, (s, r) => s + _n(r['collected_amount']));
        final waiting = all
            .where((r) => r['confirmed_at'] == null)
            .fold<double>(0, (s, r) => s + _n(r['collected_amount']));
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [AppColors.deepOcean, AppColors.tide]),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('TODAY', style: TextStyle(color: AppColors.foam, fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1)),
                Text('${rows.length} sales · ${fmtNum(gal)} gal · ${money(cash)}',
                    style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800)),
                Text(waiting > 0.005 ? '${money(waiting)} not yet remitted' : 'All remitted',
                    style: const TextStyle(color: AppColors.foam, fontSize: 12)),
              ]),
            ),
            if (waiting > 0.005)
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: AppColors.deepOcean),
                onPressed: _openRemit,
                icon: const Icon(Icons.qr_code_2, size: 18),
                label: const Text('Remit'),
              ),
          ]),
        );
      },
    );
  }

  /// The cashier card: gallons, total, cash given, change, Charge.
  Widget _register() {
    final bills = _bills.where((b) => b > _total + 0.005).take(4).toList();
    final short = _cash + 0.005 < _total;
    final local = _soldAt;

    Widget sectionLabel(String s) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(s, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1, color: AppColors.labelBlue)),
        );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(22), boxShadow: AppColors.softShadow),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // ---- 0. Kind of sale (fixed by the button the driver tapped)
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(_direct ? Icons.local_shipping_outlined : Icons.storefront_outlined, color: AppColors.deepOcean),
          const SizedBox(width: 8),
          Text(_direct ? 'Direct delivery' : 'Walk-in',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: AppColors.deepOcean)),
        ]),
        if (_direct)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Delivered without an app order (customer called, regular route...).',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
          ),
        const SizedBox(height: 14),
        // ---- 1. Gallons
        sectionLabel('GALLONS'),
        Row(children: [
          _roundButton(Icons.remove, _qty > 1 ? () => _setQty(_qty - 1) : null),
          Expanded(
            child: InkWell(
              onTap: _otherGallons,
              borderRadius: BorderRadius.circular(12),
              child: Column(children: [
                Text(fmtNum(_qty), style: const TextStyle(fontSize: 44, fontWeight: FontWeight.w900, height: 1.1)),
                Text(
                  _direct
                      ? '× ${money(_unit)} / gal (${money(_price)} water + ${money(_fee)} delivery)'
                      : '× ${money(_price)} / gal',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
              ]),
            ),
          ),
          _roundButton(Icons.add, () => _setQty(_qty + 1)),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
          for (final g in _quickGallons)
            ChoiceChip(
              label: Text(fmtNum(g)),
              selected: _qty == g,
              onSelected: (_) => _setQty(g),
            ),
          ActionChip(label: const Text('Other'), avatar: const Icon(Icons.edit, size: 16), onPressed: _otherGallons),
        ]),
        const Divider(height: 28),

        // ---- 2. Total
        Row(children: [
          const Text('TOTAL', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.textMuted)),
          const Spacer(),
          Text(money(_total), style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900, color: AppColors.inkDark)),
        ]),
        const SizedBox(height: 14),

        // ---- 3. Cash given
        sectionLabel('CASH GIVEN'),
        Wrap(spacing: 8, runSpacing: 8, children: [
          ChoiceChip(
            label: const Text('Exact'),
            selected: _tendered == null,
            onSelected: (_) => setState(() => _tendered = null),
          ),
          for (final b in bills)
            ChoiceChip(
              label: Text('₱${fmtNum(b)}'),
              selected: _tendered == b,
              onSelected: (_) => setState(() => _tendered = b),
            ),
          ActionChip(
            label: Text(_tendered != null && !_bills.contains(_tendered) ? money(_tendered!) : 'Other'),
            avatar: const Icon(Icons.edit, size: 16),
            onPressed: _otherCash,
          ),
        ]),
        const SizedBox(height: 14),

        // ---- 4. Change
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: short ? AppColors.warnBg : AppColors.successBg,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(children: [
            Text(short ? 'SHORT' : 'CHANGE',
                style: TextStyle(fontWeight: FontWeight.w800, color: short ? AppColors.warnStrong : AppColors.successText)),
            const Spacer(),
            Text(money(short ? _total - _cash : _change),
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: short ? AppColors.warnStrong : AppColors.successText)),
          ]),
        ),
        const SizedBox(height: 12),

        // ---- 5. Where / when / who (pre-filled, rarely changed)
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (_direct)
            ActionChip(
              avatar: const Icon(Icons.place_outlined, size: 18),
              label: Text(_area.split(',').first, overflow: TextOverflow.ellipsis),
              onPressed: _pickArea,
            ),
          ActionChip(
            avatar: const Icon(Icons.schedule, size: 18),
            label: Text(local == null ? 'Now' : '${formatShortDate(local)} ${formatTime12(local)}'),
            onPressed: _pickDateTime,
          ),
        ]),
        if (_direct) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Customer name *',
              helperText: 'Required for a direct delivery',
              isDense: true,
              errorText: _nameMissing && _name.text.trim().isEmpty ? 'Enter the customer name' : null,
            ),
          ),
          const SizedBox(height: 8),
        ] else Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Customer name (optional)', style: TextStyle(fontSize: 14, color: AppColors.textMuted)),
            children: [
              TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Customer name', isDense: true),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
        const SizedBox(height: 4),

        // ---- 6. Charge
        SizedBox(
          height: 60,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: short ? AppColors.warnStrong : AppColors.successGreen,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            ),
            onPressed: _saving || _price <= 0 ? null : () {
              if (_direct && _name.text.trim().isEmpty) setState(() => _nameMissing = true);
              _charge();
            },
            icon: _saving
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.point_of_sale, size: 26),
            label: Text('Charge ${money(short ? _cash : _total)}',
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900)),
          ),
        ),
        const SizedBox(height: 6),
        const Text('Saved on the phone first, sent when there is signal. Hand the cash to the admin with Remit (QR).',
            textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
      ]),
    );
  }

  Widget _roundButton(IconData icon, VoidCallback? onTap) => SizedBox(
        width: 56,
        height: 56,
        child: IconButton.filledTonal(
          onPressed: onTap,
          icon: Icon(icon, size: 28),
        ),
      );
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
                          child: Text('${_saleTitle(r)} · ${fmtNum(_n(r['gallons']))} gal',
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
// ADMIN: no adding and no manual confirm. Check Expected / Collected;
// sales are confirmed only by scanning the driver's remittance QR.
// Confirmed sales are locked for good.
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

  Future<void> _scan() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const ScanRemittanceScreen()));
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Walk-in & Direct Sales'),
        actions: [
          IconButton(
            tooltip: 'Scan remittance QR',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: _scan,
          ),
        ],
      ),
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
                      decoration: const InputDecoration(labelText: 'Refiller', isDense: true),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('All refillers')),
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
                      if (waiting.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          onPressed: _scan,
                          icon: const Icon(Icons.qr_code_scanner),
                          label: const Text('Receive cash: scan driver QR'),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          "Sales are confirmed only by scanning the QR on the driver's Remit cash screen.",
                          style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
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
                  const Padding(padding: EdgeInsets.all(16), child: Text('No sales for this filter.'))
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
                child: Text('${_saleTitle(r)} · ${fmtNum(_n(r['gallons']))} gal',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
              _StatusPill(confirmed),
            ]),
            // Walk-ins are sold by the refiller; direct orders are delivered by a driver.
            Text('${r['sale_type'] == 'direct_delivery' ? 'Driver' : 'Refiller'}: '
                '${_drivers[r['created_by']] ?? '—'} · ${_when(r['sold_at'])}',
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
          ],
        ),
      ),
    );
  }
}
