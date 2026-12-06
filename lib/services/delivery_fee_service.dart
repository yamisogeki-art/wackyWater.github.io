import 'package:supabase_flutter/supabase_flutter.dart';

import '../constants/service_areas.dart';

/// Prices kept in Supabase `app_settings`. The delivery fee is charged per
/// gallon BY TOWN (the one fee rule of the app):
///   Tungawan -> delivery_tier_base, R.T. Lim -> delivery_tier_rt_lim, Ipil -> delivery_tier_ipil.
/// The server function `create_order` uses the same keys, so what the customer
/// sees here is what gets charged.
class DeliveryRates {
  final double pricePerGallon;
  final double baseTier; // Tungawan
  final double rtLimTier; // R.T. Lim
  final double ipilTier; // Ipil
  final int maxGallonsPerOrder;

  const DeliveryRates({
    this.pricePerGallon = 20.0,
    this.baseTier = 5.0,
    this.rtLimTier = 10.0,
    this.ipilTier = 15.0,
    this.maxGallonsPerOrder = 50,
  });

  /// Fee per gallon for `<Barangay>, <Municipality>`.
  double feeForArea(String? area) {
    switch (municipalityOf(area)) {
      case kIpil:
        return ipilTier;
      case kRtLim:
        return rtLimTier;
      default:
        return baseTier;
    }
  }
}

class DeliveryFeeService {
  DeliveryFeeService._();

  static const _keys = [
    'price_per_gallon',
    'delivery_tier_base',
    'delivery_tier_rt_lim',
    'delivery_tier_ipil',
    'max_gallons_per_order',
  ];

  static DeliveryRates _cached = const DeliveryRates();
  static bool _loaded = false;

  /// Last loaded rates (defaults until [fetchRates] has run once).
  static DeliveryRates get currentRates => _cached;
  static bool get isLoaded => _loaded;

  static double _num(Map<String, dynamic> byKey, String key, double fallback) {
    final v = byKey[key];
    if (v is num) return v.toDouble();
    return double.tryParse('${v ?? ''}'.replaceAll('"', '')) ?? fallback;
  }

  static Future<DeliveryRates> fetchRates({bool refresh = false}) async {
    if (_loaded && !refresh) return _cached;
    try {
      final rows = await Supabase.instance.client
          .from('app_settings')
          .select('key, value')
          .inFilter('key', _keys);
      final byKey = <String, dynamic>{
        for (final r in List<Map<String, dynamic>>.from(rows)) '${r['key']}': r['value'],
      };
      const d = DeliveryRates();
      _cached = DeliveryRates(
        pricePerGallon: _num(byKey, 'price_per_gallon', d.pricePerGallon),
        baseTier: _num(byKey, 'delivery_tier_base', d.baseTier),
        rtLimTier: _num(byKey, 'delivery_tier_rt_lim', d.rtLimTier),
        ipilTier: _num(byKey, 'delivery_tier_ipil', d.ipilTier),
        maxGallonsPerOrder: _num(byKey, 'max_gallons_per_order', d.maxGallonsPerOrder.toDouble()).round(),
      );
      _loaded = true;
    } catch (_) {
      // Keep the last known (or default) rates; the server recalculates anyway.
    }
    return _cached;
  }

  /// Admin only (enforce with an app_settings RLS policy that checks is_admin()).
  static Future<void> saveRates({
    required double base,
    required double rtLim,
    required double ipil,
    double? pricePerGallon,
  }) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await Supabase.instance.client.from('app_settings').upsert([
      {'key': 'delivery_tier_base', 'value': base, 'updated_at': now},
      {'key': 'delivery_tier_rt_lim', 'value': rtLim, 'updated_at': now},
      {'key': 'delivery_tier_ipil', 'value': ipil, 'updated_at': now},
      if (pricePerGallon != null) {'key': 'price_per_gallon', 'value': pricePerGallon, 'updated_at': now},
    ], onConflict: 'key');
    _cached = DeliveryRates(
      pricePerGallon: pricePerGallon ?? _cached.pricePerGallon,
      baseTier: base,
      rtLimTier: rtLim,
      ipilTier: ipil,
      maxGallonsPerOrder: _cached.maxGallonsPerOrder,
    );
  }
}
