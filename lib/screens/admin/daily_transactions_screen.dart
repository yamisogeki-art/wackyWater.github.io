import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/service_areas.dart';
import '../../services/delivery_fee_service.dart';
import '../../utils/format.dart';
import 'admin_drawer.dart';

/// Admin screen for reviewing and editing driver-submitted water sales records
/// and managing historical gallon logs in `gallon_logs`.
class DailyTransactionsScreen extends StatefulWidget {
  const DailyTransactionsScreen({super.key});

  @override
  State<DailyTransactionsScreen> createState() => _DailyTransactionsScreenState();
}

class _DailyTransactionsScreenState extends State<DailyTransactionsScreen> {
  static const double _purifiedPrice = 20.0;
  static const double _mineralPrice = 20.0;

  double _priceFor(String waterType) => waterType == 'mineral' ? _mineralPrice : _purifiedPrice;

  late final Stream<List> _ordersStream;
  late final Stream<List> _transactionsStream;
  late final Stream<List> _gallonLogsStream;
  List _customers = [];
  List _driversList = [];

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

    _gallonLogsStream = Supabase.instance.client
        .from('gallon_logs')
        .stream(primaryKey: ['id'])
        .order('log_date', ascending: false);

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
          _customers = List.from(response);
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
        setState(() => _driversList = List.from(response));
      }
    } catch (e) {
      debugPrint('Error loading driver profiles: $e');
    }
  }

  Future<double> _resolveFee(String? area) async {
    try {
      final dynamic svc = DeliveryFeeService;
      final rates = await svc.fetchRates();
      final norm = (area ?? '').toLowerCase();
      if (norm.contains('ipil')) return (rates.ipilTier as num).toDouble();
      if (norm.contains('lim') || norm.contains('roseller')) {
        return (rates.rtLimTier as num).toDouble();
      }
      return (rates.baseTier as num).toDouble();
    } catch (_) {
      return 5.0;
    }
  }

  String _todayStr() {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  String _fmtPickerDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';

  String _nameFor(String? customerId, [String? walkInName]) {
    if (customerId == null) {
      final n = walkInName?.trim();
      return (n != null && n.isNotEmpty) ? '$n (Walk-in)' : 'Walk-in Customer';
    }
    final match = _customers.where((c) => c['id'] == customerId);
    if (match.isEmpty) return customerId.length > 8 ? customerId.substring(0, 8) : customerId;
    final name = match.first['full_name'] as String?;
    return (name != null && name.trim().isNotEmpty)
        ? name
        : (customerId.length > 8 ? customerId.substring(0, 8) : customerId);
  }

  String _driverNameFor(String? driverId) {
    if (driverId == null) return 'Unassigned Driver';
    final match = _driversList.where((d) => d['id'] == driverId);
    if (match.isEmpty) return 'Driver #${driverId.length > 8 ? driverId.substring(0, 8) : driverId}';
    final name = match.first['full_name'] as String?;
    return (name != null && name.trim().isNotEmpty) ? name.trim() : 'Driver';
  }

  Future<void> _syncDailyAggregate(double gallons) async {
    try {
      final today = _todayStr();
      final existing = await Supabase.instance.client
          .from('daily_transactions')
          .select('id, gallons_dispensed')
          .eq('transaction_date', today)
          .eq('source', 'customer_transactions')
          .maybeSingle();

      if (existing != null) {
        final currentGal = (existing['gallons_dispensed'] as num?)?.toDouble() ?? 0.0;
        await Supabase.instance.client
            .from('daily_transactions')
            .update({'gallons_dispensed': currentGal + gallons})
            .eq('id', existing['id']);
      } else {
        await Supabase.instance.client.from('daily_transactions').insert({
          'transaction_date': today,
          'gallons_dispensed': gallons,
          'source': 'customer_transactions',
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Recorded, but daily aggregate sync note: $e')),
        );
      }
    }
  }

  Future<void> _promptRecordFromOrder(Map<String, dynamic> order) async {
    final waterType = (order['water_type'] as String?) ?? 'purified';
    final gallons = (order['gallons_requested'] as num).toDouble();
    final customerName = _nameFor(
      order['customer_id'] as String?,
      order['customer_name'] as String?,
    );
    final area = (order['area'] as String?) ?? 'Tungawan';
    final fee = await _resolveFee(area);
    final pricePerGal = _priceFor(waterType);
    final totalAmount = gallons * (pricePerGal + fee);

    final now = DateTime.now();
    final dateStr = '${now.month}/${now.day}/${now.year}';
    final timeStr = formatTime12(now);

    final gallonsController = TextEditingController(text: _fmtNum(gallons));
    final priceController = TextEditingController(text: pricePerGal.toStringAsFixed(2));

    if (!mounted) return;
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
              _summaryField('Area:', area),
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
                'Total Amount Paid: ${_money(totalAmount)} (Includes ${_money(fee)}/gal delivery fee)',
                style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF15803D), fontSize: 13),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7), foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save Record', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    final pr = double.tryParse(priceController.text) ?? pricePerGal;
    final gal = double.tryParse(gallonsController.text) ?? gallons;
    gallonsController.dispose();
    priceController.dispose();

    if (confirmed == true) {
      final finalTotal = gal * (pr + fee);

      await Supabase.instance.client.from('customer_transactions').insert({
        'customer_id': order['customer_id'],
        'customer_name': customerName,
        'delivery_request_id': order['id'],
        'driver_id': order['driver_id'],
        'driver_name': order['driver_name'],
        'area': area,
        'location': area,
        'order_type': order['order_type'] ?? 'refill',
        'transaction_date': _todayStr(),
        'gallons': gal,
        'price_per_gallon': pr,
        'delivery_fee_per_gallon': fee,
        'water_type': waterType,
        'total_amount': finalTotal,
        'amount': finalTotal,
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
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  double _totalOf(Map<String, dynamic> t) {
    final stored = t['total_amount'] as num?;
    if (stored != null) return stored.toDouble();
    final fee = (t['delivery_fee_per_gallon'] as num?)?.toDouble() ?? 0;
    return (t['gallons'] as num).toDouble() * ((t['price_per_gallon'] as num).toDouble() + fee);
  }

  double _logGallons(Map<String, dynamic> row) =>
      (row['gallons'] as num?)?.toDouble() ?? 0.0;

  double _logAmountPhp(Map<String, dynamic> row) {
    final stored = row['amount_php'] as num?;
    if (stored != null) return stored.toDouble();
    final gal = _logGallons(row);
    final price = (row['price'] as num?)?.toDouble() ?? _purifiedPrice;
    return gal * price;
  }

  void _snack(String text, {bool ok = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: ok ? const Color(0xFF10B981) : Colors.red.shade700,
      content: Text(text),
    ));
  }

  Future<String?> _pickServiceArea(BuildContext context, String currentValue) async {
    final areas = List<String>.from(serviceableAreas)..sort();
    String query = '';

    return showDialog<String>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final filtered = areas
              .where((a) => a.toLowerCase().contains(query.trim().toLowerCase()))
              .toList();

          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Text('Select Area / Barangay', style: TextStyle(fontWeight: FontWeight.bold)),
            content: SizedBox(
              width: double.maxFinite,
              height: 360,
              child: Column(
                children: [
                  TextField(
                    autofocus: true,
                    decoration: const InputDecoration(
                      hintText: 'Search barangay or area...',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (val) => setModalState(() => query = val),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: filtered.isEmpty
                        ? const Center(child: Text('No matching area found.'))
                        : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, idx) {
                        final areaName = filtered[idx];
                        final isSelected =
                            areaName.toLowerCase() == currentValue.trim().toLowerCase();
                        return ListTile(
                          dense: true,
                          title: Text(
                            areaName,
                            style: TextStyle(
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                              color: isSelected ? const Color(0xFF0284C7) : null,
                            ),
                          ),
                          trailing: isSelected
                              ? const Icon(Icons.check, color: Color(0xFF0284C7))
                              : null,
                          onTap: () => Navigator.pop(dialogCtx, areaName),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _addGallonLog() async {
    DateTime selectedDate = DateTime.now();
    final gallonsC = TextEditingController();
    final priceC = TextEditingController(text: _purifiedPrice.toStringAsFixed(2));
    final areaC = TextEditingController();
    final labelC = TextEditingController();
    String? selectedDriverId = _driversList.isNotEmpty
        ? _driversList.first['id']?.toString()
        : null;

    String? gErr;
    String? pErr;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialog) {
          final gVal = double.tryParse(gallonsC.text.trim()) ?? 0.0;
          final pVal = double.tryParse(priceC.text.trim()) ?? 0.0;
          final previewTotal = gVal * pVal;

          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Text('Add Gallon Log', style: TextStyle(fontWeight: FontWeight.bold)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.calendar_today, color: Color(0xFF0284C7)),
                    title: const Text('Log Date', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                    subtitle: Text(
                      _fmtPickerDate(selectedDate),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Color(0xFF0F172A)),
                    ),
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: selectedDate,
                        firstDate: DateTime(2024, 1, 1),
                        lastDate: DateTime(2030, 12, 31),
                      );
                      if (picked != null) {
                        setDialog(() => selectedDate = picked);
                      }
                    },
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: labelC,
                    decoration: const InputDecoration(
                      labelText: 'Customer Label',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: areaC,
                          decoration: const InputDecoration(
                            labelText: 'Area / Barangay',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final chosen = await _pickServiceArea(context, areaC.text);
                          if (chosen != null) {
                            setDialog(() => areaC.text = chosen);
                          }
                        },
                        icon: const Icon(Icons.map_outlined, size: 18),
                        label: const Text('Select Area'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: gallonsC,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setDialog(() {}),
                    decoration: InputDecoration(
                      labelText: 'Gallons',
                      border: const OutlineInputBorder(),
                      isDense: true,
                      errorText: gErr,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: priceC,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setDialog(() {}),
                    decoration: InputDecoration(
                      labelText: 'Price per Gallon (₱)',
                      border: const OutlineInputBorder(),
                      isDense: true,
                      errorText: pErr,
                    ),
                  ),
                  if (_driversList.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: selectedDriverId,
                      decoration: const InputDecoration(
                        labelText: 'Driver (Optional)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem<String>(
                          value: null,
                          child: Text('None / Unassigned'),
                        ),
                        ..._driversList.map((d) {
                          final id = d['id']?.toString();
                          final name = (d['full_name'] as String?)?.trim();
                          return DropdownMenuItem<String>(
                            value: id,
                            child: Text((name != null && name.isNotEmpty) ? name : 'Driver'),
                          );
                        }),
                      ],
                      onChanged: (val) => setDialog(() => selectedDriverId = val),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    'Amount (₱): ${_money(previewTotal)}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13.5,
                      color: Color(0xFF15803D),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF0284C7)),
                onPressed: () {
                  final g = double.tryParse(gallonsC.text.trim());
                  final p = double.tryParse(priceC.text.trim());
                  setDialog(() {
                    gErr = (g == null || g <= 0) ? 'Enter gallons above 0' : null;
                    pErr = (p == null || p <= 0) ? 'Enter price above 0' : null;
                  });
                  if (gErr == null && pErr == null) {
                    Navigator.pop(dialogContext, true);
                  }
                },
                child: const Text('Add Record'),
              ),
            ],
          );
        },
      ),
    );

    final g = double.tryParse(gallonsC.text.trim());
    final p = double.tryParse(priceC.text.trim());
    final areaText = areaC.text.trim();
    final labelText = labelC.text.trim();

    gallonsC.dispose();
    priceC.dispose();
    areaC.dispose();
    labelC.dispose();

    if (saved != true || !mounted || g == null || p == null) return;

    final amountPhp = g * p;

    try {
      await Supabase.instance.client.from('gallon_logs').insert({
        'log_date': _fmtPickerDate(selectedDate),
        'gallons': g,
        'price': p,
        'amount_php': amountPhp,
        'area': areaText.isEmpty ? null : areaText,
        'customer_label': labelText.isEmpty ? null : labelText,
        'driver_id': selectedDriverId,
      });
      _snack('Added gallon log record.', ok: true);
    } catch (e) {
      _snack('Failed to add gallon log: $e');
    }
  }

  Future<void> _editGallonLog(Map<String, dynamic> row) async {
    final gallonsC = TextEditingController(text: _fmtNum(_logGallons(row)));
    final priceC = TextEditingController(
      text: ((row['price'] as num?)?.toDouble() ?? _purifiedPrice).toStringAsFixed(2),
    );
    final labelC = TextEditingController(text: (row['customer_label'] as String?) ?? '');
    final areaC = TextEditingController(text: (row['area'] as String?) ?? '');
    String? gErr;
    String? pErr;

    final values = await showDialog<({double gallons, double price, String label, String area})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Edit Gallon Log', style: TextStyle(fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: labelC,
                  decoration: const InputDecoration(
                    labelText: 'Customer / Label',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: areaC,
                        decoration: const InputDecoration(
                          labelText: 'Area / Barangay',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final chosen = await _pickServiceArea(context, areaC.text);
                        if (chosen != null) {
                          setDialog(() => areaC.text = chosen);
                        }
                      },
                      icon: const Icon(Icons.map_outlined, size: 18),
                      label: const Text('Select Area'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: gallonsC,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Gallons',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    errorText: gErr,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: priceC,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Price per gallon (₱)',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    errorText: pErr,
                  ),
                ),
              ],
            ),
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
                  Navigator.pop(dialogContext, (
                  gallons: g!,
                  price: pr!,
                  label: labelC.text.trim(),
                  area: areaC.text.trim(),
                  ));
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
    labelC.dispose();
    areaC.dispose();
    if (values == null || !mounted) return;

    final totalPhp = values.gallons * values.price;
    try {
      await Supabase.instance.client.from('gallon_logs').update({
        'gallons': values.gallons,
        'price': values.price,
        'amount_php': totalPhp,
        'customer_label': values.label.isEmpty ? null : values.label,
        'area': values.area.isEmpty ? null : values.area,
      }).eq('id', row['id']);
      _snack('Gallon log updated.', ok: true);
    } catch (e) {
      _snack('Could not update gallon log: $e');
    }
  }

  Future<void> _deleteGallonLog(Map<String, dynamic> row) async {
    final label = (row['customer_label'] as String?)?.trim();
    final displayName = (label != null && label.isNotEmpty)
        ? label
        : _driverNameFor(row['driver_id']?.toString());

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete Gallon Log?'),
        content: Text(
          'Delete this gallon log entry?\n\n'
              '$displayName\n'
              '${_fmtNum(_logGallons(row))} gal - ${_money(_logAmountPhp(row))}\n'
              '${row['log_date'] ?? ''}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete Log', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await Supabase.instance.client.from('gallon_logs').delete().eq('id', row['id']);
      _snack('Gallon log deleted.', ok: true);
    } catch (e) {
      _snack('Could not delete gallon log: $e');
    }
  }

  Future<void> _editTransaction(Map<String, dynamic> t) async {
    final isWalkIn = t['customer_id'] == null;
    final gallonsC = TextEditingController(text: _fmtNum(t['gallons'] as num));
    final priceC = TextEditingController(text: ((t['price_per_gallon'] as num?) ?? _purifiedPrice).toStringAsFixed(2));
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
              Text(
                _nameFor(t['customer_id'] as String?, t['customer_name'] as String?),
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              Text('${t['transaction_date']}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
              const SizedBox(height: 14),
              if (isWalkIn) ...[
                TextField(
                  controller: nameC,
                  maxLength: 60,
                  decoration: const InputDecoration(
                    labelText: 'Walk-in customer name',
                    border: OutlineInputBorder(),
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: gallonsC,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Gallons',
                  border: const OutlineInputBorder(),
                  errorText: gErr,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: priceC,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Price per gallon (₱)',
                  border: const OutlineInputBorder(),
                  errorText: pErr,
                ),
              ),
              if (fee > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Delivery fee: ${_money(fee)} per gallon.',
                    style: const TextStyle(fontSize: 12, color: Colors.black54),
                  ),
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
        'amount': newTotal,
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
              'This action cannot be undone.',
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

  Widget _buildDayDataTable(List dayRecords) {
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

  String location = (t['location'] ?? t['area'] ?? '').toString().trim();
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
  style: TextStyle(
  fontSize: 10,
  fontWeight: FontWeight.bold,
  color: isWalkIn ? const Color(0xFFB45309) : const Color(0xFF0369A1),
  ),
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

  Widget _buildGallonLogsTable(List dayLogs) {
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
  DataColumn(label: Text('Log Date', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
  DataColumn(label: Text('Quantity', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
  DataColumn(label: Text('Price/Gal', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
  DataColumn(label: Text('Amount (₱)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
  DataColumn(label: Text('Area', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
  DataColumn(label: Text('Customer / Driver', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
  DataColumn(label: Text('Actions', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
  ],
  rows: dayLogs.map((row) {
  final rawDate = (row['log_date'] ?? row['created_at'])?.toString() ?? _todayStr();
  final dt = DateTime.tryParse(rawDate) ?? DateTime.now();
  final dateFormatted = '${dt.month}/${dt.day}/${dt.year}';

  final label = (row['customer_label'] as String?)?.trim();
  final person = (label != null && label.isNotEmpty)
  ? label
      : _driverNameFor(row['driver_id']?.toString());
  final area = ((row['area'] as String?) ?? '').trim().isEmpty
  ? 'Unassigned'
      : (row['area'] as String).trim();
  final gal = _logGallons(row);
  final price = (row['price'] as num?)?.toDouble() ?? _purifiedPrice;
  final amountPhp = _logAmountPhp(row);

  return DataRow(
  cells: [
  DataCell(Text(dateFormatted, style: const TextStyle(fontSize: 11.5, color: Color(0xFF0F172A)))),
  DataCell(Text('${_fmtNum(gal)} Gal', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xFF0F172A)))),
  DataCell(Text(_money(price), style: const TextStyle(fontSize: 11.5, color: Color(0xFF334155)))),
  DataCell(Text(_money(amountPhp), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: Color(0xFF15803D)))),
  DataCell(Text(area, style: const TextStyle(fontSize: 11.5, color: Color(0xFF334155)))),
  DataCell(Text(person, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Color(0xFF0F172A)))),
  DataCell(
  Row(
  mainAxisSize: MainAxisSize.min,
  children: [
  IconButton(
  padding: EdgeInsets.zero,
  constraints: const BoxConstraints(),
  icon: const Icon(Icons.edit_outlined, size: 18, color: Color(0xFF0284C7)),
  onPressed: () => _editGallonLog(row),
  ),
  const SizedBox(width: 8),
  IconButton(
  padding: EdgeInsets.zero,
  constraints: const BoxConstraints(),
  icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
  onPressed: () => _deleteGallonLog(row),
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

  Widget _todayTab(List transactions, List deliveredOrders) {
  final today = transactions.where((t) => t['transaction_date'] == _todayStr()).toList();

  final Map<String, List> driverGroups = {};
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
  if (deliveredOrders.isNotEmpty) ...[
  const _SectionHeader('Delivered Orders Ready to Record'),
  ...deliveredOrders.map((order) {
  final custName = _nameFor(
  order['customer_id'] as String?,
  order['customer_name'] as String?,
  );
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
  title: Text(
  '$custName • ${_fmtNum(gal)} Gal (${order['water_type'] ?? 'Purified'})',
  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
  ),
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
  InkWell(
  borderRadius: BorderRadius.vertical(
  top: const Radius.circular(14),
  bottom: Radius.circular(isCollapsed ? 14 : 0),
  ),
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
  borderRadius: BorderRadius.vertical(
  top: const Radius.circular(14),
  bottom: Radius.circular(isCollapsed ? 14 : 0),
  ),
  ),
  child: Row(
  children: [
  const Icon(Icons.person_pin, color: Colors.white, size: 22),
  const SizedBox(width: 8),
  Expanded(
  child: Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
  Text(
  driverName,
  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.white),
  ),
  Text(
  '${driverRecords.length} Sales • ${_fmtNum(dGal)} Gal • ${_money(dCash)}',
  style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
  ),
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
  if (!isCollapsed) _buildDayDataTable(driverRecords),
  ],
  ),
  );
  }),
  ],
  );
  }

  Widget _allRecordsTab(List logs) {
  final addButton = Padding(
  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
  child: SizedBox(
  width: double.infinity,
  child: FilledButton.icon(
  style: FilledButton.styleFrom(
  backgroundColor: const Color(0xFF0284C7),
  foregroundColor: Colors.white,
  padding: const EdgeInsets.symmetric(vertical: 12),
  ),
  onPressed: _addGallonLog,
  icon: const Icon(Icons.add),
  label: const Text('Add Gallon Log', style: TextStyle(fontWeight: FontWeight.bold)),
  ),
  ),
  );

  if (logs.isEmpty) {
  return ListView(
  children: [
  addButton,
  const Padding(
  padding: EdgeInsets.all(24),
  child: Center(child: Text('No gallon log records found.')),
  ),
  ],
  );
  }

  final Map<String, List> monthGroups = {};
  for (final row in logs) {
  final dateStr = (row['log_date'] ?? row['created_at'])?.toString() ?? _todayStr();
  final dt = DateTime.tryParse(dateStr) ?? DateTime.now();
  final monthKey = '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
  monthGroups.putIfAbsent(monthKey, () => []).add(row);
  }

  final sortedMonthKeys = monthGroups.keys.toList()..sort((a, b) => b.compareTo(a));

  return ListView.builder(
  padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
  itemCount: sortedMonthKeys.length + 1,
  itemBuilder: (context, idx) {
  if (idx == 0) {
  return Padding(
  padding: const EdgeInsets.only(bottom: 8),
  child: SizedBox(
  width: double.infinity,
  child: FilledButton.icon(
  style: FilledButton.styleFrom(
  backgroundColor: const Color(0xFF0284C7),
  foregroundColor: Colors.white,
  padding: const EdgeInsets.symmetric(vertical: 12),
  ),
  onPressed: _addGallonLog,
  icon: const Icon(Icons.add),
  label: const Text('Add Gallon Log', style: TextStyle(fontWeight: FontWeight.bold)),
  ),
  ),
  );
  }

  final monthKey = sortedMonthKeys[idx - 1];
  final monthRecords = monthGroups[monthKey]!;
  final dtMonth = DateTime.tryParse('$monthKey-01') ?? DateTime.now();
  final monthName = '${_monthNames[dtMonth.month - 1]} ${dtMonth.year}';

  final isMonthCollapsed = _collapsedMonths.contains(monthKey);

  final monthTotalGal = monthRecords.fold<double>(0, (s, r) => s + _logGallons(r));
  final monthTotalCash = monthRecords.fold<double>(0, (s, r) => s + _logAmountPhp(r));

  final Map<String, List> dayGroups = {};
  for (final r in monthRecords) {
  final dateStr = (r['log_date'] ?? r['created_at'])?.toString() ?? _todayStr();
  final dayKey = dateStr.length >= 10 ? dateStr.substring(0, 10) : dateStr;
  dayGroups.putIfAbsent(dayKey, () => []).add(r);
  }

  final sortedDayKeys = dayGroups.keys.toList()..sort((a, b) => b.compareTo(a));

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
  InkWell(
  borderRadius: BorderRadius.vertical(
  top: const Radius.circular(16),
  bottom: Radius.circular(isMonthCollapsed ? 16 : 0),
  ),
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
  borderRadius: BorderRadius.vertical(
  top: const Radius.circular(16),
  bottom: Radius.circular(isMonthCollapsed ? 16 : 0),
  ),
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
  Text(
  '${monthRecords.length} Logs • ${_fmtNum(monthTotalGal)} Gal • ${_money(monthTotalCash)}',
  style: const TextStyle(fontSize: 11.5, color: Color(0xFF94A3B8)),
  ),
  ],
  ),
  ),
  Icon(
  isMonthCollapsed ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_up_rounded,
  color: Colors.white,
  ),
  ],
  ),
  ),
  ),
  if (!isMonthCollapsed)
  Padding(
  padding: const EdgeInsets.all(12),
  child: Column(
  children: sortedDayKeys.map((dayKey) {
  final dayRecords = dayGroups[dayKey]!;
  final isDayCollapsed = _collapsedDays.contains(dayKey);
  final dGal = dayRecords.fold<double>(0, (s, r) => s + _logGallons(r));
  final dCash = dayRecords.fold<double>(0, (s, r) => s + _logAmountPhp(r));

  return Container(
  margin: const EdgeInsets.only(bottom: 10),
  decoration: BoxDecoration(
  color: const Color(0xFFF8FAFC),
  borderRadius: BorderRadius.circular(12),
  border: Border.all(color: const Color(0xFFE2E8F0)),
  ),
  child: Column(
  children: [
  InkWell(
  borderRadius: BorderRadius.vertical(
  top: const Radius.circular(12),
  bottom: Radius.circular(isDayCollapsed ? 12 : 0),
  ),
  onTap: () {
  setState(() {
  if (isDayCollapsed) {
  _collapsedDays.remove(dayKey);
  } else {
  _collapsedDays.add(dayKey);
  }
  });
  },
  child: Padding(
  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
  child: Row(
  children: [
  const Icon(Icons.today, size: 18, color: Color(0xFF0284C7)),
  const SizedBox(width: 8),
  Expanded(
  child: Text(
  '$dayKey • ${dayRecords.length} Logs • ${_fmtNum(dGal)} Gal • ${_money(dCash)}',
  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: Color(0xFF0F172A)),
  ),
  ),
  Icon(
  isDayCollapsed ? Icons.expand_more : Icons.expand_less,
  color: const Color(0xFF64748B),
  ),
  ],
  ),
  ),
  ),
  if (!isDayCollapsed) _buildGallonLogsTable(dayRecords),
  ],
  ),
  );
  }).toList(),
  ),
  ),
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
  drawer: const AdminDrawer(selected: AdminNav.dashboard),
  appBar: AppBar(
  title: const Text('Driver Sales Records'),
  bottom: const TabBar(
  tabs: [
  Tab(text: 'Today'),
  Tab(text: 'All Records'),
  ],
  ),
  ),
  body: StreamBuilder<List>(
  stream: _transactionsStream,
  builder: (context, txSnap) {
  if (txSnap.connectionState == ConnectionState.waiting && !txSnap.hasData) {
  return const Center(child: CircularProgressIndicator());
  }
  if (txSnap.hasError) {
  return Center(child: Text('Error loading transactions: ${txSnap.error}'));
  }
  final transactions = txSnap.data ?? [];

  return StreamBuilder<List>(
  stream: _ordersStream,
  builder: (context, ordSnap) {
  final orders = ordSnap.data ?? [];
  final deliveredOrders = orders.where((o) => o['status'] == 'delivered').toList();

  return TabBarView(
  children: [
  _todayTab(transactions, deliveredOrders),
  StreamBuilder<List>(
  stream: _gallonLogsStream,
  builder: (context, logSnap) {
  if (logSnap.connectionState == ConnectionState.waiting && !logSnap.hasData) {
  return const Center(child: CircularProgressIndicator());
  }
  if (logSnap.hasError) {
  return Center(child: Text('Error loading gallon logs: ${logSnap.error}'));
  }
  return _allRecordsTab(logSnap.data ?? []);
  },
  ),
  ],
  );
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
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: Color(0xFF334155)),
      ),
    );
  }
}