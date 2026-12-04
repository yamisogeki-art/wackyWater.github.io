import 'package:geolocator/geolocator.dart';
import '../services/delivery_fee_service.dart';

const double stationLat = 7.6800;
const double stationLng = 122.4800;
const double defaultMaxDeliveryDistanceKm = 60.0;

double pricePerGallonFor(String waterType) {
  switch (waterType) {
    case 'mineral':
      return 20.0;
    case 'purified':
    default:
      return 20.0;
  }
}

({
double fee,
double distanceKm,
String label,
String note,
bool isOutOfCoverage,
String? coverageError,
}) calculateDeliveryFeeDetails({
  required double? lat,
  required double? lng,
  required String areaOrAddress,
}) {
  final tiers = DeliveryFeeService.currentTiers.isNotEmpty
      ? DeliveryFeeService.currentTiers
      : DeliveryFeeService.defaultTiers;

  final maxKm = tiers.map((t) => t.maxKm).reduce((a, b) => a > b ? a : b);
  String note(double fee) => '₱${fee.toStringAsFixed(2)}/gal';

  if (lat == null || lng == null) {
    final firstTier = tiers.first;
    return (
    fee: firstTier.feePerGallon,
    distanceKm: 0.0,
    label: firstTier.name,
    note: note(firstTier.feePerGallon),
    isOutOfCoverage: false,
    coverageError: null,
    );
  }

  final distanceKm =
      Geolocator.distanceBetween(stationLat, stationLng, lat, lng) / 1000.0;
  final km = distanceKm.toStringAsFixed(1);
  final limit = maxKm.toStringAsFixed(1);

  if (distanceKm > maxKm) {
    return (
    fee: 0.0,
    distanceKm: distanceKm,
    label: '$km km away',
    note: 'Outside the $limit km service coverage area.',
    isOutOfCoverage: true,
    coverageError:
    'Selected location is $km km away, which exceeds our $limit km delivery coverage limit.',
    );
  }

  final matchedTier = tiers.firstWhere(
        (t) => distanceKm <= t.maxKm,
    orElse: () => tiers.last,
  );

  return (
  fee: matchedTier.feePerGallon,
  distanceKm: distanceKm,
  label: '${matchedTier.name} ($km km)',
  note: note(matchedTier.feePerGallon),
  isOutOfCoverage: false,
  coverageError: null,
  );
}