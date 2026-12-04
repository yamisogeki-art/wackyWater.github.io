import 'package:geolocator/geolocator.dart';
import '../services/delivery_fee_service.dart';

const double stationLat = 7.6800;
const double stationLng = 122.4800;
const double maxDeliveryDistanceKm = 51.0; // confirm: 31 or 51?

/// Flat fee added to every delivery, on top of the per-gallon tier fee.
const double baseDeliveryFee = 20.0;

double pricePerGallonFor(String waterType) {
  switch (waterType) {
    case 'mineral':
      return 30.0;
    case 'purified':
    default:
      return 25.0;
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
  final rates = DeliveryFeeService.currentRates;
  String note(double fee) =>
      '₱${fee.toStringAsFixed(2)}/gal + ₱${baseDeliveryFee.toStringAsFixed(2)} base';

  if (lat == null || lng == null) {
    return (
    fee: rates.baseTier,
    distanceKm: 0.0,
    label: 'Tungawan Town Center / Libertad (0 - 3.5 km)',
    note: note(rates.baseTier),
    isOutOfCoverage: false,
    coverageError: null,
    );
  }

  final distanceKm =
      Geolocator.distanceBetween(stationLat, stationLng, lat, lng) / 1000.0;
  final km = distanceKm.toStringAsFixed(1);
  final limit = maxDeliveryDistanceKm.toStringAsFixed(1);

  if (distanceKm > maxDeliveryDistanceKm) {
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

  if (distanceKm <= 3.5) {
    return (
    fee: rates.baseTier,
    distanceKm: distanceKm,
    label: 'Tungawan Town Center / Libertad ($km km)',
    note: note(rates.baseTier),
    isOutOfCoverage: false,
    coverageError: null,
    );
  } else if (distanceKm <= 18.7) {
    return (
    fee: rates.rtLimTier,
    distanceKm: distanceKm,
    label: 'Near Barangays / RT Lim Route ($km km)',
    note: note(rates.rtLimTier),
    isOutOfCoverage: false,
    coverageError: null,
    );
  } else {
    return (
    fee: rates.ipilTier,
    distanceKm: distanceKm,
    label: 'Ipil Town Proper Route ($km km)',
    note: note(rates.ipilTier),
    isOutOfCoverage: false,
    coverageError: null,
    );
  }
}