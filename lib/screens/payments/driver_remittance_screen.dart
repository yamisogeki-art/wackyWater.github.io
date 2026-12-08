import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/driver_notification_service.dart';
import '../../services/walk_in_outbox.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../utils/validators.dart';
import '../../widgets/outbox_banner.dart';
import 'remit_cash_screen.dart';
import 'schema_config.dart';
import 'walk_in_screen.dart';

double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;

/// Where a peso came from.
enum _Kind { appOrder, direct, walkIn }

/// Where it is now.
enum _State { unpaid, inHand, waiting, remitted, notSent }

class _Entry {
  _Entry({
    required this.kind,
    required this.state,
    required this.name,
    required this.gallons,
    required this.amount,
    required this.when,
    this.area,
    this.order,
  });
  final _Kind kind;
  final _State state;
  final String name;
  final double gallons;
  final double amount;
  final DateTime when;
  final String? area;
  final OrderRow? order; // unpaid app order (for "Payment received")

  bool get toRemit => state == _State.inHand || state == _State.waiting || state == _State.notSent;
}

class _Data {
  _Data(this.entries, this.history, this.appInHand, this.directWaiting, this.walkWaiting, this.unpaidCount);
  final List<_Entry> entries;
  final List<Map<String, dynamic>> history; // confirmed QR remittances
  final double appInHand;
  final double directWaiting;
  final double walkWaiting;
  final int unpaidCount;
  double get toRemit => appInHand + directWaiting + walkWaiting;
}

/// DRIVER: one place for all the cash from every delivery and sale:
///   App orders      - delivered in-app orders (paid ones are cash in hand until remitted)
///   Direct delivery - delivered without an app order (recorded in Walk-in / Direct checkout)
///   Walk-in         - sold at the station or on the road
/// One button remits the full total with a QR code.
class DriverRemittanceScreen extends StatefulWidget {
  const DriverRemittanceScreen({super.key});

  @override
  State<DriverRemittanceScreen> createState() => _DriverRemittanceScreenState();
}

class _DriverRemittanceScreenState extends State<DriverRemittanceScreen> {
  late Future<_Data> _future;
  _Kind? _kind; // null = all
  bool _onlyToRemit = true;
  String? _busyOrderId;
  StreamSubscription<Map<String, dynamic>>? _notif;
  VoidCallback? _outboxListener;
  int _lastOutboxCount = WalkInOutbox.instance.pending.value.length;

