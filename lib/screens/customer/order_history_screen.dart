import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../widgets/water_ripple_scaffold.dart';
import '../../constants/pricing.dart';
import '../../services/delivery_fee_service.dart';
import '../../utils/validators.dart';

typedef Rows = List<Map<String, dynamic>>;

class OrderHistoryScreen extends StatefulWidget {
  const OrderHistoryScreen({super.key});

  @override
  State<OrderHistoryScreen> createState() => _OrderHistoryScreenState();
}

class _OrderHistoryScreenState extends State<OrderHistoryScreen> {
  late final Stream<Rows> _historyStream;
  late final Stream<Rows> _transactionsStream;

  @override
  void initState() {
    super.initState();
    final client = Supabase.instance.client;
    final userId = client.auth.currentUser?.id;

    _historyStream = userId == null
        ? Stream<Rows>.value(<Map<String, dynamic>>[])
        : client
        .from('delivery_requests')
        .stream(primaryKey: ['id'])
        .eq('customer_id', userId)
        .order('requested_at', ascending: false);

    _transactionsStream = userId == null
        ? Stream<Rows>.value(<Map<String, dynamic>>[])
        : client
        .from('customer_transactions')
        .stream(primaryKey: ['id'])
        .eq('customer_id', userId);
  }

  (String, Color, Color) _pill(String status) {
    switch (status) {
      case 'delivered':
        return ('Delivered', AppColors.statusDelivered, AppColors.statusDeliveredBg);
      case 'in_transit':
        return ('On the way', AppColors.statusInTransit, AppColors.statusInTransitBg);
      case 'assigned':
        return ('Assigned', AppColors.statusAssigned, AppColors.statusAssignedBg);
      case 'cancelled':
        return ('Cancelled', AppColors.statusCredit, AppColors.statusCreditBg);
      default:
        return ('Pending', AppColors.statusPending, AppColors.statusPendingBg);
    }
  }

  /// Returns (price, isEstimate): the recorded sale first, then the total
  /// saved on the order, then (for very old orders) an estimate.
  (double, bool) _resolvePrice(Map<String, dynamic> order, Map<String, dynamic>? tx) {
    if (tx != null) {
      final txTotal = (tx['total_amount'] as num?)?.toDouble();
      if (txTotal != null) return (txTotal, false);
      final g = (tx['gallons'] as num?)?.toDouble();
      final p = (tx['price_per_gallon'] as num?)?.toDouble();
      if (g != null && p != null) {
        final fee = (tx['delivery_fee_per_gallon'] as num?)?.toDouble() ?? 0;
        return (g * (p + fee), false);
      }
    }

    final orderTotal = (order['total_amount'] as num?)?.toDouble();
    if (orderTotal != null) return (orderTotal, false);

    final gallons = ((order['gallons_requested'] as num?) ?? 0).toDouble();
    final waterType = (order['water_type'] as String?) ?? 'purified';
    final storedFee = (order['delivery_fee'] as num?)?.toDouble();
    final fee = storedFee ?? gallons * DeliveryFeeService.currentRates.feeForArea(order['area'] as String?);
    return (gallons * pricePerGallonFor(waterType) + fee, true);
  }

