import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/pricing.dart';
import '../../services/delivery_fee_service.dart';
import '../../utils/validators.dart';
import '../../widgets/announcement_banner.dart';
import '../../widgets/water_ripple_scaffold.dart';
import '../../widgets/watery_button.dart';
import '../../theme/app_colors.dart';
import 'order_history_screen.dart';
import 'order_success_screen.dart';
import 'saved_locations_screen.dart';

class OrderWaterScreen extends StatefulWidget {
  const OrderWaterScreen({super.key});

  @override
  State<OrderWaterScreen> createState() => _OrderWaterScreenState();
}

class _OrderWaterScreenState extends State<OrderWaterScreen> {
  int _gallons = 1;
  final String _waterType = 'purified'; // only purified water is sold
  String _orderType = 'refill'; // 'exchange' | 'refill'
  bool _isLoading = false;

  String _addressLabel = 'Select a delivery location';
  dynamic _selectedAddressId;
  String? _selectedArea;

  int get _maxGallons => DeliveryFeeService.currentRates.maxGallonsPerOrder;
  double get _pricePerGallon => pricePerGallonFor(_waterType);
  FeeInfo get _feeInfo => deliveryFeeForArea(_selectedAddressId == null ? null : _selectedArea);

  // Estimate only: the server (create_order) calculates the real total.
  double get _deliveryFee => _feeInfo.isOutOfCoverage ? 0.0 : _gallons * _feeInfo.feePerGallon;
  double get _subtotal => _gallons * _pricePerGallon;
  double get _totalPrice => _subtotal + _deliveryFee;

  @override
  void initState() {
    super.initState();
    _initScreenData();
  }

  Future<void> _initScreenData() async {
    await DeliveryFeeService.fetchRates(refresh: true);
    if (mounted) setState(() {});
    await _loadLatestAddress();
  }

  void _applyAddress(Map<String, dynamic> addr, {String fallbackLabel = 'Home'}) {
    setState(() {
      _selectedAddressId = addr['id'];
      _selectedArea = addr['area'] as String?;
      _addressLabel = '${addr['label'] ?? fallbackLabel} (${addr['area'] ?? 'No area set'})';
    });
  }

  Future<void> _loadLatestAddress() async {
    try {
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (userId == null) return;
      final response = await Supabase.instance.client
          .from('customer_addresses')
          .select('id, label, area, latitude, longitude')
          .eq('customer_id', userId)
          .order('created_at', ascending: false)
          .limit(1);
      if (response.isNotEmpty && mounted && _selectedAddressId == null) {
        _applyAddress(Map<String, dynamic>.from(response.first));
      }
    } catch (e) {
      debugPrint('Error pre-loading saved location: $e');
    }
  }

  Future<void> _selectAddress() async {
    final result = await Navigator.push<dynamic>(
      context,
      MaterialPageRoute(builder: (_) => const SavedLocationsScreen(isPicker: true)),
    );
    if (result is Map && mounted) {
      _applyAddress(Map<String, dynamic>.from(result), fallbackLabel: 'Unnamed');
    }
  }

