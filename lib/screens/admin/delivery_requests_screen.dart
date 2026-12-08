import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../constants/service_areas.dart';
import '../../services/driver_delivery_service.dart' show OrderStatus;
import '../../utils/validators.dart';
import 'admin_drawer.dart';

/// Admin: assign open orders to drivers.
///  - Combines sub-areas for Ipil and R.T. Lim into single combined barangay schedules.
///  - "Select All" assigns every open order to one driver at once.
///  - Assign Delivery button displays assigned driver's name once assigned.
class DeliveryRequestsScreen extends StatefulWidget {
  const DeliveryRequestsScreen({super.key});

  @override
  State<DeliveryRequestsScreen> createState() => _DeliveryRequestsScreenState();
}

class _DeliveryRequestsScreenState extends State<DeliveryRequestsScreen> {
  static const _unassigned = 'Unassigned Barangay';

  final _db = Supabase.instance.client;
  late Stream<List<Map<String, dynamic>>> _stream = _openStream();

  List<Map<String, dynamic>> _drivers = [];
  final Map<dynamic, Map<String, dynamic>> _addresses = {};
  final Map<String, Map<String, dynamic>> _customers = {};
  bool _loadingDetails = false;
  bool _busy = false;

  bool _selectAll = false;
  String? _allDriverId;
  final Map<String, String?> _groupDriver = {};
  final Set<String> _expanded = {};

  Stream<List<Map<String, dynamic>>> _openStream() =>
      _db.from('delivery_requests').stream(primaryKey: ['id']).order('requested_at');

  @override
  void initState() {
    super.initState();
    _loadDrivers();
  }

  Future<void> _loadDrivers() async {
    try {
      final rows = await _db.from('profiles').select('id, full_name, phone, is_active').eq('role', 'driver').order('full_name');
      if (mounted) {
        setState(() => _drivers = List<Map<String, dynamic>>.from(rows).where((d) => d['is_active'] != false).toList());
      }
    } catch (e) {
      debugPrint('Error loading drivers: $e');
    }
  }

  void _ensureDetails(List<Map<String, dynamic>> orders) {
    final addrIds = orders
        .map((r) => r['address_id'])
        .where((id) => id != null && !_addresses.containsKey(id))
        .toSet()
        .toList();
    final custIds = orders
        .map((r) => r['customer_id'])
        .whereType<String>()
        .where((id) => !_customers.containsKey(id))
        .toSet()
        .toList();
    if ((addrIds.isEmpty && custIds.isEmpty) || _loadingDetails) return;

    _loadingDetails = true;
    () async {
      try {
        if (addrIds.isNotEmpty) {
          final rows = await _db.from('customer_addresses').select('id, label, area').inFilter('id', addrIds);
          for (final a in List<Map<String, dynamic>>.from(rows)) {
            _addresses[a['id']] = a;
          }
        }
        if (custIds.isNotEmpty) {
          final rows = await _db.from('profiles').select('id, full_name, phone').inFilter('id', custIds);
          for (final c in List<Map<String, dynamic>>.from(rows)) {
            _customers[c['id'] as String] = c;
          }
        }
      } catch (e) {
        debugPrint('Error loading order details: $e');
      }
    }()
        .whenComplete(() {
      _loadingDetails = false;
      if (mounted) setState(() {});
    });
  }

  String _driverName(String? id) {
    if (id == null || id.isEmpty) return 'Unassigned';
    final m = _drivers.where((d) => d['id'] == id);
    if (m.isNotEmpty) {
      final n = (m.first['full_name'] as String?)?.trim();
      if (n != null && n.isNotEmpty) return n;
    }
    return id.length > 8 ? id.substring(0, 8) : id;
  }

