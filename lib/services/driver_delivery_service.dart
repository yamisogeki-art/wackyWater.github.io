import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/validators.dart';
import 'driver_location_service.dart';

/// Order statuses. The database only accepts these values
/// (constraint delivery_requests_status_chk).
class OrderStatus {
  static const pending = 'pending';
  static const assigned = 'assigned';
  static const inTransit = 'in_transit';
  static const delivered = 'delivered';
  static const cancelled = 'cancelled';

  static const active = [assigned, inTransit];
  static const open = [pending, assigned, inTransit];
}

/// One assigned delivery: the `delivery_requests` row plus the customer's
/// address (and name/phone when the driver is allowed to read them).
class DeliveryStop {
  final Map<String, dynamic> request;
  final Map<String, dynamic>? address;
  final Map<String, dynamic>? customer;

  /// Straight-line distance from the driver, set when a GPS fix exists.
  double? distanceMeters;

  DeliveryStop({required this.request, this.address, this.customer});

  dynamic get id => request['id'];
  String get status => (request['status'] as String?) ?? OrderStatus.assigned;
  bool get isInTransit => status == OrderStatus.inTransit;
  int get gallons => (request['gallons_requested'] as num?)?.toInt() ?? 0;
  String get waterType => (request['water_type'] as String?) ?? 'purified';
  String get orderType => (request['order_type'] as String?) ?? 'refill';

  /// Locked when the customer ordered (create_order). Null for very old orders.
  double? get totalAmount => (request['total_amount'] as num?)?.toDouble();
  double? get deliveryFee => (request['delivery_fee'] as num?)?.toDouble();

  String? get notes {
    final n = (request['notes'] as String?)?.trim();
    return (n == null || n.isEmpty) ? null : n;
  }

  String? get phone {
    final p = (customer?['phone'] as String?)?.trim();
    return (p == null || p.isEmpty) ? null : p;
  }

  String get name {
    final n = (customer?['full_name'] as String?)?.trim();
    if (n != null && n.isNotEmpty) return n;
    final stored = (request['customer_name'] as String?)?.trim();
    if (stored != null && stored.isNotEmpty) return stored;
    final label = address?['label'];
    if (label is String && label.isNotEmpty) return label;
    return 'Customer';
  }

  String get addressLine {
    final parts = <String>[];
    final label = address?['label'];
    final area = address?['area'] ?? request['area'];
    if (label is String && label.isNotEmpty) parts.add(label);
    if (area is String && area.isNotEmpty) parts.add(area);
    return parts.isEmpty ? 'No address on file' : parts.join(', ');
  }

  String? get area => (address?['area'] ?? request['area']) as String?;

  LatLng? get latLng {
    final lat = address?['latitude'];
    final lng = address?['longitude'];
    if (lat is num && lng is num) return LatLng(lat.toDouble(), lng.toDouble());
    return null;
  }

  DateTime? get requestedAt {
    final v = request['requested_at'];
    return v is String ? DateTime.tryParse(v)?.toLocal() : null;
  }

  String get distanceLabel {
    final m = distanceMeters;
    if (m == null) return '';
    if (m < 1000) return '${(m / 10).round() * 10} m away';
    return '${(m / 1000).toStringAsFixed(1)} km away';
  }
}

class CompletionResult {
  final bool ok;
  final String? error;
  final double? totalAmount;

  const CompletionResult({required this.ok, this.error, this.totalAmount});
}

/// Live list of the signed-in driver's active stops, shared by the
/// dashboard, the map, navigation and delivery-details screens so they
/// all agree (and only fetch addresses/customers once).
class DriverStopsController extends ChangeNotifier {
  final SupabaseClient _client = Supabase.instance.client;

  StreamSubscription<List<Map<String, dynamic>>>? _sub;
  final Map<dynamic, Map<String, dynamic>> _addresses = {};
  final Map<String, Map<String, dynamic>> _customers = {};
  final Set<String> _customerLookupDone = {};
  List<Map<String, dynamic>> _rows = [];
  bool _disposed = false;

  bool loading = true;
  Position? position;

  /// Active stops (assigned or in transit), nearest first once a GPS fix exists.
  List<DeliveryStop> stops = [];

  /// Deliveries this driver finished today.
  int completedToday = 0;

  int get totalStops => stops.length + completedToday;

  void start() {
    final driverId = _client.auth.currentUser?.id;
    if (driverId == null) {
      loading = false;
      _notify();
      return;
    }
    _sub = _client
        .from('delivery_requests')
        .stream(primaryKey: ['id'])
        .eq('driver_id', driverId)
        .order('requested_at')
        .listen(_onRows, onError: (Object e) {
      debugPrint('Driver stops stream error: $e');
      loading = false;
      _notify();
    });
    refreshPosition();
  }

  Future<void> _onRows(List<Map<String, dynamic>> rows) async {
    _rows = rows;
    await _loadMissing(rows.where((r) => OrderStatus.active.contains(r['status'])).toList());
    _rebuild();
    loading = false;
    _notify();
  }

