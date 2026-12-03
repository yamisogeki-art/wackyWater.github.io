import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/delivery_fee_service.dart';
import '../../utils/format.dart';
import 'admin_drawer.dart';

/// Admin screen for reviewing and editing driver-submitted water sales records.
/// Grouped into expandable Month, Day, and Driver sections with structured DataTable columns.
class DailyTransactionsScreen extends StatefulWidget {
  const DailyTransactionsScreen({super.key});

  @override
  State<DailyTransactionsScreen> createState() => _DailyTransactionsScreenState();
}

class _DailyTransactionsScreenState extends State<DailyTransactionsScreen> {
  static const double _purifiedPrice = 20.0;
  static const double _mineralPrice = 20.0;

  double _priceFor(String waterType) => waterType == 'mineral' ? _mineralPrice : _purifiedPrice;

  late final Stream<List<Map<String, dynamic>>> _ordersStream;
  late final Stream<List<Map<String, dynamic>>> _transactionsStream;
  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _driversList = [];

  // Collapsed sections tracking
  final Set<String> _collapsedMonths = {};
  final Set<String> _collapsedDays = {};
  final Set<String> _collapsedDriverGroups = {};

  // Metadata caches
  final Map<String, String> _profileNames = {};

  @override
  void initState() {
    super.initState();
    _ordersStream = Supabase.instance.client
        .from('delivery_requests')
        .stream(primaryKey: ['id'])
        .order('requested_at', ascending: false);

    _transactionsStream = Supabase.instance.client
        .from('customer_transactions')
        .stream(primaryKey: ['id'])
        .order('transaction_date', ascending: false);

    _loadCustomers();
    _loadDrivers();
  }

  Future<void> _loadCustomers() async {
    try {
      final response = await Supabase.instance.client
          .from('profiles')
          .select('id, full_name')
          .eq('role', 'customer');
      if (mounted) {
        setState(() {
          _customers = List<Map<String, dynamic>>.from(response);
          for (final c in _customers) {
            final id = c['id']?.toString();
            final name = c['full_name'] as String?;
            if (id != null && name != null && name.trim().isNotEmpty) {
              _profileNames[id] = name.trim();
            }
          }
        });
      }
    } catch (e) {
      debugPrint('Error loading customer profiles: $e');
    }
  }

  Future<void> _loadDrivers() async {
    try {
      final response = await Supabase.instance.client
          .from('profiles')
          .select('id, full_name')
          .eq('role', 'driver');
      if (mounted) {
        setState(() => _driversList = List<Map<String, dynamic>>.from(response));
      }
    } catch (e) {
      debugPrint('Error loading driver profiles: $e');
    }
  }