  Future<void> _cancelOrderWithReason(Map<String, dynamic> order) async {
    final reasonC = TextEditingController();
    String? error;

    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Cancel Order', style: TextStyle(fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Are you sure you want to cancel order #${order['id']}?',
                style: const TextStyle(color: Color(0xFF334155), fontSize: 13.5),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: reasonC,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: 'Reason for cancellation',
                  hintText: 'e.g. Changed my mind / Duplicate order',
                  border: const OutlineInputBorder(),
                  errorText: error,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, null),
              child: const Text('Keep Order', style: TextStyle(color: Colors.black54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                final text = reasonC.text.trim();
                if (text.isEmpty) {
                  setDialogState(() => error = 'Please enter a reason for cancelling');
                  return;
                }
                Navigator.pop(dialogContext, text);
              },
              child: const Text('Confirm Cancellation', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
    reasonC.dispose();

    if (reason == null || !mounted) return;

    try {
      // Only a still-pending order can be cancelled (checked by the server).
      final cancelled = await Supabase.instance.client
          .rpc('cancel_my_order', params: {'p_order_id': '${order['id']}', 'p_reason': reason});

      if (!mounted) return;

      if (cancelled != true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('This order can no longer be cancelled. It may already be assigned.'),
          ),
        );
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(backgroundColor: Colors.red, content: Text('Order has been cancelled.')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to cancel order: ${friendlyError(e)}')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return WaterRippleScaffold(
      appBar: AppBar(title: const Text('Order History')),
      body: StreamBuilder<Rows>(
        stream: _historyStream,
        builder: (context, orderSnapshot) {
          return StreamBuilder<Rows>(
            stream: _transactionsStream,
            builder: (context, txSnapshot) {
              if (orderSnapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Could not load your order history.\n${friendlyError(orderSnapshot.error)}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.red),
                    ),
                  ),
                );
              }
              if (orderSnapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }

              final history = orderSnapshot.data ?? <Map<String, dynamic>>[];
              // If the transactions stream errors, we simply fall back to
              // the order's own total or an estimate.
              final transactions = txSnapshot.data ?? <Map<String, dynamic>>[];

              final txByOrderId = <dynamic, Map<String, dynamic>>{
                for (final t in transactions)
                  if (t['delivery_request_id'] != null) t['delivery_request_id']: t,
              };

              if (history.isEmpty) {
                return const Center(child: Text('No order history found.'));
              }

              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                itemCount: history.length,
                separatorBuilder: (context, index) =>
                const Divider(height: 1, color: AppColors.border),
                itemBuilder: (context, index) {
                  final order = history[index];

                  final requestedAtRaw = order['requested_at']?.toString();
                  final date = requestedAtRaw == null
                      ? null
                      : DateTime.tryParse(requestedAtRaw)?.toLocal();

                  final status = (order['status'] as String?) ?? 'pending';
                  final gallons = (order['gallons_requested'] as num?) ?? 0;
                  final tx = txByOrderId[order['id']];
                  final isPending = status == 'pending';
                  final isCancelled = status == 'cancelled';
                  final notes = (order['notes'] as String?)?.trim() ?? '';
                  final cancelReason = (order['cancel_reason'] as String?)?.trim() ?? '';

                  final (price, isEstimate) = _resolvePrice(order, tx);
                  final (pillLabel, pillFg, pillBg) = _pill(status);

                  // Older cancellations stored the reason inside `notes`, so
                  // keep showing those in red when there is no cancel_reason.
                  final legacyCancelNote = isCancelled && cancelReason.isEmpty;

                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: AppColors.primaryLight,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Icon(Icons.water_drop, color: Color(0xFF3B9BF0)),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    date == null ? 'Unknown date' : formatLongDate(date),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '$gallons ${gallons == 1 ? 'gallon' : 'gallons'}',
                                    style: const TextStyle(
                                      color: AppColors.textMuted,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  '${isEstimate ? 'est. ' : ''}₱${price.toStringAsFixed(2)}',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: isEstimate ? 14 : 15,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: pillBg,
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    pillLabel,
                                    style: TextStyle(
                                      color: pillFg,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        if (notes.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            notes,
                            style: TextStyle(
                              fontSize: 12,
                              color: legacyCancelNote ? Colors.red : AppColors.textMuted,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                        if (isCancelled && cancelReason.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            cancelReason.startsWith('Driver:') ? 'Not delivered - $cancelReason' : 'Cancelled: $cancelReason',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.red,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                        if (isPending) ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerRight,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.red,
                                side: const BorderSide(color: Colors.red),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                              ),
                              onPressed: () => _cancelOrderWithReason(order),
                              icon: const Icon(Icons.cancel_outlined, size: 16),
                              label: const Text(
                                'Cancel Order',
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}