  void _changeGallons(int delta) {
    final next = _gallons + delta;
    if (next < 1) return;
    if (next > _maxGallons) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Maximum of $_maxGallons gallons per order.')),
      );
      return;
    }
    setState(() => _gallons = next);
  }

  Future<void> _confirmAndPlaceOrder() async {
    if (_isLoading) return;

    if (_selectedAddressId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a delivery location first.')),
      );
      return;
    }

    final feeInfo = _feeInfo;
    if (feeInfo.isOutOfCoverage) {
      showDialog(
        context: context,
        builder: (c) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.red, size: 28),
              SizedBox(width: 8),
              Expanded(child: Text('Outside delivery area', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18))),
            ],
          ),
          content: Text(feeInfo.coverageError ?? 'Selected address is outside our delivery area.'),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Confirm Your Order', style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Are you sure you want to place this order?',
                style: TextStyle(color: Color(0xFF334155), fontSize: 13.5)),
            const SizedBox(height: 14),
            _summaryRow('Gallons:', '$_gallons ${_gallons == 1 ? 'gallon' : 'gallons'}'),
            _summaryRow('Water Type:', 'Purified Water'),
            _summaryRow('Order Type:', _orderType == 'exchange' ? 'Exchange Container' : 'Refill Container'),
            _summaryRow('Subtotal ($_gallons × ₱${_pricePerGallon.toStringAsFixed(0)}):', '₱${_subtotal.toStringAsFixed(2)}'),
            _summaryRow('Delivery Fee ($_gallons × ₱${feeInfo.feePerGallon.toStringAsFixed(0)}):',
                '₱${_deliveryFee.toStringAsFixed(2)}'),
            const Divider(height: 16),
            _summaryRow('Total Price:', '₱${_totalPrice.toStringAsFixed(2)}', isTotal: true),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel', style: TextStyle(color: Colors.black54))),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Yes, Place Order', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed == true) await _placeOrder();
  }

  Widget _summaryRow(String label, String value, {bool isTotal = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: isTotal ? 14.5 : 13,
                color: isTotal ? const Color(0xFF0F172A) : const Color(0xFF64748B),
                fontWeight: isTotal ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: isTotal ? 15 : 13,
              fontWeight: FontWeight.bold,
              color: isTotal ? const Color(0xFF0284C7) : const Color(0xFF0F172A),
            ),
          ),
        ],
      ),
    );
  }

  /// The server checks the address and area, applies the current price and
  /// town fee, fills in the customer name and creates the order.
  Future<void> _placeOrder() async {
    if (_isLoading) return;
    setState(() => _isLoading = true);

    try {
      final row = await Supabase.instance.client.rpc('create_order', params: {
        'p_address_id': '$_selectedAddressId',
        'p_gallons': _gallons,
        'p_order_type': _orderType,
      });
      final order = Map<String, dynamic>.from(row as Map);
      if (!mounted) return;

      final route = MaterialPageRoute(
        builder: (_) => OrderSuccessScreen(
          gallons: (order['gallons_requested'] as num?)?.toInt() ?? _gallons,
          waterType: _waterType,
          pricePerGallon: _pricePerGallon,
          estimatedTotal: (order['total_amount'] as num?)?.toDouble() ?? _totalPrice,
          deliveryFee: (order['delivery_fee'] as num?)?.toDouble() ?? _deliveryFee,
          orderId: order['id'].toString(),
        ),
      );
      // This screen is both a bottom-bar tab (cannot be replaced) and a pushed
      // page (replace it so Back returns to Home).
      final nav = Navigator.of(context);
      if (nav.canPop()) {
        nav.pushReplacement(route);
      } else {
        nav.push(route);
        setState(() => _gallons = 1);
      }
    } catch (e) {
      if (mounted) InputErrorHandler.showErrorSnackBar(context, 'Could not place the order: ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Widget _typeChip({required bool selected, required String label, required VoidCallback onTap}) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? AppColors.primary : AppColors.panelGray,
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(color: selected ? Colors.white : Colors.black87, fontWeight: FontWeight.w600, fontSize: 13),
          ),
        ),
      ),
    );
  }

  Widget _roundButton(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white,
          border: Border.all(color: const Color(0xFFCFE0FB), width: 1.5),
        ),
        child: Icon(icon, color: AppColors.primary, size: 20),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final feeInfo = _feeInfo;
    final noAddress = _selectedAddressId == null;
    final blocked = !noAddress && feeInfo.isOutOfCoverage;

    return WaterRippleScaffold(
      appBar: AppBar(
        title: const Text('Order Water'),
        actions: [
          IconButton(
            tooltip: 'Order history',
            icon: const Icon(Icons.history),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const OrderHistoryScreen())),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const AnnouncementBanner(),
                    if (blocked) ...[
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEF2F2),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.red.shade300),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 24),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                feeInfo.coverageError ?? 'Selected location is outside our delivery area.',
                                style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B), fontWeight: FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    const Text('Exchange or Refill', style: TextStyle(color: AppColors.textMuted, fontSize: 13)),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        _typeChip(
                          selected: _orderType == 'exchange',
                          label: 'Exchange container',
                          onTap: () => setState(() => _orderType = 'exchange'),
                        ),
                        const SizedBox(width: 8),
                        _typeChip(
                          selected: _orderType == 'refill',
                          label: 'Refill my container',
                          onTap: () => setState(() => _orderType = 'refill'),
                        ),
                      ],
                    ),
                    if (_orderType == 'exchange') ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(color: Colors.amber.shade50, borderRadius: BorderRadius.circular(8)),
                        child: Text(
                          'No hole, or the hole must be covered, when exchanging your gallon container.',
                          style: TextStyle(fontSize: 11, color: Colors.amber.shade900),
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    const Text('Order Details', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 14),
                    const Text('Gallons', style: TextStyle(color: AppColors.textMuted)),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        border: Border.all(color: AppColors.border),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _roundButton(Icons.remove, () => _changeGallons(-1)),
                          Text('$_gallons', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                          _roundButton(Icons.add, () => _changeGallons(1)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Subtotal', style: TextStyle(fontSize: 15, color: AppColors.textMuted)),
                        Text('₱${_subtotal.toStringAsFixed(2)}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Delivery Fee', style: TextStyle(fontSize: 15, color: AppColors.textMuted)),
                              Text(
                                noAddress
                                    ? 'Choose a delivery location'
                                    : '${feeInfo.label} • $_gallons × ₱${feeInfo.feePerGallon.toStringAsFixed(2)}/gal',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: blocked ? Colors.red : AppColors.textMuted,
                                  fontWeight: blocked ? FontWeight.bold : FontWeight.normal,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        Text('₱${_deliveryFee.toStringAsFixed(2)}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                      decoration: BoxDecoration(color: AppColors.successBg, borderRadius: BorderRadius.circular(12)),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Total Price',
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: AppColors.successText)),
                          Text('₱${_totalPrice.toStringAsFixed(2)}',
                              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: AppColors.successText)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Divider(),
                    const SizedBox(height: 12),
                    const Text('Delivery Address', style: TextStyle(color: AppColors.textMuted, fontSize: 13)),
                    const SizedBox(height: 4),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            _addressLabel,
                            style: TextStyle(fontSize: 15, height: 1.35, color: noAddress ? Colors.red : Colors.black),
                          ),
                        ),
                        TextButton(
                          onPressed: _selectAddress,
                          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: Size.zero),
                          child: const Text('CHANGE', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
              child: WateryButton(
                label: blocked ? 'OUTSIDE DELIVERY AREA' : (_isLoading ? 'PLACING ORDER...' : 'PLACE ORDER'),
                icon: Icons.water_drop,
                onPressed: (blocked || _isLoading) ? null : _confirmAndPlaceOrder,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
