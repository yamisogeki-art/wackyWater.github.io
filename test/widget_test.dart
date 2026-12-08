// Unit tests for WackySmart's pure logic (no Supabase or network needed).
// Run with: flutter test

import 'package:flutter_test/flutter_test.dart';

import 'package:final1/constants/pricing.dart';
import 'package:final1/services/language_service.dart';
import 'package:final1/services/translations.dart';
import 'package:final1/constants/service_areas.dart';
import 'package:final1/services/delivery_fee_service.dart';
import 'package:final1/utils/format.dart';
import 'package:final1/utils/validators.dart';
import 'package:final1/screens/payments/remittance_code.dart';
import 'package:final1/services/walk_in_outbox.dart';

void main() {
  group('Service areas', () {
    test('town is read from the part after the comma', () {
      expect(municipalityOf('Libertad (Poblacion), Tungawan'), kTungawan);
      expect(municipalityOf('Pres. Roxas (Poblacion), R.T. Lim'), kRtLim);
      expect(municipalityOf('Bacalan, Ipil'), kIpil);
      expect(municipalityOf('Somewhere, Zamboanga City'), isNull);
      expect(municipalityOf(null), isNull);
    });

    test('same barangay name in two towns stays separate', () {
      expect(isServiceable('Poblacion, Ipil'), isTrue);
      expect(isServiceable('Poblacion, Tungawan'), isFalse);
    });

    test('fixed spellings are the ones saved', () {
      expect(isServiceable('Labi, Ipil'), isTrue);
      expect(isServiceable('Bulu-an, Ipil'), isTrue);
    });

    test('station area is serviceable', () {
      expect(isServiceable(kStationArea), isTrue);
    });

    test('no duplicate areas in the dropdown', () {
      expect(serviceableAreas.toSet().length, serviceableAreas.length);
    });
  });

  group('Delivery fee by town (default rates)', () {
    const rates = DeliveryRates();

    test('Tungawan / R.T. Lim / Ipil tiers', () {
      expect(rates.feeForArea('Libertad (Poblacion), Tungawan'), 5);
      expect(rates.feeForArea('Pres. Roxas (Poblacion), R.T. Lim'), 10);
      expect(rates.feeForArea('Bacalan, Ipil'), 15);
    });

    test('fee info for a covered address', () {
      final info = deliveryFeeForArea('Bacalan, Ipil');
      expect(info.isOutOfCoverage, isFalse);
      expect(info.feePerGallon, DeliveryFeeService.currentRates.ipilTier);
    });

    test('empty or outside areas are blocked', () {
      expect(deliveryFeeForArea(null).isOutOfCoverage, isTrue);
      expect(deliveryFeeForArea('  ').isOutOfCoverage, isTrue);
      expect(deliveryFeeForArea('Centro, Zamboanga City').isOutOfCoverage, isTrue);
    });
  });

  group('Phone validation (PH mobile)', () {
    test('accepts 09XXXXXXXXX and +639XXXXXXXXX', () {
      expect(InputValidators.phone('09171234567'), isNull);
      expect(InputValidators.phone('+639171234567'), isNull);
      expect(InputValidators.phone('0917 123 4567'), isNull);
    });

    test('rejects wrong formats', () {
      expect(InputValidators.phone('9171234567'), isNotNull);
      expect(InputValidators.phone('0917123456'), isNotNull);
      expect(InputValidators.phone('08171234567'), isNotNull);
      expect(InputValidators.phone(''), isNotNull);
    });

    test('optional phone allows empty', () {
      expect(InputValidators.optionalPhone(''), isNull);
      expect(InputValidators.optionalPhone('123'), isNotNull);
    });
  });

  group('Formatting', () {
    test('money', () {
      expect(money(0), '₱0.00');
      expect(money(1250), '₱1,250.00');
      expect(money(1234567.5), '₱1,234,567.50');
    });

    test('gallons', () {
      expect(gallonsLabel(1), '1 gallon');
      expect(gallonsLabel(3), '3 gallons');
      expect(fmtNum(2.5), '2.5');
    });

    test('dates and times', () {
      final d = DateTime(2026, 12, 6, 0, 5);
      expect(formatLongDate(d), 'December 6, 2026');
      expect(formatShortDate(d), 'Dec 6');
      expect(formatTime12(d), '12:05 AM');
      expect(formatTime12(DateTime(2026, 1, 1, 13, 30)), '1:30 PM');
      expect(isoDate(d), '2026-12-06');
    });
  });

  group('Translation', () {
    tearDown(() => LanguageService.currentLanguage.value = AppLanguage.english);

    test('English is the default and fills placeholders', () {
      expect(tr('Order water'), 'Order water');
      expect(tr('Order #{0} has been received.', [12]), 'Order #12 has been received.');
    });

    test('Tagalog and Bisaya', () {
      LanguageService.currentLanguage.value = AppLanguage.tagalog;
      expect(tr('Order water'), 'Mag-order ng tubig');
      expect(tr('Order #{0} has been received.', [12]), 'Natanggap na ang Order #12.');
      expect(formatLongDate(DateTime(2026, 12, 6)), 'Disyembre 6, 2026');
      LanguageService.currentLanguage.value = AppLanguage.bisaya;
      expect(tr('Good morning'), 'Maayong buntag');
    });

    test('unknown text falls back to English', () {
      LanguageService.currentLanguage.value = AppLanguage.bisaya;
      expect(tr('Some new text'), 'Some new text');
    });
  });

  group('QR remittance code', () {
    test('reads the QR text and typed codes', () {
      expect(parseRemitCode('WACKY-REMIT:AB12CD34EF'), 'AB12CD34EF');
      expect(parseRemitCode('ab12c-d34ef'), 'AB12CD34EF');
      expect(parseRemitCode(' wacky-remit:ab12cd34ef '), 'AB12CD34EF');
    });
    test('rejects other QR codes', () {
      expect(parseRemitCode('https://example.com'), isNull);
      expect(parseRemitCode('AB12CD34'), isNull);
      expect(parseRemitCode('ZZ12CD34EF'), isNull);
      expect(parseRemitCode(null), isNull);
    });
    test('pretty form and QR data round-trip', () {
      expect(prettyRemitCode('AB12CD34EF'), 'AB12C-D34EF');
      expect(parseRemitCode(remitQrData('AB12CD34EF')), 'AB12CD34EF');
    });
  });

  group('Offline walk-in queue', () {
    test('each sale gets its own UUID v4', () {
      final ids = List.generate(200, (_) => WalkInOutbox.newClientId()).toSet();
      expect(ids.length, 200);
      final re = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
      expect(ids.every(re.hasMatch), isTrue);
    });
    test('a saved sale survives the trip to the phone storage and back', () {
      final p = PendingSale({
        'client_id': 'abc',
        'gallons': 3,
        'collected_amount': null,
        '_total_estimate': 75.0,
        'sale_type': 'direct_delivery',
        'sold_at': '2026-12-08T01:00:00.000Z',
      }, error: 'too old');
      final back = PendingSale.fromJson(p.toJson());
      expect(back.clientId, 'abc');
      expect(back.isDirect, isTrue);
      expect(back.cash, 75.0); // paid in full: shows the estimate
      expect(back.gallons, 3);
      expect(back.error, 'too old');
    });
  });
}
