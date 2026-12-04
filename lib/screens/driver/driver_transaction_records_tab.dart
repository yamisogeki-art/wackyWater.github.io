import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/pricing.dart';
import '../../constants/service_areas.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../widgets/watery_button.dart';
import '../customer/saved_locations_screen.dart';

class DriverTransactionRecordsTab extends StatefulWidget {
  const DriverTransactionRecordsTab({super.key});

  @override
  State<DriverTransactionRecordsTab> createState() =>
      _DriverTransactionRecordsTabState();
}

class _DriverTransactionRecordsTabState
    extends State<DriverTransactionRecordsTab> {
  late Stream<List> _transactionsStream;
  late Stream<List> _ordersStream;
  bool _isSubmittingBatch = false;

  final Set<String> _collapsedMonths = {};
  final Set<String> _collapsedDays = {};

  static const _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  String? get _driverId => Supabase.instance.client.auth.currentUser?.id;

  String get _driverName {
    final user = Supabase.instance.client.auth.currentUser;
    final meta = user?.userMetadata;
    final name = (meta?['full_name'] as String?) ??
        (meta?['name'] as String?) ??
        user?.email?.split('@').first;
    return (name != null && name.trim().isNotEmpty) ? name.trim() : 'Driver';
  }

  @override
  void initState() {
    super.initState();
    _rebuildStreams();
  }

  void _rebuildStreams() {
    final id = _driverId;
    if (id != null) {
      _transactionsStream = Supabase.instance.client
          .from('customer_transactions')
          .stream(primaryKey: ['id'])
          .eq('driver_id', id)
          .order('created_at', ascending: false);

      _ordersStream = Supabase.instance.client
          .from('delivery_requests')
          .stream(primaryKey: ['id'])
          .eq('driver_id', id)
          .order('requested_at', ascending: false);
    } else {
      _transactionsStream = Stream.value([]);
      _ordersStream = Stream.value([]);
    }
  }

  String _dateKey(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  String _monthKey(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}';
  }

  String _monthLabel(String key) {
    final parts = key.split('-');
    if (parts.length != 2) return key;
    final year = int.tryParse(parts[0]) ?? DateTime.now().year;
    final month = int.tryParse(parts[1]) ?? 1;
    final mName = (month >= 1 && month <= 12) ? _monthNames[month - 1] : parts[1];
    return '$mName $year';
  }

  double _feeForArea(String area) {
    final lower = area.toLowerCase();
    if (lower.contains('ipil')) return 15.0;
    if (lower.contains('rt lim') || lower.contains('barangay')) return 10.0;
    return 5.0;
  }

  // Formula: (gallons * pricePerGallon) + (gallons * feePerGallon)
  double _computeTotal({
    required double gallons,
    required double pricePerGallon,
    required double feePerGallon,
  }) {
    if (gallons <= 0) return 0.0;
    return (gallons * pricePerGallon) + (gallons * feePerGallon);
  }

  Future<void> _openAddNewRecordDialog() async {
    final nameC = TextEditingController();
    DateTime selectedDateTime = DateTime.now();
    int quantity = 1;
    String selectedArea =
    serviceableAreas.isNotEmpty ? serviceableAreas.first : 'Tungawan';
    String customerType = 'Walk-in';
    String waterType = 'purified';

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final pricePerGal = pricePerGallonFor(waterType);
          final feePerGal = _feeForArea(selectedArea);
          final totalPayment = _computeTotal(
            gallons: quantity.toDouble(),
            pricePerGallon: pricePerGal,
            feePerGallon: feePerGal,
          );

          Future<void> pickDateAndTime() async {
            final pickedDate = await showDatePicker(
              context: context,
              initialDate: selectedDateTime,
              firstDate: DateTime(2024, 1, 1),
              lastDate: DateTime(2100, 12, 31),
            );
            if (pickedDate == null || !context.mounted) return;
            final pickedTime = await showTimePicker(
              context: context,
              initialTime: TimeOfDay.fromDateTime(selectedDateTime),
            );
            setDialogState(() {
              selectedDateTime = DateTime(
                pickedDate.year,
                pickedDate.month,
                pickedDate.day,
                pickedTime?.hour ?? selectedDateTime.hour,
                pickedTime?.minute ?? selectedDateTime.minute,
              );
            });
          }

          Future<void> pickBarangayFromMap() async {
            final result = await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const SavedLocationsScreen(isPicker: true),
              ),
            );
            if (result != null && result['area'] != null) {
              setDialogState(() {
                selectedArea = result['area'].toString();
              });
            }
          }

          return AlertDialog(
            shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Text('Add New Sales Record',
                style: TextStyle(fontWeight: FontWeight.bold)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Date and Time',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF64748B))),
                  const SizedBox(height: 4),
                  OutlinedButton.icon(
                    onPressed: pickDateAndTime,
                    icon: const Icon(Icons.calendar_today, size: 16),
                    label: Text(
                        '${formatLongDate(selectedDateTime)} • ${formatTime12(selectedDateTime)}'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameC,
                    decoration: const InputDecoration(
                      labelText: 'Customer Name (optional)',
                      hintText: 'Walk-in customer',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: customerType,
                    decoration: const InputDecoration(
                      labelText: 'Customer Type',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(value: 'Walk-in', child: Text('Walk-in')),
                      DropdownMenuItem(
                          value: 'App Delivery', child: Text('App Delivery')),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => customerType = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  const Text('Quantity (Gallons)',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF64748B))),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton.outlined(
                        onPressed: quantity > 1
                            ? () => setDialogState(() => quantity--)
                            : null,
                        icon: const Icon(Icons.remove),
                      ),
                      Text(
                        '$quantity ${quantity == 1 ? 'Gallon' : 'Gallons'}',
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.bold),
                      ),
                      IconButton.outlined(
                        onPressed: () => setDialogState(() => quantity++),
                        icon: const Icon(Icons.add),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Location / Area',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF64748B))),
                      TextButton.icon(
                        onPressed: pickBarangayFromMap,
                        icon: const Icon(Icons.map_outlined, size: 16),
                        label: const Text('Select Barangay',
                            style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: serviceableAreas.contains(selectedArea)
                        ? selectedArea
                        : (serviceableAreas.isNotEmpty
                        ? serviceableAreas.first
                        : null),
                    isExpanded: true,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: serviceableAreas
                        .map((a) => DropdownMenuItem(
                        value: a,
                        child: Text(a, overflow: TextOverflow.ellipsis)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => selectedArea = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: waterType,
                    decoration: const InputDecoration(
                      labelText: 'Water Type',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(
                          value: 'purified', child: Text('Purified Water')),
                      DropdownMenuItem(
                          value: 'mineral', child: Text('Mineral Water')),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => waterType = v);
                    },
                  ),
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEFF6FF),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFBFDBFE)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Total Payment:',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF1E3A8A))),
                        Text(
                          '₱${totalPayment.toStringAsFixed(2)}',
                          style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF1E3A8A)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel',
                    style: TextStyle(color: Colors.black54)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Save Record',
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    );

    final trimmedName = nameC.text.trim();
    nameC.dispose();

    if (saved != true || !mounted) return;

    final safeQty = quantity < 1 ? 1 : quantity;
    final pricePerGal = pricePerGallonFor(waterType);
    final feePerGal = _feeForArea(selectedArea);
    final total = _computeTotal(
      gallons: safeQty.toDouble(),
      pricePerGallon: pricePerGal,
      feePerGallon: feePerGal,
    );
    final dateStr = _dateKey(selectedDateTime);

    try {
      await Supabase.instance.client.from('customer_transactions').insert({
        'customer_id': null,
        'customer_name': trimmedName.isEmpty ? 'Walk-in customer' : trimmedName,
        'driver_id': _driverId,
        'driver_name': _driverName,
        'transaction_date': dateStr,
        'created_at': selectedDateTime.toUtc().toIso8601String(),
        'gallons': safeQty.toDouble(),
        'price_per_gallon': pricePerGal,
        'delivery_fee_per_gallon': feePerGal,
        'water_type': waterType,
        'order_type': 'refill',
        'total_amount': total,
        'amount_paid': total,
        'status': 'paid',
        'batch_status': 'draft',
        'payment_method': 'cod',
        'source_type':
        customerType == 'App Delivery' ? 'assigned_delivery' : 'walk_in',
        'location': selectedArea,
      });

      if (mounted) {
        setState(_rebuildStreams);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF10B981),
            content: Text('Sales record added!'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to add record: $e')),
        );
      }
    }
  }

  Future<void> _submitDailyBatch(
      List todayRecords,
      double totalGal,
      double totalCash,
      ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Submit Daily Batch Record',
            style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                'Submit ${todayRecords.length} sales records for today (${_dateKey(DateTime.now())})?'),
            const SizedBox(height: 12),
            _summaryRow('Total Records:', '${todayRecords.length}'),
            _summaryRow(
                'Total Gallons:',
                '${totalGal % 1 == 0 ? totalGal.toInt() : totalGal.toStringAsFixed(1)} Gal'),
            _summaryRow(
                'Total Cash Collection:', '₱${totalCash.toStringAsFixed(2)}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child:
            const Text('Cancel', style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF16A34A),
                foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Confirm & Submit',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isSubmittingBatch = true);
    final client = Supabase.instance.client;

    try {
      final ids = todayRecords
          .map((t) => t['id'])
          .where((id) => id != null)
          .toList();
      if (ids.isNotEmpty) {
        await client
            .from('customer_transactions')
            .update({
          'batch_status': 'submitted',
          'submitted_at': DateTime.now().toUtc().toIso8601String(),
          'driver_id': _driverId,
          'driver_name': _driverName,
        })
            .filter('id', 'in', ids);
      }

      if (mounted) {
        setState(_rebuildStreams);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF10B981),
            content: Text("Today's sales record batch submitted successfully!"),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to submit record batch: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmittingBatch = false);
    }
  }

  Future<void> _editTransaction(Map<String, dynamic> tx) async {
    int quantity = ((tx['gallons'] as num?)?.toInt() ?? 1);
    if (quantity < 1) quantity = 1;
    final nameC =
    TextEditingController(text: (tx['customer_name'] as String?) ?? '');
    String area = (tx['location'] as String?) ??
        (serviceableAreas.isNotEmpty ? serviceableAreas.first : 'Tungawan');

    final edited = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape:
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Edit Sales Record',
              style: TextStyle(fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameC,
                  decoration: const InputDecoration(
                      labelText: 'Customer Name', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Quantity (Gallons):',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    Row(
                      children: [
                        IconButton.outlined(
                          onPressed: quantity > 1
                              ? () => setDialogState(() => quantity--)
                              : null,
                          icon: const Icon(Icons.remove, size: 18),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text('$quantity',
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 16)),
                        ),
                        IconButton.outlined(
                          onPressed: () => setDialogState(() => quantity++),
                          icon: const Icon(Icons.add, size: 18),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (serviceableAreas.isNotEmpty)
                  DropdownButtonFormField<String>(
                    initialValue:
                    serviceableAreas.contains(area) ? area : serviceableAreas.first,
                    isExpanded: true,
                    decoration: const InputDecoration(
                        labelText: 'Location / Barangay',
                        border: OutlineInputBorder()),
                    items: serviceableAreas
                        .map((a) => DropdownMenuItem(
                        value: a,
                        child: Text(a, overflow: TextOverflow.ellipsis)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => area = v);
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Cancel',
                    style: TextStyle(color: Colors.black54))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Save Changes',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );

    if (edited == true && mounted) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          shape:
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Confirm Changes?'),
          content: Text(
              'Save changes for ${nameC.text.trim().isEmpty ? 'Walk-in customer' : nameC.text.trim()} ($quantity gal)?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      );

      if (confirmed == true) {
        final price = (tx['price_per_gallon'] as num?)?.toDouble() ??
            pricePerGallonFor((tx['water_type'] as String?) ?? 'purified');
        final fee =
            (tx['delivery_fee_per_gallon'] as num?)?.toDouble() ?? _feeForArea(area);
        final total = _computeTotal(
          gallons: quantity.toDouble(),
          pricePerGallon: price,
          feePerGallon: fee,
        );

        await Supabase.instance.client
            .from('customer_transactions')
            .update({
          'customer_name':
          nameC.text.trim().isEmpty ? 'Walk-in customer' : nameC.text.trim(),
          'gallons': quantity.toDouble(),
          'location': area,
          'delivery_fee_per_gallon': fee,
          'total_amount': total,
          'amount_paid': total,
        })
            .eq('id', tx['id']);

        if (mounted) {
          setState(_rebuildStreams);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                backgroundColor: Color(0xFF10B981),
                content: Text('Record updated successfully.')),
          );
        }
      }
    }
    nameC.dispose();
  }

  Future<void> _deleteTransaction(Map<String, dynamic> tx) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        shape:
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Delete Sales Record?'),
        content:
        Text('Are you sure you want to delete sales record #${tx['id']}?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child:
              const Text('Cancel', style: TextStyle(color: Colors.black54))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await Supabase.instance.client
          .from('customer_transactions')
          .delete()
          .eq('id', tx['id']);
      if (mounted) {
        setState(_rebuildStreams);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              backgroundColor: Colors.red,
              content: Text('Sales record deleted.')),
        );
      }
    }
  }

  Widget _summaryRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: const TextStyle(color: Color(0xFF64748B), fontSize: 13)),
          Text(value,
              style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13.5,
                  color: Color(0xFF0F172A))),
        ],
      ),
    );
  }

  Widget _summaryStatCard({
    required String title,
    required String value,
    required IconData icon,
    required Color color,
    required Color bgColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w700, color: color),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(
                fontSize: 16, fontWeight: FontWeight.w900, color: color),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Sales records'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: StreamBuilder<List>(
        stream: _transactionsStream,
        builder: (context, txSnapshot) {
          return StreamBuilder<List>(
            stream: _ordersStream,
            builder: (context, orderSnapshot) {
              if (txSnapshot.connectionState == ConnectionState.waiting &&
                  orderSnapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }

              final rawTx = txSnapshot.data ?? [];
              final completedOrders = (orderSnapshot.data ?? [])
                  .where((o) =>
              o['status'] == 'completed' || o['status'] == 'delivered')
                  .toList();

              final txRequestIds = rawTx
                  .map((t) => t['delivery_request_id'])
                  .where((id) => id != null)
                  .toSet();

              final List combinedRecords = [
                for (final tx in rawTx)
                  {
                    ...tx,
                    '_isVirtualOrder': false,
                    '_dateTime': DateTime.tryParse(
                      (tx['created_at'] ?? tx['transaction_date'] ?? '')
                          .toString(),
                    )?.toLocal() ??
                        DateTime.now(),
                  },
                for (final ord in completedOrders)
                  if (!txRequestIds.contains(ord['id']))
                        () {
                      final ordGal =
                          (ord['gallons_requested'] as num?)?.toDouble() ??
                              0.0;
                      final ordPrice = pricePerGallonFor(
                          (ord['water_type'] as String?) ?? 'purified');
                      final ordLoc = (ord['area'] ??
                          ord['location'] ??
                          'Tungawan, Zamboanga Sibugay')
                          .toString();
                      final ordFee = _feeForArea(ordLoc);
                      final computedOrdTotal = _computeTotal(
                        gallons: ordGal,
                        pricePerGallon: ordPrice,
                        feePerGallon: ordFee,
                      );
                      final finalTotal =
                          (ord['total_amount'] as num?)?.toDouble() ??
                              computedOrdTotal;
                      return {
                        'id': ord['id'],
                        'delivery_request_id': ord['id'],
                        'customer_id': ord['customer_id'],
                        'customer_name': ord['customer_name'] ?? 'Customer',
                        'driver_id': ord['driver_id'],
                        'driver_name': ord['driver_name'] ?? _driverName,
                        'gallons': ordGal,
                        'price_per_gallon': ordPrice,
                        'delivery_fee_per_gallon': ordFee,
                        'total_amount': finalTotal,
                        'amount_paid': finalTotal,
                        'status': 'paid',
                        'source_type': 'assigned_delivery',
                        'location': ordLoc,
                        'water_type': ord['water_type'] ?? 'purified',
                        '_isVirtualOrder': true,
                        '_dateTime': DateTime.tryParse(
                          (ord['delivered_at'] ??
                              ord['requested_at'] ??
                              '')
                              .toString(),
                        )?.toLocal() ??
                            DateTime.now(),
                      };
                    }(),
              ];

              final todayStr = _dateKey(DateTime.now());
              final todayRecords = combinedRecords.where((r) {
                final dt = r['_dateTime'] as DateTime;
                return _dateKey(dt) == todayStr;
              }).toList();

              double totalGallons = 0;
              double totalMoney = 0;
              double totalCOD = 0;

              for (final tx in combinedRecords) {
                final gal = (tx['gallons'] as num?)?.toDouble() ?? 0.0;
                final price = (tx['price_per_gallon'] as num?)?.toDouble() ??
                    pricePerGallonFor(
                        (tx['water_type'] as String?) ?? 'purified');
                final fee = (tx['delivery_fee_per_gallon'] as num?)?.toDouble() ??
                    _feeForArea((tx['location'] as String?) ?? '');
                final fallbackTotal = _computeTotal(
                  gallons: gal,
                  pricePerGallon: price,
                  feePerGallon: fee,
                );
                final paid =
                    (tx['amount_paid'] as num?)?.toDouble() ?? fallbackTotal;
                totalGallons += gal;
                totalMoney += paid;
                totalCOD += paid;
              }

              double todayGal = 0;
              double todayCash = 0;
              for (final tx in todayRecords) {
                final gal = (tx['gallons'] as num?)?.toDouble() ?? 0.0;
                final price = (tx['price_per_gallon'] as num?)?.toDouble() ??
                    pricePerGallonFor(
                        (tx['water_type'] as String?) ?? 'purified');
                final fee = (tx['delivery_fee_per_gallon'] as num?)?.toDouble() ??
                    _feeForArea((tx['location'] as String?) ?? '');
                final fallbackTotal = _computeTotal(
                  gallons: gal,
                  pricePerGallon: price,
                  feePerGallon: fee,
                );
                final paid =
                    (tx['amount_paid'] as num?)?.toDouble() ?? fallbackTotal;
                todayGal += gal;
                todayCash += paid;
              }

              final Map<String, Map<String, List>> grouped = {};
              for (final rec in combinedRecords) {
                final dt = rec['_dateTime'] as DateTime;
                final mKey = _monthKey(dt);
                final dKey = _dateKey(dt);
                grouped.putIfAbsent(mKey, () => {});
                grouped[mKey]!.putIfAbsent(dKey, () => []).add(rec);
              }

              final monthKeys = grouped.keys.toList()
                ..sort((a, b) => b.compareTo(a));

              return Column(
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      border:
                      Border(bottom: BorderSide(color: Color(0xFFE2E8F0))),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'UNIFIED DELIVERY & COLLECTION SUMMARY',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF64748B),
                                letterSpacing: 0.5,
                              ),
                            ),
                            TextButton.icon(
                              onPressed: _openAddNewRecordDialog,
                              icon: const Icon(Icons.add_circle_outline,
                                  size: 18),
                              label: const Text('Add New Record',
                                  style:
                                  TextStyle(fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: _summaryStatCard(
                                title: 'Delivered Gallons',
                                value:
                                '${totalGallons % 1 == 0 ? totalGallons.toInt() : totalGallons.toStringAsFixed(1)} Gal',
                                icon: Icons.water_drop_outlined,
                                color: const Color(0xFF0284C7),
                                bgColor: const Color(0xFFF0F9FF),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _summaryStatCard(
                                title: 'Total Collection',
                                value: '₱${totalMoney.toStringAsFixed(2)}',
                                icon: Icons.monetization_on_outlined,
                                color: const Color(0xFF16A34A),
                                bgColor: const Color(0xFFF0FDF4),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: _summaryStatCard(
                                title: 'Cash Total',
                                value: '₱${totalCOD.toStringAsFixed(2)}',
                                icon: Icons.payments_outlined,
                                color: const Color(0xFFD97706),
                                bgColor: const Color(0xFFFFFBEB),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _summaryStatCard(
                                title: 'Sales Recorded',
                                value: '${combinedRecords.length}',
                                icon: Icons.receipt_long_outlined,
                                color: const Color(0xFF2563EB),
                                bgColor: const Color(0xFFEFF6FF),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        WateryButton(
                          label: _isSubmittingBatch
                              ? 'SUBMITTING...'
                              : 'Submit Record (${todayRecords.length})',
                          icon: Icons.send_rounded,
                          startColor: const Color(0xFF16A34A),
                          endColor: const Color(0xFF15803D),
                          onPressed:
                          (_isSubmittingBatch || todayRecords.isEmpty)
                              ? null
                              : () => _submitDailyBatch(
                              todayRecords, todayGal, todayCash),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: combinedRecords.isEmpty
                        ? const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.receipt_long_outlined,
                              size: 48, color: Color(0xFF94A3B8)),
                          SizedBox(height: 12),
                          Text(
                            'No transactions recorded yet.',
                            style: TextStyle(
                                color: Color(0xFF64748B),
                                fontSize: 14,
                                fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    )
                        : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: monthKeys.length,
                      itemBuilder: (context, mIndex) {
                        final mKey = monthKeys[mIndex];
                        final daysMap = grouped[mKey]!;
                        final dayKeys = daysMap.keys.toList()
                          ..sort((a, b) => b.compareTo(a));
                        final isMonthCollapsed =
                        _collapsedMonths.contains(mKey);

                        return Container(
                          margin: const EdgeInsets.only(bottom: 14),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: const Color(0xFFCBD5E1)),
                          ),
                          child: Column(
                            children: [
                              ListTile(
                                title: Text(
                                  _monthLabel(mKey),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15),
                                ),
                                trailing: TextButton.icon(
                                  onPressed: () {
                                    setState(() {
                                      if (isMonthCollapsed) {
                                        _collapsedMonths.remove(mKey);
                                      } else {
                                        _collapsedMonths.add(mKey);
                                      }
                                    });
                                  },
                                  icon: Icon(isMonthCollapsed
                                      ? Icons.expand_more
                                      : Icons.expand_less),
                                  label: Text(isMonthCollapsed
                                      ? 'Expand'
                                      : 'Collapse'),
                                ),
                              ),
                              if (!isMonthCollapsed)
                                ...dayKeys.map((dKey) {
                                  final dayItems = daysMap[dKey]!;
                                  final isDayCollapsed =
                                  _collapsedDays.contains(dKey);
                                  final daySampleDt =
                                  dayItems.first['_dateTime']
                                  as DateTime;

                                  return Container(
                                    margin: const EdgeInsets.fromLTRB(
                                        12, 0, 12, 12),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF8FAFC),
                                      borderRadius:
                                      BorderRadius.circular(12),
                                      border: Border.all(
                                          color: const Color(0xFFE2E8F0)),
                                    ),
                                    child: Column(
                                      children: [
                                        ListTile(
                                          dense: true,
                                          title: Text(
                                            dKey == todayStr
                                                ? "Today's Records (${formatLongDate(daySampleDt)})"
                                                : formatLongDate(
                                                daySampleDt),
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                                fontSize: 13.5),
                                          ),
                                          trailing: TextButton(
                                            onPressed: () {
                                              setState(() {
                                                if (isDayCollapsed) {
                                                  _collapsedDays
                                                      .remove(dKey);
                                                } else {
                                                  _collapsedDays.add(dKey);
                                                }
                                              });
                                            },
                                            child: Text(isDayCollapsed
                                                ? 'Expand'
                                                : 'Collapse'),
                                          ),
                                        ),
                                        if (!isDayCollapsed)
                                          ...dayItems.map((rawTx) {
                                            final tx =
                                            Map<String, dynamic>.from(
                                                rawTx as Map);
                                            final gal =
                                                (tx['gallons'] as num?)
                                                    ?.toDouble() ??
                                                    0.0;
                                            final price =
                                                (tx['price_per_gallon']
                                                as num?)
                                                    ?.toDouble() ??
                                                    pricePerGallonFor(
                                                        (tx['water_type']
                                                        as String?) ??
                                                            'purified');
                                            final fee =
                                                (tx['delivery_fee_per_gallon']
                                                as num?)
                                                    ?.toDouble() ??
                                                    _feeForArea(
                                                        (tx['location']
                                                        as String?) ??
                                                            '');
                                            final computed = _computeTotal(
                                              gallons: gal,
                                              pricePerGallon: price,
                                              feePerGallon: fee,
                                            );
                                            final total =
                                                (tx['total_amount']
                                                as num?)
                                                    ?.toDouble() ??
                                                    computed;
                                            final isVirtual =
                                                tx['_isVirtualOrder'] ==
                                                    true;
                                            final dt = tx['_dateTime']
                                            as DateTime;

                                            return ListTile(
                                              dense: true,
                                              title: Text(
                                                '${tx['customer_name'] ?? 'Walk-in customer'} • ${gal % 1 == 0 ? gal.toInt() : gal.toStringAsFixed(1)} gal',
                                                style: const TextStyle(
                                                    fontWeight:
                                                    FontWeight.w700),
                                              ),
                                              subtitle: Text(
                                                '${tx['location'] ?? 'Tungawan'} • ₱${price.toStringAsFixed(0)}/gal + ₱${fee.toStringAsFixed(0)}/gal fee • ${formatTime12(dt)}',
                                                style: const TextStyle(
                                                    fontSize: 11.5),
                                              ),
                                              trailing: Row(
                                                mainAxisSize:
                                                MainAxisSize.min,
                                                children: [
                                                  Text(
                                                    '₱${total.toStringAsFixed(2)}',
                                                    style: const TextStyle(
                                                        fontWeight:
                                                        FontWeight.w800,
                                                        color: Color(
                                                            0xFF15803D)),
                                                  ),
                                                  if (!isVirtual) ...[
                                                    IconButton(
                                                      icon: const Icon(
                                                          Icons.edit_outlined,
                                                          size: 18),
                                                      onPressed: () =>
                                                          _editTransaction(
                                                              tx),
                                                    ),
                                                    IconButton(
                                                      icon: const Icon(
                                                          Icons.delete_outline,
                                                          size: 18,
                                                          color:
                                                          Colors.red),
                                                      onPressed: () =>
                                                          _deleteTransaction(
                                                              tx),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            );
                                          }),
                                      ],
                                    ),
                                  );
                                }),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}