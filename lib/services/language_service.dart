import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppLanguage { english, tagalog, bisaya }

enum AppFontSize { small, medium, large }

/// Language and text-size preferences, saved on the phone.
/// Call [init] once in main() before runApp.
class LanguageService {
  LanguageService._();

  static const _langKey = 'pref_language';
  static const _fontKey = 'pref_font_size';

  static final ValueNotifier<AppLanguage> currentLanguage = ValueNotifier<AppLanguage>(AppLanguage.english);
  static final ValueNotifier<AppFontSize> currentFontSize = ValueNotifier<AppFontSize>(AppFontSize.medium);

  static Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lang = prefs.getString(_langKey);
      final font = prefs.getString(_fontKey);
      currentLanguage.value =
          AppLanguage.values.firstWhere((l) => l.name == lang, orElse: () => AppLanguage.english);
      currentFontSize.value =
          AppFontSize.values.firstWhere((f) => f.name == font, orElse: () => AppFontSize.medium);
      currentLanguage.addListener(() => prefs.setString(_langKey, currentLanguage.value.name));
      currentFontSize.addListener(() => prefs.setString(_fontKey, currentFontSize.value.name));
    } catch (e) {
      debugPrint('Could not load preferences: $e');
    }
  }

  /// Text scale used by main.dart for the whole app.
  static double get textScale {
    switch (currentFontSize.value) {
      case AppFontSize.small:
        return 0.9;
      case AppFontSize.large:
        return 1.2;
      case AppFontSize.medium:
        return 1.0;
    }
  }

  static final Map<AppLanguage, Map<String, String>> _dictionary = {
    AppLanguage.english: {
      'app_name': 'Wacky Water',
      'order_water': 'Order Water',
      'request_delivery': 'Request Delivery',
      'order_history': 'Order History',
      'profile': 'Profile',
      'settings': 'Settings',
      'account': 'Account',
      'notifications': 'Notifications',
      'preferences': 'Preferences',
      'legal_info': 'Legal & Info',
      'gallons': 'Gallons',
      'subtotal': 'Subtotal',
      'delivery_fee': 'Delivery Fee',
      'total_price': 'Total Price',
      'place_order': 'PLACE ORDER',
      'cancel': 'Cancel',
      'confirm': 'Confirm',
      'home': 'Home',
      'history': 'History',
      'terms': 'Terms of Service',
      'privacy': 'Privacy Policy',
      'about': 'About Wacky Water',
      'out_of_coverage': 'Location Outside Delivery Coverage Area',
    },
    AppLanguage.tagalog: {
      'app_name': 'Wacky Water',
      'order_water': 'Mag-order ng Tubig',
      'request_delivery': 'Humingi ng Delivery',
      'order_history': 'Kasaysayan ng Order',
      'profile': 'Profile',
      'settings': 'Mga Setting',
      'account': 'Akaunt',
      'notifications': 'Mga Abiso',
      'preferences': 'Mga Kagustuhan',
      'legal_info': 'Legal at Impormasyon',
      'gallons': 'Mga Galon',
      'subtotal': 'Subtotal',
      'delivery_fee': 'Bayad sa Delivery',
      'total_price': 'Kabuuan',
      'place_order': 'IPASOK ANG ORDER',
      'cancel': 'Kanselahin',
      'confirm': 'Kumpirmahin',
      'home': 'Bahay',
      'history': 'Kasaysayan',
      'terms': 'Mga Tuntunin sa Serbisyo',
      'privacy': 'Patakaran sa Privacy',
      'about': 'Tungkol sa Wacky Water',
      'out_of_coverage': 'Ang lokasyon ay nasa labas ng sakop ng delivery',
    },
    AppLanguage.bisaya: {
      'app_name': 'Wacky Water',
      'order_water': 'Mag-order og Tubig',
      'request_delivery': 'Mag-request og Delivery',
      'order_history': 'Agi sa Order',
      'profile': 'Profile',
      'settings': 'Mga Setting',
      'account': 'Akaunt',
      'notifications': 'Mga Pahibalo',
      'preferences': 'Mga Gipili',
      'legal_info': 'Legal ug Impormasyon',
      'gallons': 'Galon',
      'subtotal': 'Subtotal',
      'delivery_fee': 'Bayad sa Delivery',
      'total_price': 'Tanan Presyo',
      'place_order': 'I-SUBMIT ANG ORDER',
      'cancel': 'Kanselahon',
      'confirm': 'Kumpirmahon',
      'home': 'Balay',
      'history': 'Kasaysayan',
      'terms': 'Mga Tuntunin sa Serbisyo',
      'privacy': 'Patakaran sa Privacy',
      'about': 'Mahitungod sa Wacky Water',
      'out_of_coverage': 'Ang lokasyon naa sa gawas sa covered area sa delivery',
    },
  };

  static String t(String key) {
    final lang = currentLanguage.value;
    return _dictionary[lang]?[key] ?? _dictionary[AppLanguage.english]?[key] ?? key;
  }
}