  String _todayStr() {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  String _nameFor(String? customerId, [String? walkInName]) {
    if (customerId == null) {
      final n = walkInName?.trim();
      return (n != null && n.isNotEmpty) ? '$n (Walk-in)' : 'Walk-in Customer';
    }
    final match = _customers.where((c) => c['id'] == customerId);
    if (match.isEmpty) return customerId.length > 8 ? customerId.substring(0, 8) : customerId;
    final name = match.first['full_name'] as String?;
    return (name != null && name.trim().isNotEmpty) ? name : (customerId.length > 8 ? customerId.substring(0, 8) : customerId);
  }

  String _driverNameFor(String? driverId) {
    if (driverId == null) return 'Unassigned Driver';
    final match = _driversList.where((d) => d['id'] == driverId);
    if (match.isEmpty) return 'Driver #${driverId.length > 8 ? driverId.substring(0, 8) : driverId}';
    final name = match.first['full_name'] as String?;
    return (name != null && name.trim().isNotEmpty) ? name.trim() : 'Driver';
  }

  Future<void> _recordFromOrder(Map<String, dynamic> order, double pricePerGallon) async {
    final gallons = (order['gallons_requested'] as num).toDouble();
    final fee = await DeliveryFeeService.fetch();
    final customerName = _nameFor(order['customer_id'] as String?);
    final finalTotal = gallons * (pricePerGallon + fee);

    await Supabase.instance.client.from('customer_transactions').insert({
      'customer_id': order['customer_id'],
      'customer_name': customerName,
      'delivery_request_id': order['id'],
      'transaction_date': _todayStr(),
      'gallons': gallons,
      'price_per_gallon': pricePerGallon,
      'delivery_fee_per_gallon': fee,
      'water_type': 'purified',
      'total_amount': finalTotal,
      'amount_paid': finalTotal,
      'status': 'paid',
      'payment_method': 'cod',
      'source_type': 'assigned_delivery',
    });
    await _syncDailyAggregate(gallons);
  }

  Future<void> _syncDailyAggregate(double gallons) async {
    try {
      await Supabase.instance.client.rpc('upsert_daily_gallons', params: {
        'p_date': _todayStr(),
        'p_gallons': gallons,
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Recorded, but forecast data sync failed: $e')),
        );
      }
    }
  }

  Future<void> _promptRecordFromOrder(Map<String, dynamic> order) async {
    final waterType = (order['water_type'] as String?) ?? 'purified';
    final gallons = (order['gallons_requested'] as num).toDouble();
    final customerName = _nameFor(order['customer_id'] as String?);
    final fee = await DeliveryFeeService.fetch();
    final pricePerGal = _priceFor(waterType);
    final totalAmount = gallons * (pricePerGal + fee);

    final now = DateTime.now();
    final dateStr = '${now.month}/${now.day}/${now.year}';
    final timeStr = formatTime12(now);

    final gallonsController = TextEditingController(text: _fmtNum(gallons));
    final priceController = TextEditingController(text: pricePerGal.toStringAsFixed(2));

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Record Delivery Order', style: TextStyle(fontWeight: FontWeight.bold)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _summaryField('Date & Time:', '$dateStr at $timeStr'),
              _summaryField('Customer Name:', customerName),
              _summaryField('Customer Type:', 'App Customer'),
              const SizedBox(height: 12),
              TextField(
                controller: gallonsController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Quantity (Gallons)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: priceController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Price per Gallon (₱)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Total Amount Paid: ${_money(totalAmount)} (Includes ${_money(fee)} delivery fee)',
                style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF15803D), fontSize: 13),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel', style: TextStyle(color: Colors.black54))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7), foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save Record', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final pr = double.tryParse(priceController.text) ?? pricePerGal;
      final gal = double.tryParse(gallonsController.text) ?? gallons;
      final finalTotal = gal * (pr + fee);

      await Supabase.instance.client.from('customer_transactions').insert({
        'customer_id': order['customer_id'],
        'customer_name': customerName,
        'delivery_request_id': order['id'],
        'transaction_date': _todayStr(),
        'gallons': gal,
        'price_per_gallon': pr,
        'delivery_fee_per_gallon': fee,
        'water_type': waterType,
        'total_amount': finalTotal,
        'amount_paid': finalTotal,
        'status': 'paid',
        'payment_method': 'cod',
        'source_type': 'assigned_delivery',
      });

      await _syncDailyAggregate(gal);

      if (mounted) {
        _snack('Delivery order recorded in sales history.', ok: true);
      }
    }
  }

  Widget _summaryField(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.0),
      child: Row(
        children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5, color: Color(0xFF64748B))),
          const SizedBox(width: 6),
          Expanded(child: Text(value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF0F172A)))),
        ],
      ),
    );
  }

  String _fmtNum(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
  String _money(num v) => '₱${v.toStringAsFixed(2)}';

  static const _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December'
  ];

  double _totalOf(Map<String, dynamic> t) {
    final stored = t['total_amount'] as num?;
    if (stored != null) return stored.toDouble();
    final fee = (t['delivery_fee_per_gallon'] as num?)?.toDouble() ?? 0;
    return (t['gallons'] as num).toDouble() * ((t['price_per_gallon'] as num).toDouble() + fee);
  }

  void _snack(String text, {bool ok = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: ok ? const Color(0xFF10B981) : Colors.red.shade700,
      content: Text(text),
    ));
  }

  Future<void> _editTransaction(Map<String, dynamic> t) async {
    final isWalkIn = t['customer_id'] == null;
    final gallonsC = TextEditingController(text: _fmtNum(t['gallons'] as num));
    final priceC = TextEditingController(text: (t['price_per_gallon'] as num).toStringAsFixed(2));
    final nameC = TextEditingController(text: (t['customer_name'] as String?) ?? '');
    final fee = (t['delivery_fee_per_gallon'] as num?)?.toDouble() ?? 0;
    String? gErr;
    String? pErr;

    final values = await showDialog<({double gallons, double price, String name})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Edit Driver Sales Record', style: TextStyle(fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_nameFor(t['customer_id'] as String?, t['customer_name'] as String?),
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              Text('${t['transaction_date']}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
              const SizedBox(height: 14),
              if (isWalkIn) ...[
                TextField(
                  controller: nameC,
                  maxLength: 60,
                  decoration: const InputDecoration(labelText: 'Walk-in customer name', border: OutlineInputBorder(), counterText: ''),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: gallonsC,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: 'Gallons requested', border: const OutlineInputBorder(), errorText: gErr),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: priceC,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: 'Price per gallon (₱)', border: const OutlineInputBorder(), errorText: pErr),
              ),
              if (fee > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Delivery fee: ${_money(fee)} per gallon.',
                      style: const TextStyle(fontSize: 12, color: Colors.black54)),
                ),
            ]),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7), foregroundColor: Colors.white),
              onPressed: () {
                final g = double.tryParse(gallonsC.text.trim());
                final pr = double.tryParse(priceC.text.trim());
                setDialog(() {
                  gErr = (g == null || g <= 0) ? 'Enter gallons above 0' : null;
                  pErr = (pr == null || pr <= 0) ? 'Enter a price above 0' : null;
                });
                if (gErr == null && pErr == null) {
                  Navigator.pop(dialogContext, (gallons: g!, price: pr!, name: nameC.text.trim()));
                }
              },
              child: const Text('Save Changes', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
    gallonsC.dispose();
    priceC.dispose();
    nameC.dispose();
    if (values == null || !mounted) return;

    final newTotal = values.gallons * (values.price + fee);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Confirm Changes'),
        content: Text('Save these changes to sales record? New total: ${_money(newTotal)}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Go back')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7), foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Yes, Save'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await Supabase.instance.client.from('customer_transactions').update({
        'gallons': values.gallons,
        'price_per_gallon': values.price,
        'total_amount': newTotal,
        'amount_paid': newTotal,
        if (isWalkIn && values.name.isNotEmpty) 'customer_name': values.name,
      }).eq('id', t['id']);

      _snack('Sales record updated.', ok: true);
    } catch (e) {
      _snack('Could not save: $e');
    }
  }

  Future<void> _deleteTransaction(Map<String, dynamic> t) async {
    final name = _nameFor(t['customer_id'] as String?, t['customer_name'] as String?);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete Sales Record?'),
        content: Text(
          'Delete this sale record?\n\n'
          '$name\n'
          '${_fmtNum(t['gallons'] as num)} gal - ${_money(_totalOf(t))}\n'
          '${t['transaction_date']}\n\n'
          "This action cannot be undone.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete Record', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await Supabase.instance.client.from('customer_transactions').delete().eq('id', t['id']);
      _snack('Sales record deleted.', ok: true);
    } catch (e) {
      _snack('Could not delete: $e');
    }
  }

  // ---- Record DataTable for Day Section ----
  Widget _buildDayDataTable(List<Map<String, dynamic>> dayRecords) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowHeight: 38,
        dataRowMinHeight: 42,
        dataRowMaxHeight: 48,
        headingRowColor: WidgetStateProperty.all(const Color(0xFFE2E8F0)),
        columnSpacing: 16,
        horizontalMargin: 12,
        columns: const [
          DataColumn(label: Text('Date', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
          DataColumn(label: Text('Time', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
          DataColumn(label: Text('Quantity', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
          DataColumn(label: Text('Total Amount Paid', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
          DataColumn(label: Text('Barangay / Location', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
          DataColumn(label: Text('Gallon Type', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
          DataColumn(label: Text('Customer Type', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
          DataColumn(label: Text('Name', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
          DataColumn(label: Text('Actions', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
        ],
        rows: dayRecords.map((t) {
          final dateRaw = t['transaction_date'] ?? t['created_at'];
          DateTime dateVal = DateTime.now();
          if (dateRaw != null) {
            dateVal = DateTime.tryParse(dateRaw.toString()) ?? DateTime.now();
          }

          final dateFormatted = '${dateVal.month}/${dateVal.day}/${dateVal.year}';
          final timeFormatted = formatTime12(dateVal);

          final customerId = t['customer_id']?.toString();
          final rawName = t['customer_name']?.toString();
          final name = (rawName != null && rawName.trim().isNotEmpty)
              ? rawName.trim()
              : _nameFor(customerId);

          final isWalkIn = customerId == null;
          final customerType = isWalkIn ? 'Walk-in' : 'App Customer';

          final rawOrderType = t['order_type']?.toString() ?? 'refill';
          final gallonType = rawOrderType == 'exchange' ? 'Exchange' : 'Refill';

          String location = t['location'] ?? t['address_line'] ?? t['area'] ?? '';
          if (location.isEmpty) location = 'Tungawan';

          final gallonsNum = (t['gallons'] as num?)?.toDouble() ?? 0.0;
          final totalPaid = _totalOf(t);

          return DataRow(
            cells: [
              DataCell(Text(dateFormatted, style: const TextStyle(fontSize: 11.5, color: Color(0xFF0F172A)))),
              DataCell(Text(timeFormatted, style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)))),
              DataCell(Text('${_fmtNum(gallonsNum)} Gal', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
              DataCell(Text(_money(totalPaid), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: Color(0xFF15803D)))),
              DataCell(Text(location, style: const TextStyle(fontSize: 11.5, color: Color(0xFF334155)))),
              DataCell(Text(gallonType, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: Color(0xFF0284C7)))),
              DataCell(
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: isWalkIn ? const Color(0xFFFEF3C7) : const Color(0xFFE0F2FE),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    customerType,
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: isWalkIn ? const Color(0xFFB45309) : const Color(0xFF0369A1)),
                  ),
                ),
              ),
              DataCell(Text(name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Color(0xFF0F172A)))),
              DataCell(
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      icon: const Icon(Icons.edit_outlined, size: 18, color: Color(0xFF0284C7)),
                      onPressed: () => _editTransaction(t),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                      onPressed: () => _deleteTransaction(t),
                    ),
                  ],
                ),
              ),
            ],
          );
        }).toList(),
      ),
    );
  }

  Widget _todayTab(List<Map<String, dynamic>> transactions, List<Map<String, dynamic>> pendingOrders) {
    final today = transactions.where((t) => t['transaction_date'] == _todayStr()).toList();

    // Group today's transactions by driver
    final Map<String, List<Map<String, dynamic>>> driverGroups = {};
    for (final t in today) {
      final driverId = t['driver_id']?.toString();
      final driverName = _driverNameFor(driverId);
      driverGroups.putIfAbsent(driverName, () => []).add(t);
    }

    final totalGal = today.fold<double>(0, (s, t) => s + (t['gallons'] as num).toDouble());
    final totalCash = today.fold<double>(0, (s, t) => s + _totalOf(t));

    return ListView(
      padding: const EdgeInsets.only(bottom: 24, top: 8),
      children: [
        if (pendingOrders.isNotEmpty) ...[
          const _SectionHeader('Delivered Orders Ready to Record'),
          ...pendingOrders.map((order) {
            final custName = _nameFor(order['customer_id'] as String?);
            final gal = (order['gallons_requested'] as num?)?.toDouble() ?? 0.0;
            const fee = 5.0;
            final totalAmt = gal * (20.0 + fee);
            final now = DateTime.now();

            return Card(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              color: Colors.amber.shade50,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: ListTile(
                leading: const Icon(Icons.local_shipping_outlined, color: Colors.amber, size: 28),
                title: Text('$custName • ${_fmtNum(gal)} Gal (${order['water_type'] ?? 'Purified'})', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                subtitle: Text('Order #${order['id']} • App Customer • ${_money(totalAmt)} • ${now.month}/${now.day}/${now.year}'),
                trailing: ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7), foregroundColor: Colors.white),
                  onPressed: () => _promptRecordFromOrder(order),
                  child: const Text('Record'),
                ),
              ),
            );
          }),
        ],

        _SectionHeader("Today's Driver Records (${today.length} Sales • ${_fmtNum(totalGal)} Gal • ${_money(totalCash)})"),

        if (today.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Text('No driver sales recorded yet today.'),
          )
        else
          ...driverGroups.entries.map((entry) {
            final driverName = entry.key;
            final driverRecords = entry.value;
            final isCollapsed = _collapsedDriverGroups.contains(driverName);
            final dGal = driverRecords.fold<double>(0, (s, t) => s + (t['gallons'] as num).toDouble());
            final dCash = driverRecords.fold<double>(0, (s, t) => s + _totalOf(t));

            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFCBD5E1)),
                boxShadow: const [BoxShadow(color: Color(0x0A000000), blurRadius: 6, offset: Offset(0, 2))],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Driver Group Header with Expand/Minimize Toggle
                  InkWell(
                    borderRadius: BorderRadius.vertical(top: const Radius.circular(14), bottom: Radius.circular(isCollapsed ? 14 : 0)),
                    onTap: () {
                      setState(() {
                        if (isCollapsed) {
                          _collapsedDriverGroups.remove(driverName);
                        } else {
                          _collapsedDriverGroups.add(driverName);
                        }
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.vertical(top: const Radius.circular(14), bottom: Radius.circular(isCollapsed ? 14 : 0)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.person_pin, color: Colors.white, size: 22),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(driverName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.white)),
                                Text('${driverRecords.length} Sales • ${_fmtNum(dGal)} Gal • ${_money(dCash)}', style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8))),
                              ],
                            ),
                          ),
                          Icon(
                            isCollapsed ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_up_rounded,
                            color: Colors.white,
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Driver Records Table
                  if (!isCollapsed)
                    _buildDayDataTable(driverRecords),
                ],
              ),
            );
          }),
      ],
    );
  }

  // ---- Organized Records Table: Grouped by Month & Day (Latest to Oldest) ----
  Widget _allRecordsTab(List<Map<String, dynamic>> transactions) {
    if (transactions.isEmpty) return const Center(child: Text('No sales records found.'));

    final Map<String, List<Map<String, dynamic>>> monthGroups = {};
    for (final t in transactions) {
      final dateStr = (t['transaction_date'] ?? t['created_at'])?.toString() ?? _todayStr();
      final dt = DateTime.tryParse(dateStr) ?? DateTime.now();
      final monthKey = '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
      monthGroups.putIfAbsent(monthKey, () => []).add(t);
    }

    final sortedMonthKeys = monthGroups.keys.toList()
      ..sort((a, b) => b.compareTo(a));

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      itemCount: sortedMonthKeys.length,
      itemBuilder: (context, mIdx) {
        final monthKey = sortedMonthKeys[mIdx];
        final monthRecords = monthGroups[monthKey]!;
        final dtMonth = DateTime.tryParse('$monthKey-01') ?? DateTime.now();
        final monthName = '${_monthNames[dtMonth.month - 1]} ${dtMonth.year}';

        final isMonthCollapsed = _collapsedMonths.contains(monthKey);

        final monthTotalGal = monthRecords.fold<double>(0, (s, t) => s + (t['gallons'] as num).toDouble());
        final monthTotalCash = monthRecords.fold<double>(0, (s, t) => s + _totalOf(t));

        final Map<String, List<Map<String, dynamic>>> dayGroups = {};
        for (final t in monthRecords) {
          final dateStr = (t['transaction_date'] ?? t['created_at'])?.toString() ?? _todayStr();
          final dayKey = dateStr.length >= 10 ? dateStr.substring(0, 10) : dateStr;
          dayGroups.putIfAbsent(dayKey, () => []).add(t);
        }

        final sortedDayKeys = dayGroups.keys.toList()
          ..sort((a, b) => b.compareTo(a));

        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFCBD5E1)),
            boxShadow: const [BoxShadow(color: Color(0x0A000000), blurRadius: 6, offset: Offset(0, 2))],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ---- MONTH SECTION HEADER & EXPAND/MINIMIZE BUTTON ----
              InkWell(
                borderRadius: BorderRadius.vertical(top: const Radius.circular(16), bottom: Radius.circular(isMonthCollapsed ? 16 : 0)),
                onTap: () {
                  setState(() {
                    if (isMonthCollapsed) {
                      _collapsedMonths.remove(monthKey);
                    } else {
                      _collapsedMonths.add(monthKey);
                    }
                  });
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF03223F),
                    borderRadius: BorderRadius.vertical(top: const Radius.circular(16), bottom: Radius.circular(isMonthCollapsed ? 16 : 0)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.calendar_month, color: Colors.white, size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              monthName,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${monthRecords.length} Records • ${_fmtNum(monthTotalGal)} Gal • ${_money(monthTotalCash)}',
                              style: const TextStyle(fontSize: 11.5, color: Color(0xFF9FB6D6), fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        isMonthCollapsed ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_up_rounded,
                        color: Colors.white,
                        size: 28,
                      ),
                    ],
                  ),
                ),
              ),

              // ---- DAYS & RECORDS WITHIN MONTH ----
              if (!isMonthCollapsed)
                ...sortedDayKeys.map((dayKey) {
                  final dayRecords = dayGroups[dayKey]!;
                  final dtDay = DateTime.tryParse(dayKey) ?? DateTime.now();
                  final dayFormatted = '${_monthNames[dtDay.month - 1]} ${dtDay.day}, ${dtDay.year}';
                  final isDayCollapsed = _collapsedDays.contains(dayKey);

                  final dayTotalGal = dayRecords.fold<double>(0, (s, t) => s + (t['gallons'] as num).toDouble());
                  final dayTotalCash = dayRecords.fold<double>(0, (s, t) => s + _totalOf(t));

                  return Container(
                    decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ---- DAY SECTION HEADER & EXPAND/MINIMIZE BUTTON ----
                        InkWell(
                          onTap: () {
                            setState(() {
                              if (isDayCollapsed) {
                                _collapsedDays.remove(dayKey);
                              } else {
                                _collapsedDays.add(dayKey);
                              }
                            });
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                            color: const Color(0xFFF1F5F9),
                            child: Row(
                              children: [
                                const Icon(Icons.today, size: 18, color: Color(0xFF0284C7)),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    dayKey == _todayStr() ? 'Today - $dayFormatted' : dayFormatted,
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: Color(0xFF0F172A)),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFE0F2FE),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    '${dayRecords.length} Sales • ${_fmtNum(dayTotalGal)} Gal • ${_money(dayTotalCash)}',
                                    style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Color(0xFF0369A1)),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Icon(
                                  isDayCollapsed ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_up_rounded,
                                  color: const Color(0xFF0284C7),
                                  size: 22,
                                ),
                              ],
                            ),
                          ),
                        ),

                        // ---- RECORDS DATA TABLE FOR THIS DAY ----
                        if (!isDayCollapsed)
                          _buildDayDataTable(dayRecords),
                      ],
                    ),
                  );
                }),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        drawer: const AdminDrawer(selected: AdminNav.sales),
        appBar: AppBar(
          title: const Text('Sales records'),
          bottom: const TabBar(
            labelColor: Colors.white,
            unselectedLabelColor: Color(0xFF94A3B8),
            indicatorColor: Colors.white,
            indicatorWeight: 3,
            labelStyle: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            tabs: [
              Tab(text: "Today's Records"),
              Tab(text: 'All Records (Organized Table)'),
            ],
          ),
        ),
        body: StreamBuilder<List<Map<String, dynamic>>>(
          stream: _ordersStream,
          builder: (context, orderSnapshot) {
            return StreamBuilder<List<Map<String, dynamic>>>(
              stream: _transactionsStream,
              builder: (context, txSnapshot) {
                if (orderSnapshot.connectionState == ConnectionState.waiting ||
                    txSnapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                final transactions = txSnapshot.data ?? [];
                final recordedOrderIds = transactions
                    .where((t) => t['delivery_request_id'] != null)
                    .map((t) => t['delivery_request_id'])
                    .toSet();

                final pendingOrders = (orderSnapshot.data ?? [])
                    .where((o) => o['status'] == 'delivered' && !recordedOrderIds.contains(o['id']))
                    .toList();

                return TabBarView(children: [
                  _todayTab(transactions, pendingOrders),
                  _allRecordsTab(transactions),
                ]);
              },
            );
          },
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
      ),
    );
  }
}
