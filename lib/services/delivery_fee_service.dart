import 'package:supabase_flutter/supabase_flutter.dart';

class DeliveryTierRates {
  final double baseTier;
  final double rtLimTier;
  final double ipilTier;

  const DeliveryTierRates({
    this.baseTier = 5.0,
    this.rtLimTier = 10.0,
    this.ipilTier = 15.0,
  });
}

/// Manages distance/tier delivery fee rates kept in database table `app_settings`.
/// Admin can update rates via the Admin Dashboard modal, and the fee logic applies
/// dynamically across customer checkout, driver transaction records, and fee calculations.
class DeliveryFeeService {
  DeliveryFeeService._();

  static const _key = 'delivery_fee_per_gallon';
  static double? _cached;
  static DeliveryTierRates _cachedRates = const DeliveryTierRates();

  static DeliveryTierRates get currentRates => _cachedRates;

  /// Legacy single fee fetcher for fallback
  static Future<double> fetch({bool refresh = false}) async {
    if (!refresh && _cached != null) return _cached!;
    try {
      final row = await Supabase.instance.client
          .from('app_settings')
          .select('value')
          .eq('key', _key)
          .maybeSingle();
      final v = (row?['value'] as num?)?.toDouble();
      if (v != null) {
        _cached = v;
        return v;
      }
    } catch (_) {}
    return _cached ?? 5.0;
  }

  /// Fetches the configured delivery fee tier rates from Supabase `app_settings`
  static Future<DeliveryTierRates> fetchRates({bool refresh = false}) async {
    try {
      final rows = await Supabase.instance.client
          .from('app_settings')
          .select('key, value')
          .inFilter('key', ['delivery_tier_base', 'delivery_tier_rt_lim', 'delivery_tier_ipil']);

      double base = 5.0;
      double rtLim = 10.0;
      double ipil = 15.0;

      for (final r in List<Map<String, dynamic>>.from(rows)) {
        final key = r['key'] as String?;
        final val = (r['value'] as num?)?.toDouble();
        if (val != null) {
          if (key == 'delivery_tier_base') base = val;
          if (key == 'delivery_tier_rt_lim') rtLim = val;
          if (key == 'delivery_tier_ipil') ipil = val;
        }
      }

      _cachedRates = DeliveryTierRates(baseTier: base, rtLimTier: rtLim, ipilTier: ipil);
      return _cachedRates;
    } catch (_) {
      return _cachedRates;
    }
  }

  /// Admin method to update and save tier rates to Supabase `app_settings`
  static Future<void> saveRates({
    required double base,
    required double rtLim,
    required double ipil,
  }) async {
    final client = Supabase.instance.client;
    final now = DateTime.now().toUtc().toIso8601String();

    await client.from('app_settings').upsert([
      {'key': 'delivery_tier_base', 'value': base, 'updated_at': now},
      {'key': 'delivery_tier_rt_lim', 'value': rtLim, 'updated_at': now},
      {'key': 'delivery_tier_ipil', 'value': ipil, 'updated_at': now},
    ]);

    _cachedRates = DeliveryTierRates(baseTier: base, rtLimTier: rtLim, ipilTier: ipil);
  }

  /// Admin legacy save
  static Future<void> save(double pesosPerGallon) async {
    await Supabase.instance.client.from('app_settings').upsert({
      'key': _key,
      'value': pesosPerGallon,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
    _cached = pesosPerGallon;
  }
}
