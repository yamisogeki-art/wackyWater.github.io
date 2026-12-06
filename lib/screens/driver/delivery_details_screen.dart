import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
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

  DeliveryStop get _stop => widget.stop;

  int get _stopIndex {
    final i = widget.controller.stops.indexWhere((s) => s.id == _stop.id);
    return i < 0 ? 0 : i;
  }

  /// The amount saved when the customer ordered. Only very old orders (made
  /// before create_order existed) fall back to today's prices.
  double get _totalToCollect {
    final saved = _stop.totalAmount;
    if (saved != null) return saved;
    final rates = DeliveryFeeService.currentRates;
    return _stop.gallons * (pricePerGallonFor(_stop.waterType) + rates.feeForArea(_stop.area));
  }

  double get _feeTotal => _stop.deliveryFee ?? _stop.gallons * DeliveryFeeService.currentRates.feeForArea(_stop.area);

  @override
  void initState() {
    super.initState();
    if (_stop.totalAmount == null) {
      DeliveryFeeService.fetchRates().then((_) {
        if (mounted) setState(() {});
      });
    }
    if (widget.autoStartDelivered) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startMarkDelivered();
      });
    }
  }

  String _gallonLabel(num qty) {
    final formatted = qty == qty.roundToDouble() ? qty.toInt().toString() : qty.toStringAsFixed(1);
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
          const SnackBar(content: Text("Couldn't open the camera. Allow camera access and try again.")),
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
          content: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(bytes, fit: BoxFit.cover)),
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
    await _openCompleteDeliveryForm(photo);
  }

  Future<String?> _uploadProof(XFile photo) async {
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

  Future<void> _openCompleteDeliveryForm(XFile photo) async {
    String orderType = _stop.orderType;
    bool cashReceived = true;
    final total = _totalToCollect;
    final fee = _feeTotal;

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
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
                  const Text('Complete delivery', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  const Text(
                    'Quantity and price are the ones the customer ordered.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  Text('${_gallonLabel(_stop.gallons)} · Purified water',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 4),
                  Text(_stop.addressLine, style: const TextStyle(color: AppColors.textMuted)),
                  const SizedBox(height: 16),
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
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xFFF1F5F9), borderRadius: BorderRadius.circular(10)),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Delivery fee', style: TextStyle(fontSize: 12.5)),
                            Text(money(fee), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Total to collect', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                            Text(money(total),
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: Color(0xFF15803D))),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: cashReceived,
                    onChanged: (v) => setSheetState(() => cashReceived = v),
                    title: const Text('Cash received in full', style: TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(
                      cashReceived
                          ? 'Saved as paid now. It cannot be edited later.'
                          : 'Saved as unpaid. Record the payment later in Collections.',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(sheetContext, true),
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
    if (confirmed != true || !mounted) return;
    await _completeDelivery(photo: photo, orderType: orderType, cashReceived: cashReceived);
  }

  Future<void> _completeDelivery({required XFile photo, required String orderType, required bool cashReceived}) async {
    setState(() => _saving = true);

    final proofPath = await _uploadProof(photo);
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
      proofPath: proofPath,
      orderType: orderType,
      cashCollected: cashReceived,
    );
    if (!mounted) return;
    setState(() => _saving = false);

    if (!result.ok) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not complete: ${result.error}')));
      return;
    }

    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => DeliveryCompletedScreen(
          customerName: _stop.name,
          location: _stop.addressLine,
          gallons: _stop.gallons.toDouble(),
          waterType: _stop.waterType,
          completedAt: DateTime.now(),
          totalAmount: result.totalAmount ?? _totalToCollect,
          paid: cashReceived,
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

  Future<void> _callCustomer(String phone) async {
    final uri = Uri(scheme: 'tel', path: phone);
    var ok = false;
    try {
      ok = await launchUrl(uri);
    } catch (_) {}
    if (!ok && mounted) {
      await Clipboard.setData(ClipboardData(text: phone));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the phone app. Number copied.')),
      );
    }
  }

  Future<void> _cancelDelivery() async {
    final reasonC = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cannot deliver?', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('The order for ${_stop.name} will be marked cancelled and the admin will see your reason.',
                style: const TextStyle(fontSize: 13.5)),
            const SizedBox(height: 14),
            TextField(
              controller: reasonC,
              decoration: const InputDecoration(
                labelText: 'Reason',
                hintText: 'e.g. Customer not home / Refused order',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Go Back')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Cancel delivery'),
          ),
        ],
      ),
    );
    final reason = reasonC.text.trim();
    reasonC.dispose();
    if (confirmed != true || !mounted) return;

    setState(() => _saving = true);
    final err = await widget.controller.cancelStop(_stop.id, reason);
    if (!mounted) return;
    setState(() => _saving = false);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed to cancel delivery: $err')));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(backgroundColor: Colors.red, content: Text('Delivery cancelled.')),
    );
    Navigator.pop(context);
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
              icon: const Icon(Icons.warning_amber_rounded, color: Colors.orange),
              onPressed: () => showEmergencyReportSheet(context, deliveryRequestId: widget.stop.id),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (_saving) const LinearProgressIndicator(minHeight: 2),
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
                          const Text('Order Details', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                          _detailRow('Gallons', _gallonLabel(_stop.gallons)),
                          _detailRow(
                            'Water',
                            '${_stop.waterType == 'mineral' ? 'Mineral Water' : 'Purified Water'} - '
                                '${_stop.orderType == 'exchange' ? 'Exchange Container' : 'Refill Container'}',
                          ),
                          if (requested != null)
                            _detailRow('Ordered On', '${formatLongDate(requested)} - ${formatTime12(requested)}'),
                          _detailRow('Location / Area', _stop.addressLine),
                          if (_stop.notes != null) _detailRow('Notes', _stop.notes!),
                          _detailRow('Total Amount to Collect', money(_totalToCollect)),
                        ],
                      ),
                    ),
                    if (phone != null)
                      _card(
                        child: InkWell(
                          onTap: () => _callCustomer(phone),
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
                          icon: const Icon(Icons.cancel_outlined, color: Colors.red),
                          label: const Text('Cannot deliver', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: Colors.red, width: 1.5),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: const Icon(Icons.photo_camera_outlined, size: 20),
                          label: const Text('Delivered', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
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
