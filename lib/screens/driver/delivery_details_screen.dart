import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'emergency_report_sheet.dart';
import '../../services/delivery_fee_service.dart';

import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/pricing.dart';
import '../../services/driver_delivery_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_theme.dart';
import '../../utils/format.dart';
import '../../widgets/stop_badge.dart';
import 'delivery_completed_screen.dart';

/// Delivery Details (driver): who, what, where, plus the "Mark as
/// Delivered" action. Marking a delivery done still records the real sale
/// (order type, quantity, price; cash only) in the bottom sheet
/// before showing the "Delivery Completed!" screen.
class DeliveryDetailsScreen extends StatefulWidget {
  final DeliveryStop stop;
  final DriverStopsController controller;

  /// When true, the camera for the proof-of-delivery photo opens right away.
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

  @override
  void initState() {
    super.initState();
    if (widget.autoStartDelivered) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startMarkDelivered();
      });
    }
  }

  DeliveryStop get _stop => widget.stop;

  int get _stopIndex {
    final i = widget.controller.stops.indexWhere((s) => s.id == _stop.id);
    return i < 0 ? 0 : i;
  }

  /// Step 1 of "Mark as Delivered": the driver must take a proof-of-delivery
  /// photo with the camera (no gallery option) before the sale form opens.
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
          SnackBar(content: Text("Couldn't open the camera. Allow camera access and try again. ($e)")),
        );
        return;
      }
      if (!mounted) return;
      if (photo == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('A proof-of-delivery photo is required to mark this order delivered.')),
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
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Retake')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Use photo')),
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

  /// Uploads the captured photo and returns its storage path, or null on failure.
  Future<String?> _uploadProof() async {
    final photo = _proof;
    if (photo == null) return null;
    try {
      final bytes = await photo.readAsBytes();
      final path = 'order_${_stop.id}/${DateTime.now().millisecondsSinceEpoch}.jpg';
      await Supabase.instance.client.storage.from('delivery-proofs').uploadBinary(
        path,
        bytes,
        fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: false),
      );
      return path;
    } catch (e) {
      debugPrint('Proof upload failed: $e');
      return null;
    }
  }

  Future<void> _openCompleteDeliveryForm() async {
    final gallonsController = TextEditingController(text: _stop.gallons.toString());
    const waterType = 'purified'; // only purified water is sold
    String orderType = _stop.orderType;
    final priceController = TextEditingController(text: pricePerGallonFor(waterType).toStringAsFixed(2));
    String? gallonsError;
    String? priceError;
    final deliveryFee = await DeliveryFeeService.fetch();

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => Padding(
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
                const Text('Complete delivery', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                const Text('Enter the actual delivery data below.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
                const SizedBox(height: 16),
                const Text('Water type: Purified',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                const SizedBox(height: 12),
                const Text('Order type', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                const SizedBox(height: 6),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'refill', label: Text('Refill')),
                    ButtonSegment(value: 'exchange', label: Text('Exchange')),
                  ],
                  selected: {orderType},
                  onSelectionChanged: (v) => setSheetState(() => orderType = v.first),
                ),
                const SizedBox(height: 16),
                const Text('Place', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                const SizedBox(height: 4),
                Text(_stop.addressLine),
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: gallonsController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,1}'))],
                        onChanged: (_) => setSheetState(() => gallonsError = null),
                        decoration: InputDecoration(labelText: 'Quantity (gallons)', errorText: gallonsError),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: priceController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}'))],
                        onChanged: (_) => setSheetState(() => priceError = null),
                        decoration: InputDecoration(labelText: 'Price/gal (₱)', errorText: priceError),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Builder(builder: (_) {
                  final g = double.tryParse(gallonsController.text.trim()) ?? 0;
                  final pr = double.tryParse(priceController.text.trim()) ?? 0;
                  final feeTotal = g * deliveryFee;
                  final total = g * (pr + deliveryFee);
                  return Container(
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
                            Text('Delivery fee (₱${deliveryFee.toStringAsFixed(2)} per gallon)',
                                style: const TextStyle(fontSize: 12.5)),
                            Text('₱${feeTotal.toStringAsFixed(2)}',
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Total to collect', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                            Text('₱${total.toStringAsFixed(2)}',
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: Color(0xFF15803D))),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDCFCE7),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.payments_outlined, color: Color(0xFF15803D), size: 18),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Cash payment on delivery (paid in full)',
                          style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF15803D), fontSize: 12.5),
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
                      final gallons = double.tryParse(gallonsController.text.trim());
                      final price = double.tryParse(priceController.text.trim());
                      final gErr = (gallons == null || gallons <= 0) ? 'Enter at least 1 gallon' : null;
                      final pErr = (price == null || price <= 0) ? 'Enter a price above 0' : null;
                      if (gErr != null || pErr != null) {
                        setSheetState(() {
                          gallonsError = gErr;
                          priceError = pErr;
                        });
                        return;
                      }
                      Navigator.pop(sheetContext);
                      await _completeDelivery(
                        gallons: gallons!,
                        pricePerGallon: price!,
                        waterType: waterType,
                        orderType: orderType,
                        paidInFull: true, // cash only
                      );
                    },
                    child: const Text('Save & Mark Delivered'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // Controllers are intentionally not disposed here: the sheet is still
    // animating out when showModalBottomSheet's future completes.
  }

  Future<void> _completeDelivery({
    required double gallons,
    required double pricePerGallon,
    required String waterType,
    required String orderType,
    required bool paidInFull,
  }) async {
    setState(() => _saving = true);

    // Proof first: if the upload fails the delivery is NOT marked complete.
    final proofPath = await _uploadProof();
    if (proofPath == null) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't upload the proof photo. Check your connection and try again.")),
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
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed to record: ${result.error}')));
      return;
    }

    try {
      await Supabase.instance.client
          .from('delivery_requests')
          .update({'proof_photo_path': proofPath}).eq('id', _stop.id);
    } catch (e) {
      debugPrint('Saving proof path failed: $e');
    }

    if (result.forecastSyncFailed) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("Delivery saved, but today's forecast total couldn't be updated."),
        ),
      );
    }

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
          Text(label, style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
          const SizedBox(height: 2),
          Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final requested = _stop.requestedAt;
    final phone = _stop.phone;

    return Theme(
      data: AppTheme.driverTheme,
      child: Scaffold(
        backgroundColor: const Color(0xFFFAFBFD),
        appBar: AppBar(
          title: const Text('Delivery Details'),
          actions: [
            IconButton(
              tooltip: 'Report a problem with this delivery',
              icon: const Icon(Icons.warning_amber_rounded, color: Colors.amberAccent),
              onPressed: () => showEmergencyReportSheet(context, deliveryRequestId: widget.stop.id),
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
                                Text(_stop.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                                const SizedBox(height: 2),
                                Text(_stop.addressLine, style: const TextStyle(color: AppColors.textMuted, fontSize: 13)),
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
                          const Text('Order Details', style: TextStyle(fontWeight: FontWeight.w700)),
                          _detailRow('Gallons', '${_stop.gallons}'),
                          _detailRow(
                            'Water',
                            '${_stop.waterType == 'mineral' ? 'Mineral' : 'Purified'} - '
                                '${_stop.orderType == 'exchange' ? 'Exchange container' : 'Refill'}',
                          ),
                          if (requested != null) _detailRow('Ordered On', formatLongDate(requested)),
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
                              const SnackBar(content: Text('Number copied - paste it in your phone app.')),
                            );
                          },
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Customer Contact', style: TextStyle(fontWeight: FontWeight.w700)),
                                    const SizedBox(height: 8),
                                    Text(phone, style: const TextStyle(fontSize: 15)),
                                  ],
                                ),
                              ),
                              const Icon(Icons.phone, color: AppColors.primary),
                            ],
                          ),
                        ),
                      ),
                    _card(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Notes', style: TextStyle(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 8),
                          Text(
                            _stop.notes ?? 'No delivery notes.',
                            style: TextStyle(
                              fontSize: 14,
                              color: _stop.notes == null ? AppColors.textMuted : AppColors.textDark,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _saving ? null : _startMarkDelivered,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: _saving
                        ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                    )
                        : const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.photo_camera_outlined, size: 20),
                        SizedBox(width: 8),
                        Text('Delivered', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}