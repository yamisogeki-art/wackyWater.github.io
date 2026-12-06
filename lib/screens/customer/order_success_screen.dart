import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';
import 'order_history_screen.dart';

/// Confirmation screen shown after an order is placed.
///
/// The values passed in by the order screen are used immediately, then
/// replaced by what was actually saved in `delivery_requests` once the row
/// has been fetched by [orderId]. If the fetch fails, the passed-in values
/// stay on screen.
class OrderSuccessScreen extends StatefulWidget {
  final int gallons;
  final String waterType;
  final double pricePerGallon;
  final double estimatedTotal;
  final String orderId;
  final double deliveryFeePerGallon;
  final double? deliveryFee;

  const OrderSuccessScreen({
    super.key,
    required this.gallons,
    required this.waterType,
    required this.pricePerGallon,
    required this.estimatedTotal,
    required this.orderId,
    this.deliveryFeePerGallon = 0,
    this.deliveryFee,
  });

  double get effectiveDeliveryFee => deliveryFee ?? (gallons * deliveryFeePerGallon);

  @override
  State<OrderSuccessScreen> createState() => _OrderSuccessScreenState();
}

class _OrderSuccessScreenState extends State<OrderSuccessScreen> {
  Map<String, dynamic>? _order;
  bool _loading = true;
  bool _fetchFailed = false;

  @override
  void initState() {
    super.initState();
    _loadOrder();
  }

  Future<void> _loadOrder() async {
    try {
      final row = await Supabase.instance.client
          .from('delivery_requests')
          .select('id, gallons_requested, water_type, delivery_fee, total_amount, area, status')
          .eq('id', widget.orderId)
          .maybeSingle();

      if (!mounted) return;
      setState(() {
        _order = row;
        _fetchFailed = row == null;
        _loading = false;
      });
    } catch (e) {
      debugPrint('Could not load order ${widget.orderId}: $e');
      if (!mounted) return;
      setState(() {
        _fetchFailed = true;
        _loading = false;
      });
    }
  }

  // Saved values win; the values passed in are the fallback.
  int get _gallons => (_order?['gallons_requested'] as num?)?.toInt() ?? widget.gallons;

  String get _waterType => (_order?['water_type'] as String?) ?? widget.waterType;

  double get _deliveryFee =>
      (_order?['delivery_fee'] as num?)?.toDouble() ?? widget.effectiveDeliveryFee;

  double get _total =>
      (_order?['total_amount'] as num?)?.toDouble() ?? widget.estimatedTotal;

  String? get _area => _order?['area'] as String?;

  /// Price per gallon as saved on the order (total minus fee, per gallon).
  double get _pricePerGallon {
    final g = _gallons;
    if (_order == null || g <= 0) return widget.pricePerGallon;
    return (_total - _deliveryFee) / g;
  }

  @override
  Widget build(BuildContext context) {
    final gallons = _gallons;
    final fee = _deliveryFee;
    final area = _area;

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(title: const Text('Order Water')),
      body: SafeArea(
        child: Column(
          children: [
            if (_loading) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: AppColors.successBg,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: const BoxDecoration(
                              color: AppColors.successGreen,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.check, color: Colors.white, size: 26),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Order Placed Successfully!',
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold,
                                    color: AppColors.successText,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Order #${widget.orderId} has been received.',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: Color(0xFF3F7A55),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 28),
                    const Text(
                      'Order Summary',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    _row('Gallons', '$gallons ${gallons == 1 ? 'gallon' : 'gallons'}'),
                    _row('Water Type', _waterType == 'mineral' ? 'Mineral' : 'Purified'),
                    _row('Price per Gallon', '₱${_pricePerGallon.toStringAsFixed(2)}'),
                    if (area != null && area.isNotEmpty) _row('Area', area),
                    if (fee > 0) _row('Delivery Fee', '₱${fee.toStringAsFixed(2)}'),
                    _row('Total Price', '₱${_total.toStringAsFixed(2)}'),
                    _row(
                      'Estimated Delivery',
                      'To be scheduled',
                      note: "(based on your area's route)",
                      isLast: true,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Your final price is confirmed when the order is delivered.',
                      style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                    ),
                    if (_fetchFailed) ...[
                      const SizedBox(height: 8),
                      const Text(
                        'Showing the details from your device. Open your order history to see the saved order.',
                        style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
              child: SizedBox(
                height: 52,
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () => Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(builder: (_) => const OrderHistoryScreen()),
                  ),
                  // Back from history returns to the home screen.
                  child: const Text(
                    'VIEW ORDER HISTORY',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(String label, String value, {String? note, bool isLast = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        border: isLast ? null : const Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 15, color: AppColors.textMuted)),
          const SizedBox(width: 16),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  value,
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
                if (note != null)
                  Text(
                    note,
                    textAlign: TextAlign.right,
                    style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}