import 'package:flutter/material.dart';
import '../../services/translations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../widgets/water_ripple_scaffold.dart';
import '../payments/date_range_filter_bar.dart';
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
  DateTimeRange? _range; // null = all dates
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
        return (tr('Delivered'), AppColors.statusDelivered, AppColors.statusDeliveredBg);
      case 'in_transit':
        return (tr('On the way'), AppColors.statusInTransit, AppColors.statusInTransitBg);
      case 'assigned':
        return (tr('Assigned'), AppColors.statusAssigned, AppColors.statusAssignedBg);
      case 'cancelled':
        return (tr('Cancelled'), AppColors.statusCredit, AppColors.statusCreditBg);
      default:
        return (tr('Pending'), AppColors.statusPending, AppColors.statusPendingBg);
    }
  }

  /// Returns (price, isEstimate): the recorded sale first, then the total
  /// saved on the order, then (for very old orders) an estimate.
  (double, bool) _resolvePrice(Map<String, dynamic> order, Map<String, dynamic>? tx) {
    // Old records sometimes saved 0 instead of the real amount: treat 0 as missing.
    double? pos(dynamic v) {
      final d = (v as num?)?.toDouble();
      return d != null && d > 0 ? d : null;
    }

    if (tx != null) {
      final txTotal = pos(tx['total_amount']) ?? pos(tx['amount']);
      if (txTotal != null) return (txTotal, false);
      final g = pos(tx['gallons']);
      final p = pos(tx['price_per_gallon']);
      if (g != null && p != null) {
        final fee = (tx['delivery_fee_per_gallon'] as num?)?.toDouble() ?? 0;
        return (g * (p + fee), false);
      }
    }

    final orderTotal = pos(order['total_amount']);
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
          title: Text(tr('Cancel Order'), style: TextStyle(fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('Are you sure you want to cancel order #{0}?', [order['id']]),
                style: TextStyle(color: Color(0xFF334155), fontSize: 13.5),
              ),
              SizedBox(height: 14),
              TextField(
                controller: reasonC,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: tr('Reason for cancellation'),
                  hintText: tr('e.g. Changed my mind / Duplicate order'),
                  border: OutlineInputBorder(),
                  errorText: error,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, null),
              child: Text(tr('Keep Order'), style: TextStyle(color: Colors.black54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                final text = reasonC.text.trim();
                if (text.isEmpty) {
                  setDialogState(() => error = tr('Please enter a reason for cancelling'));
                  return;
                }
                Navigator.pop(dialogContext, text);
              },
              child: Text(tr('Confirm Cancellation'), style: TextStyle(fontWeight: FontWeight.bold)),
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
          SnackBar(
            content: Text(tr('This order can no longer be cancelled. It may already be assigned.')),
          ),
        );
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(backgroundColor: Colors.red, content: Text(tr('Order has been cancelled.'))),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Failed to cancel order: {0}', [friendlyError(e)]))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return WaterRippleScaffold(
      appBar: AppBar(title: Text(tr('Order History'))),
      body: StreamBuilder<Rows>(
        stream: _historyStream,
        builder: (context, orderSnapshot) {
          return StreamBuilder<Rows>(
            stream: _transactionsStream,
            builder: (context, txSnapshot) {
              if (orderSnapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      tr('Could not load your order history.\n{0}', [friendlyError(orderSnapshot.error)]),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.red),
                    ),
                  ),
                );
              }
              if (orderSnapshot.connectionState == ConnectionState.waiting) {
                return Center(child: CircularProgressIndicator());
              }

              final allHistory = orderSnapshot.data ?? <Map<String, dynamic>>[];
              // Only a date filter on this page (no barangay filter).
              final history = allHistory
                  .where((o) => DateRangeFilterBar.contains(_range, DateTime.tryParse('${o['requested_at']}')?.toLocal()))
                  .toList();
              // If the transactions stream errors, we simply fall back to
              // the order's own total or an estimate.
              final transactions = txSnapshot.data ?? <Map<String, dynamic>>[];

              final txByOrderId = <dynamic, Map<String, dynamic>>{
                for (final t in transactions)
                  if (t['delivery_request_id'] != null) t['delivery_request_id']: t,
              };

              if (allHistory.isEmpty) {
                return Center(child: Text(tr('No order history found.')));
              }

              return Column(children: [
  Padding(
    padding: EdgeInsets.fromLTRB(20, 20, 20, 4),
    child: DateRangeFilterBar(range: _range, onChanged: (r) => setState(() => _range = r)),
  ),
  Expanded(child: history.isEmpty ? Center(child: Text(tr('No orders match these filters.'))) : ListView.separated(
                padding: EdgeInsets.fromLTRB(20, 8, 20, 16),
                itemCount: history.length,
                separatorBuilder: (context, index) =>
                Divider(height: 1, color: AppColors.border),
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
                  // Delivered but not (fully) paid: from the sale row of this order.
                  final txTotal = (tx?['total_amount'] as num?) ?? (tx?['amount'] as num?) ?? 0;
                  final txPaid = (tx?['amount_paid'] as num?) ?? 0;
                  final isUnpaid = status == 'delivered' && tx != null &&
                      (tx['status'] == 'unpaid' || txPaid + 0.005 < txTotal);

                  // Older cancellations stored the reason inside `notes`, so
                  // keep showing those in red when there is no cancel_reason.
                  final legacyCancelNote = isCancelled && cancelReason.isEmpty;

                  return Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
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
                              child: Icon(Icons.water_drop, color: Color(0xFF3B9BF0)),
                            ),
                            SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    date == null ? tr('Unknown date') : formatLongDate(date),
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                    ),
                                  ),
                                  SizedBox(height: 2),
                                  Text(
                                    '${gallons} ${gallons == 1 ? tr('gallon') : tr('gallons')}',
                                    style: TextStyle(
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
                                  '${isEstimate ? tr('est. ') : ''}₱${price.toStringAsFixed(2)}',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: isEstimate ? 14 : 15,
                                  ),
                                ),
                                SizedBox(height: 6),
                                Container(
                                  padding: EdgeInsets.symmetric(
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
                                if (isUnpaid) ...[
                                  SizedBox(height: 4),
                                  Container(
                                    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: Color(0xFFFEE2E2),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      tr('Unpaid'),
                                      style: TextStyle(color: Color(0xFFB91C1C), fontSize: 11.5, fontWeight: FontWeight.w800),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                        if (notes.isNotEmpty) ...[
                          SizedBox(height: 6),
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
                          SizedBox(height: 6),
                          Text(
                            cancelReason.startsWith('Driver:') ? tr('Not delivered - {0}', [cancelReason]) : tr('Cancelled: {0}', [cancelReason]),
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.red,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                        if (isPending) ...[
                          SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerRight,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.red,
                                side: BorderSide(color: Colors.red),
                                padding: EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                              ),
                              onPressed: () => _cancelOrderWithReason(order),
                              icon: Icon(Icons.cancel_outlined, size: 16),
                              label: Text(
                                tr('Cancel Order'),
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              )),
]);
            },
          );
        },
      ),
    );
  }
}