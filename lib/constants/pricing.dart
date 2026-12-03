import 'package:geolocator/geolocator.dart';

const double stationLat = 7.6800;
const double stationLng = 122.4800;
const double maxDeliveryDistanceKm = 31.0;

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
  if (lat == null || lng == null) {
    return (
    fee: 5.0,
    distanceKm: 0.0,
    label: 'Tungawan Town Center / Libertad (0 - 3.5 km)',
    note: '₱5.00/gal + ₱20.00 base',
    isOutOfCoverage: false,
    coverageError: null,
    );
  }

  final meters = Geolocator.distanceBetween(stationLat, stationLng, lat, lng);
  final distanceKm = meters / 1000.0;

  if (distanceKm > maxDeliveryDistanceKm) {
    return (
    fee: 0.0,
    distanceKm: distanceKm,
    label: '${distanceKm.toStringAsFixed(1)} km away',
    note: 'Outside the 31.0 km service coverage area.',
    isOutOfCoverage: true,
    coverageError:
    'Selected location is ${distanceKm.toStringAsFixed(1)} km away, which exceeds our 31.0 km delivery coverage limit.',
    );
  }

  if (distanceKm <= 3.5) {
    return (
    fee: 5.0,
    distanceKm: distanceKm,
    label: 'Tungawan Town Center / Libertad (${distanceKm.toStringAsFixed(1)} km)',
    note: '₱5.00/gal + ₱20.00 base',
    isOutOfCoverage: false,
    coverageError: null,
    );
  } else if (distanceKm <= 18.7) {
    return (
    fee: 10.0,
    distanceKm: distanceKm,
    label: 'Near Barangays / RT Lim Route (${distanceKm.toStringAsFixed(1)} km)',
    note: '₱10.00/gal + ₱20.00 base',
    isOutOfCoverage: false,
    coverageError: null,
    );
  } else {
    return (
    fee: 15.0,
    distanceKm: distanceKm,
    label: 'Ipil Town Proper Route (${distanceKm.toStringAsFixed(1)} km)',
    note: '₱15.00/gal + ₱20.00 base',
    isOutOfCoverage: false,
    coverageError: null,
    );
  }
}