  /// `.stream()` only returns raw columns - no embedded joins - so
  /// addresses and customers are fetched separately and merged by id.
  Future<void> _loadMissing(List<Map<String, dynamic>> active) async {
    final missingAddresses = active
        .map((r) => r['address_id'])
        .where((id) => id != null && !_addresses.containsKey(id))
        .toSet()
        .toList();
    if (missingAddresses.isNotEmpty) {
      try {
        final rows = await _client
            .from('customer_addresses')
            .select('id, label, area, latitude, longitude')
            .inFilter('id', missingAddresses);
        for (final row in List<Map<String, dynamic>>.from(rows)) {
          _addresses[row['id']] = row;
        }
      } catch (e) {
        debugPrint('Could not load addresses: $e');
      }
    }

    final missingCustomers = active
        .map((r) => r['customer_id'])
        .whereType<String>()
        .where((id) => !_customerLookupDone.contains(id))
        .toSet()
        .toList();
    if (missingCustomers.isNotEmpty) {
      _customerLookupDone.addAll(missingCustomers);
      try {
        final rows = await _client.from('profiles').select('id, full_name, phone').inFilter('id', missingCustomers);
        for (final row in List<Map<String, dynamic>>.from(rows)) {
          _customers[row['id'] as String] = row;
        }
      } catch (e) {
        debugPrint('Could not load customer names: $e');
      }
    }
  }

  void _rebuild() {
    final active = _rows
        .where((r) => OrderStatus.active.contains(r['status']))
        .map((r) => DeliveryStop(
              request: r,
              address: _addresses[r['address_id']],
              customer: _customers[r['customer_id']],
            ))
        .toList();

    final pos = position;
    if (pos != null) {
      for (final s in active) {
        final p = s.latLng;
        s.distanceMeters = p == null
            ? null
            : Geolocator.distanceBetween(pos.latitude, pos.longitude, p.latitude, p.longitude);
      }
      active.sort((a, b) => (a.distanceMeters ?? double.infinity).compareTo(b.distanceMeters ?? double.infinity));
    }
    stops = active;

    completedToday =
        _rows.where((r) => r['status'] == OrderStatus.delivered && _isToday(r['delivered_at'])).length;
  }

  bool _isToday(dynamic value) {
    if (value is! String) return false;
    final d = DateTime.tryParse(value)?.toLocal();
    if (d == null) return false;
    final now = DateTime.now();
    return d.year == now.year && d.month == now.month && d.day == now.day;
  }

  Future<void> refreshPosition() async {
    final p = await DriverLocationService.currentPosition();
    if (p == null || _disposed) return;
    position = p;
    _rebuild();
    _notify();
  }

  /// assigned -> in_transit (called when the driver starts navigating).
  /// Returns an error message, or null on success.
  Future<String?> markInTransit(dynamic requestId) async {
    try {
      await _client
          .from('delivery_requests')
          .update({'status': OrderStatus.inTransit})
          .eq('id', requestId)
          .eq('status', OrderStatus.assigned);
      return null;
    } catch (e) {
      debugPrint('Could not mark in transit: $e');
      return friendlyError(e);
    }
  }

  /// Driver cannot deliver (customer away, refused...). Goes back to the admin.
  Future<String?> cancelStop(dynamic requestId, String? reason) async {
    try {
      await _client.from('delivery_requests').update({
        'status': OrderStatus.cancelled,
        'cancelled_at': DateTime.now().toUtc().toIso8601String(),
        'cancel_reason': (reason == null || reason.trim().isEmpty) ? 'Cancelled by driver' : 'Driver: ${reason.trim()}',
      }).eq('id', requestId);
      return null;
    } catch (e) {
      return friendlyError(e);
    }
  }

  /// One server call (complete_delivery) marks the order delivered, records
  /// the sale at the price the customer was charged, and records the cash
  /// payment when [cashCollected] is true. The server also refuses a second
  /// completion of the same order.
  Future<CompletionResult> completeDelivery({
    required DeliveryStop stop,
    required String proofPath,
    required String orderType,
    bool cashCollected = true,
  }) async {
    Position? pos = position;
    try {
      pos = await DriverLocationService.currentPosition() ?? pos;
    } catch (_) {}
    try {
      final res = await _client.rpc('complete_delivery', params: {
        'p_order_id': '${stop.id}',
        'p_proof_path': proofPath,
        'p_order_type': orderType,
        'p_lat': pos?.latitude,
        'p_lng': pos?.longitude,
        'p_cash_collected': cashCollected,
      });
      final total = res is Map ? (res['total_amount'] as num?)?.toDouble() : null;
      return CompletionResult(ok: true, totalAmount: total);
    } catch (e) {
      return CompletionResult(ok: false, error: friendlyError(e));
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    super.dispose();
  }
}
