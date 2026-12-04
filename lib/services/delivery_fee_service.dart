import 'package:supabase_flutter/supabase_flutter.dart';

class DeliveryFeeTier {
  final String id;
  final String name;
  final double minKm;
  final double maxKm;
  final double feePerGallon;
  final bool isActive;

  const DeliveryFeeTier({
    required this.id,
    required this.name,
    required this.minKm,
    required this.maxKm,
    required this.feePerGallon,
    this.isActive = true,
  });

  factory DeliveryFeeTier.fromMap(Map<String, dynamic> map) {
    return DeliveryFeeTier(
      id: map['id'].toString(),
      name: (map['name'] ?? map['zone_name'] ?? 'Zone').toString(),
      minKm: (map['min_km'] as num?)?.toDouble() ?? 0.0,
      maxKm: (map['max_km'] as num?)?.toDouble() ?? 60.0,
      feePerGallon: (map['fee_per_gallon'] as num?)?.toDouble() ??
          (map['fee'] as num?)?.toDouble() ??
          5.0,
      isActive: map['is_active'] as bool? ?? true,
    );
  }
}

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

/// Manages distance/tier delivery fee rates kept in Supabase `delivery_fee_tiers`
/// and legacy `app_settings`.
class DeliveryFeeService {
  DeliveryFeeService._();

  static const _key = 'delivery_fee_per_gallon';
  static double? _cached;
  static DeliveryTierRates _cachedRates = const DeliveryTierRates();

  static const List<DeliveryFeeTier> defaultTiers = [
    DeliveryFeeTier(
      id: 'fd4b1106-a341-420e-903f-0d69f4a4c9b8',
      name: 'Zone 1 (0–10 km)',
      minKm: 0.0,
      maxKm: 10.0,
      feePerGallon: 5.0,
    ),
    DeliveryFeeTier(
      id: 'a870944f-744e-445a-bb36-93e1f5bdd284',
      name: 'Zone 2 (10.01–30 km)',
      minKm: 10.01,
      maxKm: 30.0,
      feePerGallon: 10.0,
    ),
    DeliveryFeeTier(
      id: '06916ef3-fea3-4728-908e-30cb772a27c9',
      name: 'Zone 3 (30.01–60 km)',
      minKm: 30.01,
      maxKm: 60.0,
      feePerGallon: 15.0,
    ),
  ];

  static List<DeliveryFeeTier> _cachedTiers = List.of(defaultTiers);

  static DeliveryTierRates get currentRates => _cachedRates;
  static List<DeliveryFeeTier> get currentTiers => _cachedTiers;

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

  static Future<List<DeliveryFeeTier>> fetchTiers({bool refresh = false}) async {
    try {
      final rows = await Supabase.instance.client
          .from('delivery_fee_tiers')
          .select()
          .eq('is_active', true)
          .order('min_km', ascending: true);

      final parsed = List.from(rows)
          .map<DeliveryFeeTier>((row) =>
          DeliveryFeeTier.fromMap(Map<String, dynamic>.from(row as Map)))
          .toList();

      if (parsed.isNotEmpty) {
        _cachedTiers = parsed;
        _cachedRates = DeliveryTierRates(
          baseTier: parsed.first.feePerGallon,
          rtLimTier: parsed.length > 1
              ? parsed[1].feePerGallon
              : parsed.first.feePerGallon,
          ipilTier: parsed.length > 2
              ? parsed[2].feePerGallon
              : parsed.last.feePerGallon,
        );
      }
      return _cachedTiers;
    } catch (_) {
      return _cachedTiers;
    }
  }

  static Future<DeliveryTierRates> fetchRates({bool refresh = false}) async {
    await fetchTiers(refresh: refresh);
    return _cachedRates;
  }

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

    _cachedRates = DeliveryTierRates(
      baseTier: base,
      rtLimTier: rtLim,
      ipilTier: ipil,
    );
  }

  static Future<void> save(double pesosPerGallon) async {
    await Supabase.instance.client.from('app_settings').upsert({
      'key': _key,
      'value': pesosPerGallon,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
    _cached = pesosPerGallon;
  }
}