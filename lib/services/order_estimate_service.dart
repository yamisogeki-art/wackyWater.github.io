import 'package:supabase_flutter/supabase_flutter.dart';

class OrderEstimate {
  final DateTime nextOrderDate;
  final int gallons;
  const OrderEstimate({required this.nextOrderDate, required this.gallons});

  /// Whole calendar days from today to [nextOrderDate] (negative = overdue).
  int get daysUntil {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(nextOrderDate.year, nextOrderDate.month, nextOrderDate.day);
    return target.difference(today).inDays;
  }
}

/// Per-customer "next order" estimate - a simple, transparent RULE, not a
/// machine-learning model:
///
///   next order date = last delivered order + the customer's usual order
///                     frequency (or today + frequency if none yet)
///   suggested quantity = their usual gallons per order
///
/// The LSTM / LightGBM models in forecasting/ predict total daily demand for
/// the station and per barangay, not per-customer dates. Describe this
/// feature as a rule-based reorder reminder.
///
/// Returns null if the customer hasn't saved household info yet (or the
/// lookup fails).
class OrderEstimateService {
  static Future<OrderEstimate?> compute() async {
    final customerId = Supabase.instance.client.auth.currentUser?.id;
    if (customerId == null) return null;

    try {
      final household = await Supabase.instance.client
          .from('customer_household_info')
          .select('order_frequency_days, usual_gallons_per_order')
          .eq('customer_id', customerId)
          .maybeSingle();
      if (household == null) return null;

      final frequencyDays = (household['order_frequency_days'] as num?)?.toInt() ?? 0;
      final gallons = (household['usual_gallons_per_order'] as num?)?.toInt() ?? 0;
      if (frequencyDays <= 0 || gallons <= 0) return null;

      final lastOrder = await Supabase.instance.client
          .from('delivery_requests')
          .select('delivered_at, requested_at')
          .eq('customer_id', customerId)
          .eq('status', 'delivered')
          .order('delivered_at', ascending: false)
          .limit(1)
          .maybeSingle();

      final raw = lastOrder?['delivered_at'] ?? lastOrder?['requested_at'];
      final baseDate = raw != null ? (DateTime.tryParse('$raw')?.toLocal() ?? DateTime.now()) : DateTime.now();

      return OrderEstimate(nextOrderDate: baseDate.add(Duration(days: frequencyDays)), gallons: gallons);
    } catch (_) {
      return null;
    }
  }
}
