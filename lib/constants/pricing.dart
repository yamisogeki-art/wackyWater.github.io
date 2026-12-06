import '../services/delivery_fee_service.dart';
import 'service_areas.dart';

/// Price shown to the customer before ordering. The server function
/// `create_order` recalculates price and fee from the same `app_settings`
/// keys, so the phone can never change what is charged.
double pricePerGallonFor(String waterType) => DeliveryFeeService.currentRates.pricePerGallon;

/// Delivery fee details for a saved address, by town.
class FeeInfo {
  final double feePerGallon;
  final String label;
  final bool isOutOfCoverage;
  final String? coverageError;

  const FeeInfo({
    required this.feePerGallon,
    required this.label,
    this.isOutOfCoverage = false,
    this.coverageError,
  });
}

FeeInfo deliveryFeeForArea(String? area) {
  if (area == null || area.trim().isEmpty) {
    return const FeeInfo(
      feePerGallon: 0,
      label: 'No barangay set',
      isOutOfCoverage: true,
      coverageError: 'This address has no barangay. Edit it in Delivery Locations first.',
    );
  }
  if (!isServiceable(area)) {
    return FeeInfo(
      feePerGallon: 0,
      label: area,
      isOutOfCoverage: true,
      coverageError: '$area is outside our delivery area.',
    );
  }
  final rates = DeliveryFeeService.currentRates;
  final town = municipalityOf(area) ?? kTungawan;
  return FeeInfo(feePerGallon: rates.feeForArea(area), label: '$town rate');
}
