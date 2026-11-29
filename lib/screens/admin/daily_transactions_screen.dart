import 'package:flutter/material.dart';
import 'admin_drawer.dart';
import '../../services/delivery_fee_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Admin screen for recording the day's water sales.
///
/// Delivered orders that haven't been turned into a transaction yet are
/// shown first ("Delivered orders to record") - these are real, already-
/// confirmed sales from the delivery flow, so they take priority over
/// anything typed in from scratch. Below that, admin can add a manual
/// transaction for a walk-in / cash sale, picking the customer from the
/// stored `profiles` list instead of retyping their details.
class DailyTransactionsScreen extends StatefulWidget {
  const DailyTransactionsScreen({super.key});

  @override
  State<DailyTransactionsScreen> createState() => _DailyTransactionsScreenState();
}

class _DailyTransactionsScreenState extends State<DailyTransactionsScreen> {
  static const double _purifiedPrice = 180.0;
  static const double _mineralPrice = 20.0;

  double _priceFor(String waterType) => waterType == 'mineral' ? _mineralPrice : _purifiedPrice;

  late final Stream<List<Map<String, dynamic>>> _ordersStream;
  late final Stream<List<Map<String, dynamic>>> _transactionsStream;
  List<Map<String, dynamic>> _customers = [];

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
  }

  Future<void> _loadCustomers() async {
    final response = await Supabase.instance.client
        .from('profiles')
        .select('id, full_name')
        .eq('role', 'customer');
    if (mounted) {
      setState(() => _customers = List<Map<String, dynamic>>.from(response));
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
      return (n != null && n.isNotEmpty) ? '$n (walk-in)' : 'Walk-in customer';
    }
    final match = _customers.where((c) => c['id'] == customerId);
    if (match.isEmpty) return customerId.substring(0, 8);
    final name = match.first['full_name'] as String?;
    return (name != null && name.trim().isNotEmpty) ? name : customerId.substring(0, 8);
  }

  Future<void> _recordFromOrder(Map<String, dynamic> order, double pricePerGallon) async {
    final gallons = (order['gallons_requested'] as num).toDouble();
    final fee = await DeliveryFeeService.fetch();
    await Supabase.instance.client.from('customer_transactions').insert({
      'customer_id': order['customer_id'],
      'delivery_request_id': order['id'],
      'transaction_date': _todayStr(),
      'gallons': gallons,
      'price_per_gallon': pricePerGallon,
      'delivery_fee_per_gallon': fee,
      'water_type': 'purified',
      'amount_paid': gallons * (pricePerGallon + fee), // cash on delivery, paid in full
      'status': 'paid',
      'payment_method': 'cod',
    });
    await _syncDailyAggregate(gallons);
  }

  /// Adds this delivery's gallons into today's `daily_transactions` row
  /// (creating it if it doesn't exist yet). That table is what the real
  /// LightGBM/XGBoost forecast model reads from (see
  /// wackysmart_forecast/backend/main.py) - without this, recorded
  /// deliveries would never actually reach the forecasting pipeline, and
  /// the model would keep predicting off old seeded history forever.
  Future<void> _syncDailyAggregate(double gallons) async {
    try {
      await Supabase.instance.client.rpc('upsert_daily_gallons', params: {
        'p_date': _todayStr(),
        'p_gallons': gallons,
      });
    } catch (e) {
      // Don't block the transaction record on this - surface it, but
      // the customer_transactions row (the source of truth for
      // sales record) is already saved either way.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Recorded, but forecast data sync failed: $e')),
        );
      }
    }
  }

  Future<void> _recordManual({
    required String customerId,
    required double gallons,
    required double pricePerGallon,
    required String waterType,
  }) async {
    final due = gallons * pricePerGallon;
    await Supabase.instance.client.from('customer_transactions').insert({
      'customer_id': customerId,
      'transaction_date': _todayStr(),
      'gallons': gallons,
      'price_per_gallon': pricePerGallon,
      'water_type': waterType,
      'amount_paid': due, // cash on delivery, paid in full
      'status': 'paid',
      'payment_method': 'cod',
    });
    await _syncDailyAggregate(gallons);
  }

  Future<void> _promptRecordFromOrder(Map<String, dynamic> order) async {
    final waterType = (order['water_type'] as String?) ?? 'purified';
    final priceController = TextEditingController(text: _priceFor(waterType).toStringAsFixed(2));
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Record transaction'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${order['gallons_requested']} gallons delivered - '
                '${waterType == 'mineral' ? 'Mineral' : 'Purified'} water'),
            Text('Customer: ${_nameFor(order['customer_id'] as String)}'),
            const SizedBox(height: 12),
            TextField(
              controller: priceController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Price per gallon (₱)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
        ],
      ),
    );
    if (confirmed == true) {
      final price = double.tryParse(priceController.text) ?? _priceFor(waterType);
      await _recordFromOrder(order, price);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Transaction recorded.')));
      }
    }
  }

  Future<void> _openManualEntryDialog() async {
    if (_customers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No customers found in profiles yet.')),
      );
      return;
    }
    String selectedCustomerId = _customers.first['id'] as String;
    String waterType = 'purified';
    final gallonsController = TextEditingController();
    final priceController = TextEditingController(text: _priceFor(waterType).toStringAsFixed(2));

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Add transaction'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<String>(
                  value: selectedCustomerId,
                  decoration: const InputDecoration(
                    labelText: 'Customer',
                    border: OutlineInputBorder(),
                  ),
                  items: _customers
                      .map((c) => DropdownMenuItem<String>(
                            value: c['id'] as String,
                            child: Text(_nameFor(c['id'] as String)),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => selectedCustomerId = v);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: gallonsController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Gallons',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: priceController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Price per gallon (₱)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final gallons = double.tryParse(gallonsController.text) ?? 0;
                if (gallons <= 0) return;
                final price = double.tryParse(priceController.text) ?? _priceFor(waterType);
                await _recordManual(
                  customerId: selectedCustomerId,
                  gallons: gallons,
                  pricePerGallon: price,
                  waterType: waterType,
                );
                if (dialogContext.mounted) Navigator.pop(dialogContext);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Records: tabs, newest first, edit and delete (with confirmation)
  // ------------------------------------------------------------------

  String _fmtNum(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
  String _money(num v) => '₱${v.toStringAsFixed(2)}';

  static const _monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  String _prettyDate(String iso) {
    final d = DateTime.tryParse(iso);
    return d == null ? iso : '${_monthNames[d.month - 1]} ${d.day}, ${d.year}';
  }

  double _totalOf(Map<String, dynamic> t) {
    final stored = t['total_amount'] as num?;
    if (stored != null) return stored.toDouble();
    final fee = (t['delivery_fee_per_gallon'] as num?)?.toDouble() ?? 0;
    return (t['gallons'] as num).toDouble() * ((t['price_per_gallon'] as num).toDouble() + fee);
  }

  /// Newest date first; within one day, the most recently recorded first.
  List<Map<String, dynamic>> _newestFirst(List<Map<String, dynamic>> rows) {
    final list = [...rows];
    list.sort((a, b) {
      final byDate = '${b['transaction_date']}'.compareTo('${a['transaction_date']}');
      if (byDate != 0) return byDate;
      return '${b['created_at']}'.compareTo('${a['created_at']}');
    });
    return list;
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
          title: const Text('Edit sale'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_nameFor(t['customer_id'] as String?, t['customer_name'] as String?),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              Text(_prettyDate('${t['transaction_date']}'), style: const TextStyle(fontSize: 12, color: Colors.black54)),
              const SizedBox(height: 14),
              if (isWalkIn) ...[
                TextField(
                  controller: nameC,
                  maxLength: 60,
                  decoration: const InputDecoration(labelText: 'Walk-in name', border: OutlineInputBorder(), counterText: ''),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: gallonsC,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: 'Gallons', border: const OutlineInputBorder(), errorText: gErr),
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
                  child: Text('Delivery fee stays at ${_money(fee)} per gallon.',
                      style: const TextStyle(fontSize: 12, color: Colors.black54)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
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
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    gallonsC.dispose();
    priceC.dispose();
    nameC.dispose();
    if (values == null || !mounted) return;

    final oldGallons = (t['gallons'] as num).toDouble();
    final oldPrice = (t['price_per_gallon'] as num).toDouble();
    final newTotal = values.gallons * (values.price + fee);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Are you sure?'),
        content: Text(
          'Save these changes?\n\n'
          'Gallons: ${_fmtNum(oldGallons)} → ${_fmtNum(values.gallons)}\n'
          'Price per gallon: ${_money(oldPrice)} → ${_money(values.price)}\n'
          'New total: ${_money(_totalOf(t))} → ${_money(newTotal)}\n\n'
          "The day's gallon total used for forecasting will be adjusted too.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No, go back')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes, save')),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await Supabase.instance.client.rpc('admin_update_transaction', params: {
        'p_id': t['id'],
        'p_gallons': values.gallons,
        'p_price_per_gallon': values.price,
        'p_customer_name': isWalkIn ? values.name : null,
      });
      _snack('Sale updated.', ok: true);
    } on PostgrestException catch (e) {
      _snack('Could not save: ${e.message}');
    } catch (e) {
      _snack('Could not save: $e');
    }
  }

  Future<void> _deleteTransaction(Map<String, dynamic> t) async {
    final name = _nameFor(t['customer_id'] as String?, t['customer_name'] as String?);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Are you sure?'),
        content: Text(
          'Delete this sale?\n\n'
          '$name\n'
          '${_fmtNum(t['gallons'] as num)} gal - ${_money(_totalOf(t))}\n'
          '${_prettyDate('${t['transaction_date']}')}\n\n'
          "This cannot be undone. The day's gallon total will be reduced too.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No, keep it')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Yes, delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await Supabase.instance.client.rpc('admin_delete_transaction', params: {'p_id': t['id']});
      _snack('Sale deleted.', ok: true);
    } on PostgrestException catch (e) {
      _snack('Could not delete: ${e.message}');
    } catch (e) {
      _snack('Could not delete: $e');
    }
  }

  Widget _recordCard(Map<String, dynamic> t) {
    final fee = (t['delivery_fee_per_gallon'] as num?)?.toDouble() ?? 0;
    final price = (t['price_per_gallon'] as num).toDouble();
    final name = _nameFor(t['customer_id'] as String?, t['customer_name'] as String?);
    final isWalkIn = t['customer_id'] == null;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(children: [
          Icon(isWalkIn ? Icons.directions_walk : Icons.check_circle, color: isWalkIn ? Colors.blueGrey : Colors.green),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 2),
              Text(
                '${_fmtNum(t['gallons'] as num)} gal @ ${_money(price)}${fee > 0 ? ' + ${_money(fee)} delivery' : ''}',
                style: const TextStyle(fontSize: 12.5, color: Colors.black87),
              ),
              Text('Total ${_money(_totalOf(t))} - cash, paid',
                  style: const TextStyle(fontSize: 12.5, color: Color(0xFF15803D), fontWeight: FontWeight.w600)),
            ]),
          ),
          IconButton(
            tooltip: 'Edit',
            icon: const Icon(Icons.edit_outlined, size: 21),
            onPressed: () => _editTransaction(t),
          ),
          IconButton(
            tooltip: 'Delete',
            icon: Icon(Icons.delete_outline, size: 21, color: Colors.red.shade600),
            onPressed: () => _deleteTransaction(t),
          ),
        ]),
      ),
    );
  }

  Widget _todayTab(List<Map<String, dynamic>> transactions, List<Map<String, dynamic>> pendingOrders) {
    final today = _newestFirst(transactions.where((t) => t['transaction_date'] == _todayStr()).toList());
    final totalGal = today.fold<double>(0, (s, t) => s + (t['gallons'] as num).toDouble());
    final totalCash = today.fold<double>(0, (s, t) => s + _totalOf(t));

    return ListView(
      padding: const EdgeInsets.only(bottom: 96, top: 8),
      children: [
        if (pendingOrders.isNotEmpty) ...[
          const _SectionHeader('Delivered orders to record'),
          ...pendingOrders.map((order) => Card(
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                color: Colors.amber.shade50,
                child: ListTile(
                  leading: const Icon(Icons.local_shipping_outlined),
                  title: Text('${order['gallons_requested']} gallons - order #${order['id']}'),
                  subtitle: Text(_nameFor(order['customer_id'] as String)),
                  trailing: FilledButton(onPressed: () => _promptRecordFromOrder(order), child: const Text('Record')),
                ),
              )),
        ],
        _SectionHeader("Today's records (${today.length})"),
        if (today.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text('${_fmtNum(totalGal)} gal  -  ${_money(totalCash)} collected',
                style: const TextStyle(fontSize: 12.5, color: Colors.black54)),
          ),
        if (today.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text('No sales recorded yet today.'),
          )
        else
          ...today.map(_recordCard),
      ],
    );
  }

  Widget _allTab(List<Map<String, dynamic>> transactions) {
    final all = _newestFirst(transactions);
    if (all.isEmpty) return const Center(child: Text('No sales recorded yet.'));

    // One header per day, newest day first
    final children = <Widget>[];
    String? currentDate;
    for (final t in all) {
      final date = '${t['transaction_date']}';
      if (date != currentDate) {
        currentDate = date;
        final dayRows = all.where((x) => '${x['transaction_date']}' == date).toList();
        final gal = dayRows.fold<double>(0, (s, x) => s + (x['gallons'] as num).toDouble());
        final cash = dayRows.fold<double>(0, (s, x) => s + _totalOf(x));
        children.add(Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Row(children: [
            Expanded(
              child: Text(date == _todayStr() ? 'Today - ${_prettyDate(date)}' : _prettyDate(date),
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
            ),
            Text('${dayRows.length} sale${dayRows.length == 1 ? '' : 's'}  -  ${_fmtNum(gal)} gal  -  ${_money(cash)}',
                style: const TextStyle(fontSize: 11.5, color: Colors.black54)),
          ]),
        ));
      }
      children.add(_recordCard(t));
    }
    return ListView(padding: const EdgeInsets.only(bottom: 96, top: 4), children: children);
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
            tabs: [Tab(text: "Today's Records"), Tab(text: 'All Records')],
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _openManualEntryDialog,
          icon: const Icon(Icons.add),
          label: const Text('Add transaction'),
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

                // Delivered orders with no sale recorded yet are shown first on the Today tab.
                final pendingOrders = (orderSnapshot.data ?? [])
                    .where((o) => o['status'] == 'delivered' && !recordedOrderIds.contains(o['id']))
                    .toList();

                return TabBarView(children: [
                  _todayTab(transactions, pendingOrders),
                  _allTab(transactions),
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