  /// Tungawan barangays are listed one by one; Ipil and R.T. Lim barangays
  /// are combined per town (they are served on the same highway run).
  /// The town is read from the `, <Town>` suffix of the saved area.
  String _areaOf(Map<String, dynamic> order) {
    final rawArea = ((order['area'] as String?) ?? (_addresses[order['address_id']]?['area'] as String?))?.trim();
    if (rawArea == null || rawArea.isEmpty) return _unassigned;
    switch (municipalityOf(rawArea)) {
      case kIpil:
        return 'Ipil (all barangays)';
      case kRtLim:
        return 'R.T. Lim (all barangays)';
      default:
        return rawArea;
    }
  }

  int _gallons(Map<String, dynamic> o) => (o['gallons_requested'] as num?)?.toInt() ?? 0;

  bool _assignable(Map<String, dynamic> o) => o['status'] == 'pending' || o['status'] == 'assigned';

  /// The driver who already has ALL of these orders (none pending, every
  /// assignable order assigned to the same driver), else null.
  String? _soleDriver(List<Map<String, dynamic>> orders) {
    final a = orders.where(_assignable).toList();
    if (a.isEmpty || a.any((o) => o['status'] == 'pending')) return null;
    final ids = a.map((o) => o['driver_id'] as String?).toSet();
    return ids.length == 1 ? ids.first : null;
  }

  /// Button state for assigning [orders] to [driverId]:
  ///  - nothing chosen          -> "Assign", disabled
  ///  - already all with driver -> "Assigned", locked (disabled)
  ///  - some with another driver-> "Reassign to [name]", enabled
  ///  - otherwise (pending)     -> "Assign to [name]", enabled
  ({String text, bool locked, bool reassign}) _assignState(List<Map<String, dynamic>> orders, String? driverId) {
    if (driverId == null) return (text: 'Assign', locked: false, reassign: false);
    if (_soleDriver(orders) == driverId) return (text: 'Assigned', locked: true, reassign: false);
    final movesOthers = orders.any((o) => o['status'] == 'assigned' && o['driver_id'] != driverId);
    return movesOthers
        ? (text: 'Reassign to ${_driverName(driverId)}', locked: false, reassign: true)
        : (text: 'Assign to ${_driverName(driverId)}', locked: false, reassign: false);
  }

