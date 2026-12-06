import 'package:flutter/material.dart';

// =============================================================================
// Shared settings and helpers for the payment / damaged-gallon / transaction screens,
// set to the WackySmart tables (see supabase/01_wackysmart_update.sql).
// =============================================================================

// Orders (delivery requests)
const String kOrdersTable = 'delivery_requests';
const String kOrderStatusCol = 'status';
const String kOrderDeliveredValue = 'delivered';
const String kOrderDeliveredAtCol = 'delivered_at';
const String kOrderDriverCol = 'driver_id'; // '' = do not filter the driver's list by driver
const List<String> kOrderCustomerIdKeys = ['customer_id', 'user_id'];
const List<String> kOrderCustomerNameKeys = ['customer_name', 'full_name', 'name'];
const List<String> kOrderQtyKeys = ['gallons_requested', 'gallons'];
const List<String> kOrderAmountKeys = ['total_amount'];
const double kPricePerGallon = 20; // only for very old orders saved without a total

// Customers are rows of `profiles` with role = 'customer'.
const String kCustomersTable = 'profiles';
const String kCustomerNameCol = 'full_name';
const String kCustomerRoleCol = 'role';
const String kCustomerRoleValue = 'customer';

dynamic pick(Map<String, dynamic> row, List<String> keys) {
  for (final k in keys) {
    if (row[k] != null) return row[k];
  }
  return null;
}

double toD(dynamic v) => v is num ? v.toDouble() : (double.tryParse('$v') ?? 0);

String peso(num v) => '₱${v.toStringAsFixed(2)}';

String hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

class OrderRow {
  OrderRow(this.raw);
  final Map<String, dynamic> raw;

  String get id => '${raw['id']}';
  String? get customerId => pick(raw, kOrderCustomerIdKeys)?.toString();
  String get customerName => (pick(raw, kOrderCustomerNameKeys) ?? 'Customer').toString();
  double get gallons => toD(pick(raw, kOrderQtyKeys));
  double get amount {
    final a = pick(raw, kOrderAmountKeys);
    return a != null ? toD(a) : gallons * kPricePerGallon;
  }

  DateTime? get deliveredAt => DateTime.tryParse('${raw[kOrderDeliveredAtCol]}')?.toLocal();
}

List<OrderRow> orderRows(dynamic rows) =>
    (rows as List).map((r) => OrderRow(Map<String, dynamic>.from(r as Map))).toList();

Widget statCard(String title, String value, String subtitle, Color color) {
  return Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: Colors.grey.shade200),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w500)),
        const SizedBox(height: 4),
        Text(value, style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: color)),
        const SizedBox(height: 2),
        Text(subtitle, style: const TextStyle(fontSize: 11, color: Colors.grey)),
      ],
    ),
  );
}