  SupabaseClient get _db => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _future = _load();
    DriverNotificationService.instance.start();
    // Admin confirmed a remittance: refresh the totals.
    _notif = DriverNotificationService.instance.events.listen((_) => _reload());
    // A sale saved offline was just sent: refresh.
    _outboxListener = () {
      final n = WalkInOutbox.instance.pending.value.length;
      if (n < _lastOutboxCount) _reload();
      _lastOutboxCount = n;
      if (mounted) setState(() {});
    };
    WalkInOutbox.instance.pending.addListener(_outboxListener!);
  }

  @override
  void dispose() {
    _notif?.cancel();
    WalkInOutbox.instance.pending.removeListener(_outboxListener!);
    super.dispose();
  }

  void _reload() {
    if (mounted) setState(() => _future = _load());
  }

  Future<_Data> _load() async {
    final uid = _db.auth.currentUser?.id ?? '';
    final since = DateTime.now().subtract(const Duration(days: 30)).toUtc().toIso8601String();

    final results = await Future.wait([
      _db.from('payments').select('order_id, customer_name, gallons, collected_amount, collected_at'),
      _db.from('remittances').select('amount, remitted_at'),
      _db
          .from(kOrdersTable)
          .select('*')
          .eq(kOrderDriverCol, uid)
          .eq(kOrderStatusCol, kOrderDeliveredValue)
          .gte(kOrderDeliveredAtCol, since)
          .order(kOrderDeliveredAtCol, ascending: false),
      _db
          .from('walk_in_sales')
          .select('id, customer_name, gallons, amount, collected_amount, confirmed_at, sold_at, area, sale_type')
          .eq('created_by', uid)
          .or('confirmed_at.is.null,sold_at.gte.$since')
          .order('sold_at', ascending: false)
          .limit(500),
      _db
          .from('remittance_requests')
          .select('id, received_amount, confirmed_at, delivery_amount, walk_in_amount, note')
          .eq('driver_id', uid)
          .eq('status', 'confirmed')
          .order('confirmed_at', ascending: false)
          .limit(20),
    ]);
    final pays = List<Map<String, dynamic>>.from(results[0] as List)
      ..sort((a, b) => '${a['collected_at']}'.compareTo('${b['collected_at']}'));
    final remitted = (results[1] as List).fold<double>(0, (s, r) => s + _n((r as Map)['amount']));
    final orders = orderRows(results[2]);
    final sales = List<Map<String, dynamic>>.from(results[3] as List);
    final history = List<Map<String, dynamic>>.from(results[4] as List);

    final entries = <_Entry>[];
    final cutoff = DateTime.now().subtract(const Duration(days: 30));

    // App orders that were paid: the oldest cash counts as remitted first.
    var budget = remitted;
    double appInHand = 0;
    for (final p in pays) {
      final amt = _n(p['collected_amount']);
      final covered = budget + 0.005 >= amt;
      budget = covered ? budget - amt : 0;
      if (!covered) appInHand += amt;
      final when = parseLocal(p['collected_at']) ?? DateTime.now();
      if (covered && when.isBefore(cutoff)) continue; // older remitted cash: not listed
      entries.add(_Entry(
        kind: _Kind.appOrder,
        state: covered ? _State.remitted : _State.inHand,
        name: '${p['customer_name'] ?? 'Customer'}',
        gallons: _n(p['gallons']),
        amount: amt,
        when: when,
      ));
    }
    // Delivered app orders with no payment recorded yet.
    final paidIds = pays.map((p) => '${p['order_id']}').toSet();
    final unpaid = orders.where((o) => !paidIds.contains(o.id)).toList();
    for (final o in unpaid) {
      entries.add(_Entry(
        kind: _Kind.appOrder,
        state: _State.unpaid,
        name: o.customerName,
        gallons: o.gallons,
        amount: o.amount,
        when: o.deliveredAt ?? DateTime.now(),
        area: o.raw['area'] as String?,
        order: o,
      ));
    }

    // Direct deliveries and walk-ins on the server.
    double direct = 0, walk = 0;
    for (final s in sales) {
      final isDirect = s['sale_type'] == 'direct_delivery';
      final amt = _n(s['collected_amount'] ?? s['amount']);
      final waiting = s['confirmed_at'] == null;
      if (waiting && isDirect) direct += amt;
      if (waiting && !isDirect) walk += amt;
      entries.add(_Entry(
        kind: isDirect ? _Kind.direct : _Kind.walkIn,
        state: waiting ? _State.waiting : _State.remitted,
        name: '${s['customer_name'] ?? (isDirect ? 'Direct delivery' : 'Walk-in customer')}',
        gallons: _n(s['gallons']),
        amount: amt,
        when: parseLocal(s['sold_at']) ?? DateTime.now(),
        area: s['area'] as String?,
      ));
    }

    entries.sort((a, b) => b.when.compareTo(a.when));
    return _Data(entries, history, appInHand, direct, walk, unpaid.length);
  }

  /// Phone-only sales (not sent yet) shown on top of the server list.
  List<_Entry> _outboxEntries() => [
        for (final p in WalkInOutbox.instance.pending.value)
          _Entry(
            kind: p.isDirect ? _Kind.direct : _Kind.walkIn,
            state: _State.notSent,
            name: '${p.data['customer_name'] ?? (p.isDirect ? 'Direct delivery' : 'Walk-in customer')}',
            gallons: p.gallons,
            amount: p.cash,
            when: p.soldAt,
            area: p.data['area'] as String?,
          ),
      ];

  Future<void> _markPaid(OrderRow o) async {
    final c = TextEditingController(text: o.amount.toStringAsFixed(2));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Payment received'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${o.customerName}\nExpected ${money(o.amount)} (${fmtNum(o.gallons)} gal)'),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Amount received ₱'),
          ),
          const SizedBox(height: 8),
          const Text('Saved with the current time. It cannot be edited or deleted.',
              style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Payment received')),
        ],
      ),
    );
    final amount = double.tryParse(c.text.trim());
    c.dispose();
    if (ok != true) return;
    if (amount == null || amount < 0) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter a valid amount.')));
      return;
    }
    setState(() => _busyOrderId = o.id);
    try {
      final res = await _db.rpc('record_payment', params: {'p_order_id': o.id, 'p_collected': amount});
      final r = res is Map ? Map<String, dynamic>.from(res) : const <String, dynamic>{};
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(r['already_paid'] == true
              ? 'This order was already paid (${money(_n(r['collected']))}'
                  '${r['driver_name'] == null ? '' : ' by ${r['driver_name']}'}). Nothing was added.'
              : 'Payment recorded.'),
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save: ${friendlyError(e)}'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _busyOrderId = null);
      _reload();
    }
  }

  Future<void> _push(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.paleSurface,
      appBar: AppBar(title: const Text('My Remittance')),
      body: RefreshIndicator(
        onRefresh: () async {
          await WalkInOutbox.instance.flush();
          _reload();
          await _future;
        },
        child: FutureBuilder<_Data>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return ListView(padding: const EdgeInsets.all(24), children: [
                const OutboxBanner(),
                Text('Could not load: ${friendlyError(snap.error)}', style: const TextStyle(color: Colors.red)),
                const SizedBox(height: 12),
                OutlinedButton(onPressed: _reload, child: const Text('Try again')),
              ]);
            }
            final d = snap.data!;
            final all = [..._outboxEntries(), ...d.entries];
            final shown = all
                .where((e) => _kind == null || e.kind == _kind)
                .where((e) => !_onlyToRemit || e.toRemit || e.state == _State.unpaid)
                .toList();
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                _hero(d),
                const SizedBox(height: 12),
                OutboxBanner(onSent: _reload),
                if (d.unpaidCount > 0) _unpaidNote(d.unpaidCount),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _push(const WalkInScreen(initialType: kSaleDirect)),
                      icon: const Icon(Icons.local_shipping_outlined),
                      label: const Text('Direct delivery'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _push(const WalkInScreen()),
                      icon: const Icon(Icons.storefront_outlined),
                      label: const Text('Walk-in sale'),
                    ),
                  ),
                ]),
                const SizedBox(height: 20),
                const Text('All deliveries and sales', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (final k in <_Kind?>[null, _Kind.appOrder, _Kind.direct, _Kind.walkIn])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(_kindLabel(k)),
                          selected: _kind == k,
                          onSelected: (_) => setState(() => _kind = k),
                        ),
                      ),
                  ]),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Only cash not yet remitted'),
                  subtitle: const Text('Off = also show remitted (last 30 days)'),
                  value: _onlyToRemit,
                  onChanged: (v) => setState(() => _onlyToRemit = v),
                ),
                if (shown.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(child: Text('Nothing here. All cash is remitted.')),
                  ),
                for (final e in shown) _entryTile(e),
                const SizedBox(height: 24),
                const Text('Past remittances', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                if (d.history.isEmpty)
                  const Text('No QR remittances yet.', style: TextStyle(color: AppColors.textMuted)),
                for (final h in d.history) _historyTile(h),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _hero(_Data d) {
    Widget part(String label, double v) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(color: AppColors.foam, fontSize: 11, fontWeight: FontWeight.w700)),
            Text(money(v), style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800)),
          ]),
        );
    final notSent = WalkInOutbox.instance.waitingCount;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [AppColors.night, AppColors.deepOcean, AppColors.tide]),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('CASH TO REMIT',
            style: TextStyle(color: AppColors.foam, fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
        Text(money(d.toRemit), style: const TextStyle(color: Colors.white, fontSize: 36, fontWeight: FontWeight.w900)),
        const SizedBox(height: 10),
        Row(children: [
          part('App orders', d.appInHand),
          part('Direct deliveries', d.directWaiting),
          part('Walk-in', d.walkWaiting),
        ]),
        if (notSent > 0) ...[
          const SizedBox(height: 8),
          Text('+ $notSent sale(s) on this phone, added once sent.',
              style: const TextStyle(color: AppColors.foam, fontSize: 12)),
        ],
        const SizedBox(height: 14),
        SizedBox(
          height: 52,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: AppColors.deepOcean),
            onPressed: d.toRemit > 0.005 ? () => _push(const RemitCashScreen()) : null,
            icon: const Icon(Icons.qr_code_2),
            label: Text(d.toRemit > 0.005 ? 'Remit ${money(d.toRemit)} with QR' : 'Nothing to remit',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
        ),
      ]),
    );
  }

  Widget _unpaidNote(int n) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppColors.statusPendingBg, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          const Icon(Icons.info_outline, color: AppColors.statusPending),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$n delivered app order(s) not marked paid. If you got the cash, tap "Payment received" '
              'below so it is included in your remittance.',
              style: const TextStyle(color: AppColors.statusPending, fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ]),
      );

  String _kindLabel(_Kind? k) => switch (k) {
        null => 'All',
        _Kind.appOrder => 'App orders',
        _Kind.direct => 'Direct deliveries',
        _Kind.walkIn => 'Walk-in',
      };

  Widget _entryTile(_Entry e) {
    final (IconData icon, Color iconColor) = switch (e.kind) {
      _Kind.appOrder => (Icons.phone_iphone, AppColors.deepOcean),
      _Kind.direct => (Icons.local_shipping_outlined, AppColors.statusAssigned),
      _Kind.walkIn => (Icons.storefront_outlined, AppColors.navGreen),
    };
    final (String label, Color fg, Color bg) = switch (e.state) {
      _State.unpaid => ('Unpaid', AppColors.statusPending, AppColors.statusPendingBg),
      _State.inHand => ('In hand', AppColors.warnStrong, AppColors.warnBg),
      _State.waiting => ('To remit', AppColors.warnStrong, AppColors.warnBg),
      _State.notSent => ('Not sent', AppColors.statusCredit, AppColors.statusCreditBg),
      _State.remitted => ('Remitted', AppColors.statusDelivered, AppColors.statusDeliveredBg),
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Row(children: [
          CircleAvatar(radius: 18, backgroundColor: iconColor.withValues(alpha: 0.1), child: Icon(icon, color: iconColor, size: 20)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${e.name} · ${fmtNum(e.gallons)} gal',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(
                [
                  _kindLabel(e.kind),
                  '${formatShortDate(e.when)} ${formatTime12(e.when)}',
                  if (e.area != null) e.area!.split(',').first,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
              ),
              if (e.order != null) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 34,
                  child: FilledButton.tonal(
                    onPressed: _busyOrderId == null ? () => _markPaid(e.order!) : null,
                    child: _busyOrderId == e.order!.id
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Payment received'),
                  ),
                ),
              ],
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(money(e.amount), style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
              child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)),
            ),
          ]),
        ]),
      ),
    );
  }

  Widget _historyTile(Map<String, dynamic> h) {
    final when = parseLocal(h['confirmed_at']);
    final expected = _n(h['delivery_amount']) + _n(h['walk_in_amount']);
    final received = _n(h['received_amount']);
    final short = expected - received;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.verified, color: AppColors.successGreen),
      title: Text('Received ${money(received)}', style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text([
        if (when != null) '${formatShortDate(when)} ${formatTime12(when)}',
        if (short > 0.005) 'short ${money(short)}',
        if ((h['note'] ?? '').toString().isNotEmpty) '${h['note']}',
      ].join(' · ')),
    );
  }
}