  Future<void> _assign({
    required List<Map<String, dynamic>> orders,
    required String driverId,
    required String label,
  }) async {
    final targets = orders.where(_assignable).toList();
    if (targets.isEmpty) {
      _snack('There are no orders to assign here.');
      return;
    }
    final reassigned = targets.where((o) => o['status'] == 'assigned' && o['driver_id'] != driverId).length;
    final gallons = targets.fold<int>(0, (s, o) => s + _gallons(o));

    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Assign deliveries?'),
        content: Text(
          'Assign ${targets.length} order${targets.length == 1 ? '' : 's'} ($gallons gal) in $label to ${_driverName(driverId)}?'
          '${reassigned > 0 ? '\n\n$reassigned of them are already assigned to someone else and will be moved.' : ''}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Assign')),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _busy = true);
    try {
      // Admins pass the order guard. The status filter skips orders that a
      // driver started or finished since this list was loaded.
      final rows = await _db
          .from('delivery_requests')
          .update({'driver_id': driverId, 'status': OrderStatus.assigned})
          .inFilter('id', targets.map((o) => o['id']).toList())
          .inFilter('status', [OrderStatus.pending, OrderStatus.assigned])
          .select('id');
      final saved = (rows as List).length;
      if (!mounted) return;
      if (saved == 0) {
        _snack('Nothing was saved. The orders may have changed. Pull to refresh and try again.', error: true);
      } else {
        _snack('$saved order${saved == 1 ? '' : 's'} assigned to ${_driverName(driverId)}.', success: true);
        setState(() {
          _selectAll = false;
          _groupDriver.clear();
        });
      }
    } on PostgrestException catch (e) {
      _snack('Could not assign: ${e.message}', error: true);
    } catch (e) {
      _snack('Could not assign: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String text, {bool success = false, bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: success ? const Color(0xFF10B981) : (error ? Colors.red.shade700 : null),
      content: Text(text),
    ));
  }

  InputDecoration _decoration(String label) => InputDecoration(
        labelText: label,
        isDense: true,
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      );

  Widget _driverDropdown({required String? value, required ValueChanged<String?> onChanged, String label = 'Choose driver'}) {
    return DropdownButtonFormField<String>(
      key: ValueKey('$label-$value-${_drivers.length}'),
      initialValue: _drivers.any((d) => d['id'] == value) ? value : null,
      isExpanded: true,
      decoration: _decoration(label),
      items: [
        for (final d in _drivers)
          DropdownMenuItem<String>(
            value: d['id'] as String,
            child: Text(((d['full_name'] as String?)?.trim().isNotEmpty ?? false) ? d['full_name'] as String : 'Driver',
                overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: _busy ? null : onChanged,
    );
  }

  Widget _statusPill(String status) {
    final assigned = status == 'assigned' || status == 'in_transit';
    final cancelled = status == 'cancelled';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: cancelled ? const Color(0xFFFEE2E2) : (assigned ? const Color(0xFFDCFCE7) : const Color(0xFFFEF3C7)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        status.replaceAll('_', ' ').toUpperCase(),
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: cancelled ? const Color(0xFFB91C1C) : (assigned ? const Color(0xFF15803D) : const Color(0xFFB45309)),
        ),
      ),
    );
  }

  /// Orders cancelled today (by the customer or the station), shown read-only
  /// so the admin can see that an order was cancelled instead of it just vanishing.
  bool _cancelledToday(Map<String, dynamic> r) {
    if (r['status'] != 'cancelled') return false;
    final t = DateTime.tryParse('${r['updated_at'] ?? r['requested_at']}')?.toLocal();
    final now = DateTime.now();
    return t != null && t.year == now.year && t.month == now.month && t.day == now.day;
  }

  Widget _cancelledCard(List<Map<String, dynamic>> orders) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Row(children: [
            const Icon(Icons.cancel_outlined, color: Color(0xFFB91C1C), size: 20),
            const SizedBox(width: 8),
            Text('Cancelled today (${orders.length})',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFFB91C1C))),
          ]),
        ),
        for (final o in orders) ...[
          _orderTile(o),
          if ((o['cancel_reason'] as String?)?.trim().isNotEmpty ?? false)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
              child: Text('Reason: ${o['cancel_reason']}',
                  style: const TextStyle(fontSize: 12, color: Color(0xFFB91C1C), fontStyle: FontStyle.italic)),
            ),
        ],
      ]),
    );
  }

  Widget _orderTile(Map<String, dynamic> req) {
    final cust = _customers[req['customer_id']];
    final name = (cust?['full_name'] as String?)?.trim().isNotEmpty ?? false ? cust!['full_name'] as String : 'Customer';
    final phone = (cust?['phone'] as String?) ?? '';
    final label = (_addresses[req['address_id']]?['label'] as String?) ?? 'Delivery address';
    final status = req['status'] as String;
    final driverId = req['driver_id'] as String?;
    final orderType = req['order_type'] == 'exchange' ? 'Exchange' : 'Refill';

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFF1F5F9)))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Color(0xFF1E293B)))),
          _statusPill(status),
        ]),
        const SizedBox(height: 3),
        Text('$label  -  ${_gallons(req)} gal ($orderType)', style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B))),
        if (phone.isNotEmpty) Text('Phone: $phone', style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
        if (driverId != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(children: [
              const Icon(Icons.local_shipping_outlined, size: 14, color: Color(0xFF15803D)),
              const SizedBox(width: 4),
              Text('Assigned to: ${_driverName(driverId)}', style: const TextStyle(fontSize: 12, color: Color(0xFF15803D), fontWeight: FontWeight.bold)),
            ]),
          ),
      ]),
    );
  }

  Widget _groupCard(String barangay, List<Map<String, dynamic>> orders) {
    final gallons = orders.fold<int>(0, (s, o) => s + _gallons(o));
    final pending = orders.where((o) => o['status'] == 'pending').length;
    final assigned = orders.where((o) => o['status'] == 'assigned').length;
    final inTransit = orders.where((o) => o['status'] == 'in_transit').length;
    final open = _expanded.contains(barangay);
    final chosen = _groupDriver[barangay];
    final canAssign = orders.any(_assignable);

    // Find currently assigned driver for this group if any
    final assignedOrders = orders.where((o) => o['driver_id'] != null).toList();
    final String? groupAssignedDriverId = assignedOrders.isNotEmpty ? assignedOrders.first['driver_id'] as String? : null;
    final String? effectiveDriverId = chosen ?? groupAssignedDriverId;

    final parts = [
      if (pending > 0) '$pending pending',
      if (assigned > 0) '$assigned assigned',
      if (inTransit > 0) '$inTransit on the way',
    ];

    // Locked "Assigned" once every order is with the shown driver;
    // picking a different driver unlocks it as "Reassign".
    final btn = _assignState(orders, effectiveDriverId);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: const [BoxShadow(color: Color(0x0A000000), blurRadius: 6, offset: Offset(0, 2))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          borderRadius: BorderRadius.vertical(top: const Radius.circular(16), bottom: Radius.circular(open ? 0 : 16)),
          onTap: () => setState(() => open ? _expanded.remove(barangay) : _expanded.add(barangay)),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
            decoration: BoxDecoration(
              color: const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.vertical(top: const Radius.circular(16), bottom: Radius.circular(open ? 0 : 16)),
            ),
            child: Row(children: [
              const Icon(Icons.location_city, color: Color(0xFF0284C7), size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(barangay, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF0F172A))),
                  Text('${orders.length} ${orders.length == 1 ? 'order' : 'orders'}  -  $gallons gal'
                      '${parts.isEmpty ? '' : '  -  ${parts.join(', ')}'}',
                      style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
                ]),
              ),
              IconButton(
                tooltip: open ? 'Hide orders' : 'Show orders',
                onPressed: () => setState(() => open ? _expanded.remove(barangay) : _expanded.add(barangay)),
                icon: AnimatedRotation(
                  turns: open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: const Icon(Icons.keyboard_arrow_down_rounded, size: 28, color: Color(0xFF0284C7)),
                ),
              ),
            ]),
          ),
        ),

        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: _selectAll
              ? const Row(children: [
                  Icon(Icons.check_circle, size: 18, color: Color(0xFF0284C7)),
                  SizedBox(width: 6),
                  Expanded(child: Text('Included in "Select All"', style: TextStyle(fontSize: 12.5, color: Color(0xFF0369A1), fontWeight: FontWeight.w600))),
                ])
              : !canAssign
                  ? Text(
                      effectiveDriverId != null ? 'Assigned to ${_driverName(effectiveDriverId)}' : 'Nothing left to assign in this barangay.',
                      style: const TextStyle(fontSize: 12.5, color: Color(0xFF15803D), fontWeight: FontWeight.bold),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _driverDropdown(
                          value: effectiveDriverId,
                          label: 'Assign $barangay to',
                          onChanged: (v) => setState(() => _groupDriver[barangay] = v),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 46,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: btn.reassign ? const Color(0xFFD97706) : const Color(0xFF0284C7),
                              // locked "Assigned": stays green so it reads as done, not as an error
                              disabledBackgroundColor: btn.locked ? const Color(0xFFDCFCE7) : null,
                              disabledForegroundColor: btn.locked ? const Color(0xFF15803D) : null,
                            ),
                            onPressed: (_busy || effectiveDriverId == null || btn.locked)
                                ? null
                                : () => _assign(orders: orders, driverId: effectiveDriverId, label: barangay),
                            icon: Icon(
                                btn.locked
                                    ? Icons.lock_outline
                                    : btn.reassign
                                        ? Icons.swap_horiz
                                        : Icons.person_add_alt_1,
                                size: 18),
                            label: Text(btn.text, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5)),
                          ),
                        ),
                      ],
                    ),
        ),

        if (open) ...orders.map(_orderTile),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: const AdminDrawer(selected: AdminNav.requests),
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Assign Deliveries'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              setState(() => _stream = _openStream());
              _loadDrivers();
            },
          ),
        ],
      ),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: _stream,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(child: Text("Couldn't load orders: ${friendlyError(snapshot.error)}"));
          }

          const openStatuses = ['pending', 'assigned', 'in_transit'];
          final open = (snapshot.data ?? []).where((r) => openStatuses.contains(r['status'])).toList();
          final cancelled = (snapshot.data ?? []).where(_cancelledToday).toList();
          _ensureDetails([...open, ...cancelled]);
          if (open.isEmpty) {
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Column(children: [
                    Icon(Icons.check_circle_outline, size: 64, color: Color(0xFF16A34A)),
                    SizedBox(height: 12),
                    Text('No open delivery requests!', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    Text('All customer orders have been completed.', style: TextStyle(color: Color(0xFF64748B))),
                  ]),
                ),
                if (cancelled.isNotEmpty) _cancelledCard(cancelled),
              ],
            );
          }

          final groups = <String, List<Map<String, dynamic>>>{};
          for (final r in open) {
            groups.putIfAbsent(_areaOf(r), () => []).add(r);
          }
          final names = groups.keys.toList()..sort();
          final assignableAll = open.where(_assignable).toList();
          final totalGallons = open.fold<int>(0, (s, o) => s + _gallons(o));

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // SELECT ALL
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: _selectAll ? const Color(0xFFE0F2FE) : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: _selectAll ? const Color(0xFF0284C7) : const Color(0xFFE2E8F0), width: _selectAll ? 1.5 : 1),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${open.length} open ${open.length == 1 ? 'order' : 'orders'}  -  $totalGallons gal',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        Text('${names.length} ${names.length == 1 ? 'barangay' : 'barangays'}',
                            style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                      ]),
                    ),
                    FilterChip(
                      avatar: Icon(
                        _selectAll ? Icons.check_box : Icons.select_all,
                        size: 18,
                        color: _selectAll ? Colors.white : Colors.black87,
                      ),
                      label: Text(
                        'Select All',
                        style: TextStyle(
                          color: _selectAll ? Colors.white : Colors.black87,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      selected: _selectAll,
                      selectedColor: const Color(0xFF0284C7),
                      backgroundColor: const Color(0xFFE2E8F0),
                      onSelected: _busy ? null : (v) => setState(() => _selectAll = v),
                    ),
                  ]),
                  if (_selectAll) ...[
                    const SizedBox(height: 12),
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(
                        child: _driverDropdown(
                          value: _allDriverId,
                          label: 'Assign ALL orders to',
                          onChanged: (v) => setState(() => _allDriverId = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Builder(builder: (context) {
                        final allBtn = _assignState(assignableAll, _allDriverId);
                        return SizedBox(
                          height: 46,
                          child: FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: allBtn.reassign ? const Color(0xFFD97706) : null,
                              disabledBackgroundColor: allBtn.locked ? const Color(0xFFDCFCE7) : null,
                              disabledForegroundColor: allBtn.locked ? const Color(0xFF15803D) : null,
                            ),
                            onPressed: (_busy || _allDriverId == null || assignableAll.isEmpty || allBtn.locked)
                                ? null
                                : () => _assign(orders: assignableAll, driverId: _allDriverId!, label: 'all barangays'),
                            child: _busy
                                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                : Text(
                                    _allDriverId == null
                                        ? 'Assign All'
                                        : allBtn.locked
                                            ? 'Assigned'
                                            : allBtn.reassign
                                                ? 'Reassign all to ${_driverName(_allDriverId)}'
                                                : 'Assign all to ${_driverName(_allDriverId)}',
                                    style: const TextStyle(fontWeight: FontWeight.bold)),
                          ),
                        );
                      }),
                    ]),
                  ] else
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('Tap "Select All" to give every order to one driver, or assign each barangay below.',
                          style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                    ),
                ]),
              ),
              const SizedBox(height: 16),
              for (final b in names) _groupCard(b, groups[b]!),
              if (cancelled.isNotEmpty) _cancelledCard(cancelled),
            ],
          );
        },
      ),
    );
  }
}
