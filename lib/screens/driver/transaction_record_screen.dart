import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/pricing.dart';
import '../../constants/service_areas.dart';
import '../../services/delivery_fee_service.dart';
import '../../services/driver_delivery_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_theme.dart';

class TransactionRecordScreen extends StatefulWidget {
  final DeliveryStop? stop;
  final DriverStopsController? controller;
  final String? customerName;
  final String? location;
  final double? initialGallons;
  final String? initialWaterType;
  final bool showFormInitially;

  const TransactionRecordScreen({
    super.key,
    this.stop,
    this.controller,
    this.customerName,
    this.location,
    this.initialGallons,
    this.initialWaterType,
    this.showFormInitially = false,
  });

  @override
  State<TransactionRecordScreen> createState() =>
      _TransactionRecordScreenState();
}

class _TransactionRecordScreenState extends State<TransactionRecordScreen> {
  late final TextEditingController _userNameController;
  String _selectedArea = serviceableAreas.first;

  int _quantity = 2;
  String _waterType = 'purified';
  String _orderType = 'refill'; // 'refill' | 'exchange'
  bool _isSubmitting = false;

  double _deliveryFee = 0;

  XFile? _proofPhoto;
  final ImagePicker _picker = ImagePicker();

  Future<void> _takeProofPhoto() async {
    try {
      final photo = await _picker.pickImage(
        source: ImageSource.camera,
        preferredCameraDevice: CameraDevice.rear,
        imageQuality: 80,
        maxWidth: 1200,
      );
      if (photo != null && mounted) {
        setState(() => _proofPhoto = photo);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not capture photo: $e')),
        );
      }
    }
  }

  @override
  void initState() {
    super.initState();
    DeliveryFeeService.fetchTiers();
    if (widget.stop != null) {
      DeliveryFeeService.fetch().then((v) {
        if (mounted) setState(() => _deliveryFee = v);
      });
    }

    final name = widget.customerName ?? widget.stop?.name ?? '';
    final loc =
        widget.location ?? widget.stop?.addressLine ?? serviceableAreas.first;
    _userNameController = TextEditingController(text: name);
    if (serviceableAreas.contains(loc)) {
      _selectedArea = loc;
    }

    if (widget.initialGallons != null && widget.initialGallons! > 0) {
      _quantity = widget.initialGallons!.toInt();
    } else if (widget.stop != null) {
      _quantity = widget.stop!.gallons;
    }

    if (widget.initialWaterType != null) {
      _waterType = widget.initialWaterType!;
    } else if (widget.stop != null) {
      _waterType = widget.stop!.waterType;
    }

    if (widget.stop != null) {
      _orderType = widget.stop!.orderType;
    }
  }

  @override
  void dispose() {
    _userNameController.dispose();
    super.dispose();
  }

  double _deliveryFeeForArea(String area) {
    final lower = area.toLowerCase();
    if (lower.contains('ipil')) {
      return 15.0; // Zone 3 (30.01–60 km) tier
    }
    if (lower.contains('rt lim') || lower.contains('barangay')) {
      return 10.0; // Zone 2 (10.01–30 km) tier
    }
    return 5.0; // Zone 1 (0–10 km) tier
  }

  double get _pricePerGallon => pricePerGallonFor(_waterType);
  double get _feeForThisSale =>
      _deliveryFee > 0 ? _deliveryFee : _deliveryFeeForArea(_selectedArea);

  // Formula: (quantity * pricePerGallon) + (quantity * feePerGallon)
  double get _totalPrice {
    if (_quantity <= 0) return 0.0;
    final waterSubtotal = _quantity * _pricePerGallon;
    final deliveryCharge = _quantity * _feeForThisSale;
    return waterSubtotal + deliveryCharge;
  }

  String get _paymentCode => 'cod';

  Future<String?> _uploadProof(String driverId) async {
    final photo = _proofPhoto;
    if (photo == null) return null;
    final path = '$driverId/manual/${DateTime.now().millisecondsSinceEpoch}.jpg';
    await Supabase.instance.client.storage.from('delivery-proofs').upload(
      path,
      File(photo.path),
      fileOptions: const FileOptions(contentType: 'image/jpeg'),
    );
    return path;
  }

  Future<void> _submitRecord() async {
    final walkInName = _userNameController.text.trim();

    setState(() => _isSubmitting = true);
    final client = Supabase.instance.client;
    final now = DateTime.now();
    final dateStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    try {
      final me = client.auth.currentUser?.id;
      final proofPath = me == null ? null : await _uploadProof(me);

      await client.from('customer_transactions').insert({
        'customer_id': null,
        'customer_name': walkInName.isEmpty ? 'Walk-in customer' : walkInName,
        'transaction_date': dateStr,
        'gallons': _quantity.toDouble(),
        'price_per_gallon': _pricePerGallon,
        'delivery_fee_per_gallon': _feeForThisSale,
        'water_type': _waterType,
        'order_type': _orderType,
        'total_amount': _totalPrice,
        'amount_paid': _totalPrice,
        'status': 'paid',
        'payment_method': _paymentCode,
        'source_type': 'walk_in',
        'location': _selectedArea,
        if (proofPath != null) 'proof_photo_path': proofPath,
      });

      try {
        await client.rpc('upsert_daily_gallons', params: {
          'p_date': dateStr,
          'p_gallons': _quantity.toDouble(),
        });
      } catch (e) {
        debugPrint('upsert_daily_gallons notice: $e');
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF10B981),
            content: Text('Transaction Record Added Successfully!'),
          ),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error adding record: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Widget _quantityButton(IconData icon, VoidCallback onTap) {
    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      elevation: 1,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border:
            Border.all(color: AppColors.primary.withValues(alpha: 0.3)),
          ),
          child: Icon(icon, color: AppColors.primary, size: 20),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.driverTheme,
      child: Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        appBar: AppBar(
          title: const Text('Add Transaction Record'),
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF3C7),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFCD34D)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.directions_walk,
                        color: Color(0xFFB45309), size: 18),
                    SizedBox(width: 8),
                    Text(
                      'Customer Type: Walk-in Sale',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: Color(0xFFB45309),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Customer Name',
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: Color(0xFF64748B)),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _userNameController,
                maxLength: 60,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(
                  hintText: 'Customer name (optional e.g. Store A)',
                  counterText: '',
                  prefixIcon:
                  const Icon(Icons.person_outline, color: AppColors.primary),
                  filled: true,
                  fillColor: Colors.white,
                  contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Select Location',
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: Color(0xFF64748B)),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<String>(
                initialValue: _selectedArea,
                isExpanded: true,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.location_on_outlined,
                      color: AppColors.primary),
                  filled: true,
                  fillColor: Colors.white,
                  contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                items: serviceableAreas
                    .map((area) => DropdownMenuItem(
                  value: area,
                  child: Text(area, overflow: TextOverflow.ellipsis),
                ))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _selectedArea = v);
                },
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Water Type',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              color: Color(0xFF64748B)),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 15),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          child: const Text(
                            'Purified Water',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Order Type',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              color: Color(0xFF64748B)),
                        ),
                        const SizedBox(height: 6),
                        DropdownButtonFormField<String>(
                          initialValue: _orderType,
                          isExpanded: true,
                          decoration: InputDecoration(
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          items: const [
                            DropdownMenuItem(
                                value: 'refill',
                                child: Text('Refill',
                                    overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem(
                                value: 'exchange',
                                child: Text('Exchange',
                                    overflow: TextOverflow.ellipsis)),
                          ],
                          onChanged: (val) {
                            if (val != null) setState(() => _orderType = val);
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text(
                'Quantity (Gallons)',
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: Color(0xFF64748B)),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$_quantity Gallon${_quantity == 1 ? '' : 's'}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                              color: Color(0xFF1E293B),
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            'Purified Water (${_orderType == 'exchange' ? 'Exchange' : 'Refill'})',
                            style: const TextStyle(
                                fontSize: 12, color: Color(0xFF94A3B8)),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _quantityButton(Icons.remove, () {
                          setState(() =>
                          _quantity = _quantity > 1 ? _quantity - 1 : 1);
                        }),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            '$_quantity',
                            style: const TextStyle(
                                fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                        ),
                        _quantityButton(Icons.add, () {
                          setState(() => _quantity++);
                        }),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFBFDBFE)),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Price Per Gallon:',
                            style: TextStyle(
                                fontSize: 13, color: Color(0xFF1E40AF))),
                        Text(
                          '₱${_pricePerGallon.toStringAsFixed(2)}',
                          style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1E40AF)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Delivery Fee Per Gallon:',
                            style: TextStyle(
                                fontSize: 13, color: Color(0xFF1E40AF))),
                        Text(
                          '₱${_feeForThisSale.toStringAsFixed(2)}',
                          style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1E40AF)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Divider(height: 1, color: Color(0xFF93C5FD)),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Total Amount Paid:',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1E3A8A)),
                        ),
                        Text(
                          '₱${_totalPrice.toStringAsFixed(2)}',
                          style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF1E3A8A)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Proof of Delivery (Camera Photo)',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: Color(0xFF64748B)),
                  ),
                  if (_proofPhoto != null)
                    TextButton(
                      onPressed: () => setState(() => _proofPhoto = null),
                      child: const Text(
                        'Remove Photo',
                        style: TextStyle(
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                            fontSize: 12),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Container(
                height: 160,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                      color: const Color(0xFFCBD5E1), width: 1.5),
                ),
                child: _proofPhoto != null
                    ? ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: Image.file(
                          File(_proofPhoto!.path),
                          fit: BoxFit.cover,
                        ),
                      ),
                      Positioned(
                        right: 8,
                        top: 8,
                        child: CircleAvatar(
                          backgroundColor:
                          Colors.black.withValues(alpha: 0.6),
                          child: IconButton(
                            icon: const Icon(Icons.refresh,
                                color: Colors.white, size: 20),
                            onPressed: _takeProofPhoto,
                            tooltip: 'Retake Photo',
                          ),
                        ),
                      ),
                    ],
                  ),
                )
                    : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.camera_alt_outlined,
                        size: 36, color: Color(0xFF94A3B8)),
                    const SizedBox(height: 8),
                    const Text(
                      'Capture Photo Proof of Delivery',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF64748B)),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 10),
                      ),
                      onPressed: _takeProofPhoto,
                      icon: const Icon(Icons.camera_alt, size: 18),
                      label: const Text(
                        'Open Camera',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton(
                  onPressed: _isSubmitting ? null : _submitRecord,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 2,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: _isSubmitting
                      ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2.5),
                  )
                      : const Text(
                    'SAVE TRANSACTION RECORD',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5),
                  ),
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}