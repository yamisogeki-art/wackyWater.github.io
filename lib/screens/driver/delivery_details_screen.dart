import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/pricing.dart';
import '../../services/delivery_fee_service.dart';
import '../../services/driver_delivery_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_theme.dart';
import '../../utils/format.dart';
import '../../widgets/stop_badge.dart';
import 'delivery_completed_screen.dart';
import 'emergency_report_sheet.dart';

class DeliveryDetailsScreen extends StatefulWidget {
  final DeliveryStop stop;
  final DriverStopsController controller;
  final bool autoStartDelivered;

  const DeliveryDetailsScreen({
    super.key,
    required this.stop,
    required this.controller,
    this.autoStartDelivered = false,
  });

  @override
  State<DeliveryDetailsScreen> createState() => _DeliveryDetailsScreenState();
}

class _DeliveryDetailsScreenState extends State<DeliveryDetailsScreen> {
  bool _saving = false;
  final ImagePicker _picker = ImagePicker();
  XFile? _proof;
  String _driverName = 'Driver';
  late double _tierFeePerGallon;

  @override
  void initState() {
    super.initState();
    _tierFeePerGallon = _computeInitialTierFee();
    _loadDriverName();
    _refreshTierFee();
    if (widget.autoStartDelivered) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startMarkDelivered();
      });
    }
  }

  double _computeInitialTierFee() {
    final details = calculateDeliveryFeeDetails(
      lat: null,
      lng: null,
      areaOrAddress: _stop.addressLine,
    );
    return details.fee > 0
        ? details.fee
        : DeliveryFeeService.currentRates.baseTier;
  }

  Future<void> _refreshTierFee() async {
    await DeliveryFeeService.fetchTiers();
    if (!mounted) return;
    setState(() {
      _tierFeePerGallon = _computeInitialTierFee();
    });
  }

  Future<void> _loadDriverName() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return;
      final profile = await Supabase.instance.client
          .from('profiles')
          .select('full_name')
          .eq('id', user.id)
          .maybeSingle();
      if (!mounted) return;
      final name = (profile?['full_name'] as String?)?.trim();
      setState(() {
        _driverName = (name != null && name.isNotEmpty)
            ? name
            : (user.email?.split('@').first ?? 'Driver');
      });
    } catch (_) {}
  }

  DeliveryStop get _stop => widget.stop;

  int get _stopIndex {
    final i = widget.controller.stops.indexWhere((s) => s.id == _stop.id);
    return i < 0 ? 0 : i;
  }

  String _gallonLabel(num qty) {
    final formatted = qty == qty.roundToDouble()
        ? qty.toInt().toString()
        : qty.toStringAsFixed(1);
    return '$formatted ${qty == 1 ? 'Gallon' : 'Gallons'}';
  }

  Future<void> _startMarkDelivered() async {
    XFile? photo;
    while (true) {
      try {
        photo = await _picker.pickImage(
          source: ImageSource.camera,
          preferredCameraDevice: CameraDevice.rear,
          imageQuality: 70,
          maxWidth: 1600,
        );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(
                  "Couldn't open the camera. Allow camera access and try again. ($e)")),
        );
        return;
      }
      if (!mounted) return;
      if (photo == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'A proof-of-delivery photo is required to mark this order delivered.')),
        );
        return;
      }
      final bytes = await photo.readAsBytes();
      if (!mounted) return;
      final usePhoto = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Proof of delivery'),
          content: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.memory(bytes, fit: BoxFit.cover),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Retake')),
            FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Use photo')),
          ],
        ),
      );
      if (!mounted) return;
      if (usePhoto == true) break;
      if (usePhoto == null) return;
    }
    _proof = photo;
    await _openCompleteDeliveryForm();
  }

  Future<String?> _uploadProof() async {
    final photo = _proof;
    if (photo == null) return null;
    try {
      final bytes = await photo.readAsBytes();
      final path =
          'order_${_stop.id}/${DateTime.now().millisecondsSinceEpoch}.jpg';
      await Supabase.instance.client.storage
          .from('delivery-proofs')
          .uploadBinary(
        path,
        bytes,
        fileOptions:
        const FileOptions(contentType: 'image/jpeg', upsert: false),
      );
      return path;
    } catch (e) {
      debugPrint('Proof upload failed: $e');
      return null;
    }
  }

  Future<void> _openCompleteDeliveryForm() async {
    final gallonsController =
    TextEditingController(text: _stop.gallons.toString());
    const waterType = 'purified';
    String orderType = _stop.orderType;
    final priceController = TextEditingController(
      text: pricePerGallonFor(waterType).toStringAsFixed(2),
    );
    await DeliveryFeeService.fetchTiers();
    final deliveryFee = _tierFeePerGallon;
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final g = double.tryParse(gallonsController.text.trim()) ??
              _stop.gallons.toDouble();
          final pr = double.tryParse(priceController.text.trim()) ??
              pricePerGallonFor(waterType);
          final feeTotal = g * deliveryFee;
          final total = g * (pr + deliveryFee);

          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Complete delivery',
                      style:
                      TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  const Text(
                    'Quantity and price are locked to the order.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  const Text('Water type: Purified',
                      style:
                      TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                  const SizedBox(height: 12),
                  const Text('Order type',
                      style:
                      TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                  const SizedBox(height: 6),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'refill', label: Text('Refill')),
                      ButtonSegment(
                          value: 'exchange', label: Text('Exchange')),
                    ],
                    selected: {orderType},
                    onSelectionChanged: (v) =>
                        setSheetState(() => orderType = v.first),
                  ),
                  const SizedBox(height: 16),
                  const Text('Location / Area',
                      style:
                      TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                  const SizedBox(height: 4),
                  Text(_stop.addressLine),
                  const SizedBox(height: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: gallonsController,
                          readOnly: true,
                          enabled: false,
                          decoration: const InputDecoration(
                            labelText: 'Quantity (Gallons)',
                            filled: true,
                            fillColor: Color(0xFFF1F5F9),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: priceController,
                          readOnly: true,
                          enabled: false,
                          decoration: const InputDecoration(
                            labelText: 'Price per Gallon (₱)',
                            filled: true,
                            fillColor: Color(0xFFF1F5F9),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Delivery fee (₱${deliveryFee.toStringAsFixed(2)} per Gallon)',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                            Text(
                              '₱${feeTotal.toStringAsFixed(2)}',
                              style: const TextStyle(
                                  fontSize: 12.5, fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Total to collect',
                                style: TextStyle(
                                    fontSize: 14, fontWeight: FontWeight.w800)),
                            Text(
                              '₱${total.toStringAsFixed(2)}',
                              style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF15803D)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFDCFCE7),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.payments_outlined,
                            color: Color(0xFF15803D), size: 18),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Cash payment on delivery (paid in full)',
                            style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF15803D),
                                fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () async {
                        Navigator.pop(sheetContext);
                        await _completeDelivery(
                          gallons: g,
                          pricePerGallon: pr,
                          deliveryFeePerGallon: deliveryFee,
                          waterType: waterType,
                          orderType: orderType,
                          paidInFull: true,
                        );
                      },
                      child: const Text('Save and Mark Delivered'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _completeDelivery({
    required double gallons,
    required double pricePerGallon,
    required double deliveryFeePerGallon,
    required String waterType,
    required String orderType,
    required bool paidInFull,
  }) async {
    setState(() => _saving = true);

    final proofPath = await _uploadProof();
    if (proofPath == null) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                "Couldn't upload the proof photo. Check your connection and try again.")),
      );
      return;
    }

    final result = await widget.controller.completeDelivery(
      stop: _stop,
      gallons: gallons,
      pricePerGallon: pricePerGallon,
      waterType: waterType,
      orderType: orderType,
      paidInFull: paidInFull,
    );
    if (!mounted) return;
    setState(() => _saving = false);

    if (!result.ok) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to record: ${result.error}')));
      return;
    }

    final client = Supabase.instance.client;
    final driverId = client.auth.currentUser?.id;
    final totalAmount = gallons * (pricePerGallon + deliveryFeePerGallon);

    try {
      await client.from('delivery_requests').update({
        'status': 'Completed',
        'proof_photo_path': proofPath,
        if (driverId != null) 'driver_id': driverId,
      }).eq('id', _stop.id);

      if (driverId != null) {
        await client.from('customer_transactions').upsert(
          {
            'delivery_request_id': _stop.id,
            'driver_id': driverId,
            'driver_name': _driverName,
            'customer_name': _stop.name,
            'location': _stop.addressLine,
            'gallons': gallons,
            'price_per_gallon': pricePerGallon,
            'delivery_fee_per_gallon': deliveryFeePerGallon,
            'water_type': waterType,
            'order_type': orderType,
            'total_amount': totalAmount,
            'amount_paid': paidInFull ? totalAmount : 0,
            'status': paidInFull ? 'paid' : 'unpaid',
            'source_type': 'assigned_delivery',
            'batch_status': 'ready_to_submit',
          },
          onConflict: 'delivery_request_id',
        );
      }
    } catch (e) {
      debugPrint('Syncing completed delivery metadata failed: $e');
    }

    if (result.forecastSyncFailed && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                "Delivery saved, but today's forecast total couldn't be updated.")),
      );
    }

    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => DeliveryCompletedScreen(
          customerName: _stop.name,
          location: _stop.addressLine,
          gallons: gallons,
          waterType: waterType,
          completedAt: DateTime.now(),
          stop: _stop,
          controller: widget.controller,
        ),
      ),
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: child,
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
          const SizedBox(height: 2),
          Text(value,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  Future<void> _cancelDelivery() async {
    final reasonC = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Cancel Delivery?',
            style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Are you sure you want to cancel the delivery for ${_stop.name}?',
              style: const TextStyle(fontSize: 13.5),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: reasonC,
              decoration: const InputDecoration(
                labelText: 'Reason for cancellation (optional)',
                hintText: 'e.g. Customer unavailable / Refused order',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child:
            const Text('Go Back', style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Confirm Cancel',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    final reason = reasonC.text.trim();
    reasonC.dispose();

    if (confirmed == true && mounted) {
      setState(() => _saving = true);
      try {
        final nowIso = DateTime.now().toUtc().toIso8601String();
        await Supabase.instance.client.from('delivery_requests').update({
          'status': 'Canceled',
          'canceled_at': nowIso,
          'cancel_reason': reason.isEmpty ? null : reason,
        }).eq('id', _stop.id);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                backgroundColor: Colors.red,
                content: Text('Delivery marked as Canceled.')),
          );
          Navigator.pop(context);
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to cancel delivery: $e')),
          );
        }
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final requested = _stop.requestedAt;
    final phone = _stop.phone;
    final unitPrice = pricePerGallonFor(_stop.waterType);
    final feePerGal = _tierFeePerGallon;
    final totalAmount = _stop.gallons * (unitPrice + feePerGal);

    return Theme(
      data: AppTheme.driverTheme,
      child: Scaffold(
        backgroundColor: const Color(0xFFFAFBFD),
        appBar: AppBar(
          title: const Text('Delivery Details'),
          actions: [
            IconButton(
              tooltip: 'Report a problem with this delivery',
              icon: const Icon(Icons.warning_amber_rounded,
                  color: Colors.amberAccent),
              onPressed: () => showEmergencyReportSheet(context,
                  deliveryRequestId: widget.stop.id),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _card(
                      child: Row(
                        children: [
                          StopBadge(index: _stopIndex, size: 34),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(_stop.name,
                                    style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700)),
                                const SizedBox(height: 2),
                                Text(_stop.addressLine,
                                    style: const TextStyle(
                                        color: AppColors.textMuted,
                                        fontSize: 13)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    _card(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Order Details',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 16)),
                          _detailRow('Gallons', _gallonLabel(_stop.gallons)),
                          _detailRow(
                            'Water',
                            '${_stop.waterType == 'mineral' ? 'Mineral Water' : 'Purified Water'} - '
                                '${_stop.orderType == 'exchange' ? 'Exchange Container' : 'Refill Container'}',
                          ),
                          if (requested != null)
                            _detailRow('Ordered On',
                                '${formatLongDate(requested)} - ${formatTime12(requested)}'),
                          _detailRow('Location / Area', _stop.addressLine),
                          _detailRow('Total Amount to Pay',
                              '₱${totalAmount.toStringAsFixed(2)}'),
                        ],
                      ),
                    ),
                    if (phone != null)
                      _card(
                        child: InkWell(
                          onTap: () async {
                            await Clipboard.setData(ClipboardData(text: phone));
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text(
                                      'Number copied - paste it in your phone app.')),
                            );
                          },
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Customer Contact',
                                        style: TextStyle(
                                            fontWeight: FontWeight.w700)),
                                    const SizedBox(height: 8),
                                    Text(phone,
                                        style: const TextStyle(fontSize: 15)),
                                  ],
                                ),
                              ),
                              const Icon(Icons.phone, color: AppColors.primary),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 52,
                        child: OutlinedButton.icon(
                          onPressed: _saving ? null : _cancelDelivery,
                          icon: const Icon(Icons.cancel_outlined,
                              color: Colors.red),
                          label: const Text(
                            'Cancel Delivery',
                            style: TextStyle(
                                color: Colors.red, fontWeight: FontWeight.bold),
                          ),
                          style: OutlinedButton.styleFrom(
                            side:
                            const BorderSide(color: Colors.red, width: 1.5),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 52,
                        child: ElevatedButton.icon(
                          onPressed: _saving ? null : _startMarkDelivered,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: const Icon(Icons.photo_camera_outlined,
                              size: 20),
                          label: const Text('Delivered',
                              style: TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}