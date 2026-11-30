import 'dart:math';
import '../utils/validators.dart';

/// Fixed rate card for water refill products.
const double purifiedPricePerGallon = 20.0;
const double mineralPricePerGallon = 20.0;

/// Reference location: Libertad, Tungawan station hub
const double libertadLat = 7.5819;
const double libertadLng = 122.4005;

/// Distance threshold bounds in meters:
/// - Base / Short Distance Range: <= 10,000 meters (10 km) -> ₱5
/// - RT Lim Distance Range: 10,001 meters to 30,000 meters (10 - 30 km) -> ₱10
/// - Ipil Distance Range: > 30,000 meters (> 30 km) -> ₱15
const double baseRangeMaxMeters = 10000.0;
const double rtLimRangeMaxMeters = 30000.0;

/// Calculates Haversine distance in meters between two lat/lng points
double calculateDistanceMeters(double lat1, double lon1, double lat2, double lon2) {
  const p = 0.017453292519943295; // Math.PI / 180
  const c = cos;
  final a = 0.5 -
      c((lat2 - lat1) * p) / 2 +
      c(lat1 * p) * c(lat2 * p) * (1 - c((lon2 - lon1) * p)) / 2;
  return 12742000 * asin(sqrt(a)); // 2 * R * asin... (R = 6,371,000 m)
}

/// Calculates distance-based delivery fee (₱5, ₱10, ₱15) from coordinates or fallback area.
({double fee, double distanceKm, String label, String note}) calculateDeliveryFeeDetails({
  double? lat,
  double? lng,
  String? areaOrAddress,
}) {
  double distanceMeters = 0.0;
  bool hasCoords = lat != null && lng != null && lat != 0.0 && lng != 0.0;

  if (hasCoords) {
    distanceMeters = calculateDistanceMeters(libertadLat, libertadLng, lat!, lng!);
  }

  double fee;
  String label;
  String note;

  if (hasCoords) {
    final distKm = distanceMeters / 1000.0;
    if (distanceMeters <= baseRangeMaxMeters) {
      fee = 5.0;
      label = 'Base Range (${distKm.toStringAsFixed(1)} km • ₱5.00)';
      note = 'Short distance from Libertad station';
    } else if (distanceMeters <= rtLimRangeMaxMeters) {
      fee = 10.0;
      label = 'RT Lim Range (${distKm.toStringAsFixed(1)} km • ₱10.00)';
      note = 'Matches RT Lim distance meter range';
    } else {
      fee = 15.0;
      label = 'Ipil Range (${distKm.toStringAsFixed(1)} km • ₱15.00)';
      note = 'Matches Ipil distance meter range';
    }
    return (fee: fee, distanceKm: distKm, label: label, note: note);
  }

  // Fallback if coordinates missing: map by barangay/area name
  final cleanArea = (areaOrAddress ?? '').toLowerCase();
  if (cleanArea.contains('ipil')) {
    fee = 15.0;
    label = 'Ipil Range (₱15.00)';
    note = 'Fallback: Area matches Ipil range';
  } else if (cleanArea.contains('r.t. lim') || cleanArea.contains('rt lim') || cleanArea.contains('lim')) {
    fee = 10.0;
    label = 'RT Lim Range (₱10.00)';
    note = 'Fallback: Area matches RT Lim range';
  } else {
    fee = 5.0;
    label = 'Base / Short Distance Range (₱5.00)';
    note = 'Default base location tier';
  }

  return (fee: fee, distanceKm: 0.0, label: label, note: note);
}

double deliveryFeeForArea(String? areaOrAddress) {
  return calculateDeliveryFeeDetails(areaOrAddress: areaOrAddress).fee;
}

String deliveryTierLabelForArea(String? areaOrAddress) {
  return calculateDeliveryFeeDetails(areaOrAddress: areaOrAddress).label;
}

/// Returns the price per gallon for a given water type with fallback error handling.
double pricePerGallonFor(String? waterType) {
  if (waterType == null || waterType.trim().isEmpty) {
    return purifiedPricePerGallon;
  }
  final cleanType = waterType.trim().toLowerCase();
  if (cleanType == 'mineral') {
    return mineralPricePerGallon;
  } else if (cleanType == 'purified') {
    return purifiedPricePerGallon;
  }
  return purifiedPricePerGallon;
}

/// Error handler and validator for gallon quantity input strings.
String? validateGallonInput(String? input) {
  final numberError = InputValidators.numbersOnly(input, fieldName: 'Gallon quantity');
  if (numberError != null) return numberError;

  final gallons = int.tryParse(input!.trim());
  if (gallons == null || gallons <= 0) {
    return 'Gallons quantity must be greater than 0. Please try again.';
  }
  if (gallons > 1000) {
    return 'Gallons quantity cannot exceed 1,000. Please try again.';
  }
  return null;
}

/// Computes the order total price safely with error handling.
({double total, String? error}) computeOrderTotal({
  required String? gallonInput,
  required String? waterType,
}) {
  final errorMsg = validateGallonInput(gallonInput);
  if (errorMsg != null) {
    return (total: 0.0, error: errorMsg);
  }

  final gallons = int.parse(gallonInput!.trim());
  final rate = pricePerGallonFor(waterType);
  return (total: gallons * rate, error: null);
}
