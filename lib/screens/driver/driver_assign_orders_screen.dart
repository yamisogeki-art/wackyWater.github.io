import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';

class DriverAssignOrdersScreen extends StatefulWidget {
  final VoidCallback? onAssigned;
  const DriverAssignOrdersScreen({super.key, this.onAssigned});

  @override
  State<DriverAssignOrdersScreen> createState() => _DriverAssignOrdersScreenState();
}

class _DriverAssignOrdersScreenState extends State<DriverAssignOrdersScreen> {
  static const double _dailyCapGallons = 800;

  bool _loading = true;
  bool _assigning = false;
  String? _error;
  List<dynamic> _orders = [];
  Map<String, String> _names = {};
  final Set<dynamic> _selected = {};

  SupabaseClient get _db => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _gallonLabel(num qty) {
    final formatted = qty == qty.roundToDouble() ? qty.toInt().toString() : qty.toStringAsFixed(1);
    return '$formatted ${qty == 1 ? 'Gallon' : 'Gallons'}';
  }

  Map<String, dynamic> _asMap(dynamic item) => Map<String, dynamic>.from(item as Map);

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final raw = await _db
          .from('delivery_requests')
          .select('id, customer_id, gallons_requested, water_type, order_type, requested_at, '
          'customer_addresses(area, label)')
          .eq('status', 'pending')
          .isFilter('driver_id', null)
          .order('requested_at');

      final names = <String, String>{};
      try {
        final profiles = await _db.from('profiles').select('id, full_name').eq('role', 'customer');
        for (final item in profiles as List) {
          final p = _asMap(item);
          final n = (p['full_name'] as String?)?.trim();
          if (n != null && n.isNotEmpty) names[p['id'].toString()] = n;
        }
      } catch (_) {}

      if (!mounted) return;
      final orders = List<dynamic>.from(raw as List);
      setState(() {
        _orders = orders;
        _names = names;
        _selected.removeWhere((id) => !orders.any((o) => _asMap(o)['id'] == id));
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = "Couldn't load orders: $e";
        _loading = false;
      });
    }
  }

  double _gallons(Map<String, dynamic> o) => ((o['gallons_requested'] as num?) ?? 0).toDouble();

  double get _selectedGallons =>
      _orders.where((o) => _selected.contains(_asMap(o)['id'])).fold<double>(0, (s, o) => s + _gallons(_asMap(o)));

  String _areaOf(Map<String, dynamic> o) {
    final addr = o['customer_addresses'];
    final a = addr is Map ? (addr['area'] as String?)?.trim() : null;
    return (a == null || a.isEmpty) ? 'Unassigned area' : a;
  }

  String _nameOf(Map<String, dynamic> o) {
    final addr = o['customer_addresses'];
    final label = addr is Map ? addr['label'] as String? : null;
    return _names[o['customer_id']?.toString()] ?? label ?? 'Customer';
  }

  Future<void> _assign() async {
    final me = _db.auth.currentUser?.id;
    if (me == null || _selected.isEmpty) return;

    if (_selectedGallons > _dailyCapGallons) {
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Over the daily target'),
          content: Text(
            'You selected ${_gallonLabel(_selectedGallons)}, above the '
                '${_gallonLabel(_dailyCapGallons)} daily target. Assign anyway?',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Assign anyway')),
          ],
        ),
      );
      if (go != true) return;
    }

    final wanted = _selected.length;
    setState(() => _assigning = true);
    try {
      final won = await _db
          .from('delivery_requests')
          .update({'driver_id': me, 'status': 'assigned'})
          .inFilter('id', _selected.toList())
          .eq('status', 'pending')
          .isFilter('driver_id', null)
          .select('id');

      if (!mounted) return;
      final got = (won as List).length;
      final missed = wanted - got;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(missed == 0
            ? '$got ${got == 1 ? 'order' : 'orders'} assigned to you. Open Active Route to start.'
            : '$got assigned. $missed were already taken by someone else.'),
      ));
      _selected.clear();
      if (got > 0) widget.onAssigned?.call();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed to assign: $e')));
    } finally {
      if (mounted) setState(() => _assigning = false);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final byArea = <String, List<dynamic>>{};
    for (final item in _orders) {
      final o = _asMap(item);
      byArea.putIfAbsent(_areaOf(o), () => []).add(o);
    }
    final areas = byArea.keys.toList()..sort();

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Assign Orders'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _loading ? null : _load)],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
          : _orders.isEmpty
          ? const Center(child: Text('No unassigned orders right now.'))
          : RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          children: [
            for (final area in areas) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 6),
                child: Text(
                  '$area (${byArea[area]!.length})',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Color(0xFF475569)),
                ),
              ),
              ...byArea[area]!.map((item) {
                final o = _asMap(item);
                final id = o['id'];
                final g = _gallons(o);
                final type = o['water_type'] == 'mineral' ? 'Mineral' : 'Purified';
                final kind = o['order_type'] == 'exchange' ? 'Exchange' : 'Refill';
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: CheckboxListTile(
                    value: _selected.contains(id),
                    onChanged: _assigning
                        ? null
                        : (v) => setState(() => v == true ? _selected.add(id) : _selected.remove(id)),
                    title: Text(
                      '${_nameOf(o)} - ${_gallonLabel(g)}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text('$type - $kind'),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                );
              }),
            ],
          ],
        ),
      ),
      bottomNavigationBar: _orders.isEmpty
          ? null
          : SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: const BoxDecoration(
            color: Colors.white,
            boxShadow: [BoxShadow(color: Colors.black12, blurRadius: 8)],
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${_selected.length} selected - ${_gallonLabel(_selectedGallons)} / ${_gallonLabel(_dailyCapGallons)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: _selectedGallons > _dailyCapGallons ? Colors.red : const Color(0xFF1E293B),
                  ),
                ),
              ),
              FilledButton(
                onPressed: (_selected.isEmpty || _assigning) ? null : _assign,
                child: _assigning
                    ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
                    : const Text('Assign to me'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}