import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/format.dart';
import 'translations.dart';

/// Customer alerts (for now: "Unpaid" for a delivered order).
///
/// The database writes a row into `customer_notifications` when an order is
/// marked Delivered but its payment is still unpaid
/// (supabase/14_customer_unpaid_notifications.sql). This service gets it at
/// once through Supabase Realtime, shows a phone notification, and keeps
/// [unpaid] = the unpaid notices not yet dismissed, for the in-app banner.
/// When the payment is recorded the database marks the notice read, so it
/// leaves [unpaid] by itself.
class CustomerNotificationService {
  CustomerNotificationService._();
  static final CustomerNotificationService instance = CustomerNotificationService._();

  /// Unpaid notices still open (newest first), shown by UnpaidBanner.
  final ValueNotifier<List<Map<String, dynamic>>> unpaid = ValueNotifier(const []);

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _pluginReady = false;
  StreamSubscription<List<Map<String, dynamic>>>? _sub;
  int? _lastSeenId;

  static const _channel = AndroidNotificationDetails(
    'customer_alerts',
    'Order alerts',
    channelDescription: 'Unpaid delivered orders',
    importance: Importance.high,
    priority: Priority.high,
  );

  Future<void> _initPlugin() async {
    if (_pluginReady || kIsWeb) return;
    await _plugin.initialize(
      const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
    );
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
    _pluginReady = true;
  }

  /// Call when a customer signs in (CustomerHomeScreen). Safe to call again.
  Future<void> start() async {
    if (_sub != null) return;
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null) return;
    try {
      await _initPlugin();
    } catch (e) {
      debugPrint('Local notifications unavailable: $e');
    }
    _lastSeenId = null;
    _sub = Supabase.instance.client
        .from('customer_notifications')
        .stream(primaryKey: ['id'])
        .eq('customer_id', uid)
        .order('created_at', ascending: false)
        .limit(30)
        .listen(_onRows, onError: (Object e) => debugPrint('customer_notifications stream: $e'));
  }

  void _onRows(List<Map<String, dynamic>> rows) {
    unpaid.value = rows.where((r) => r['kind'] == 'order_unpaid' && r['read_at'] == null).toList();

    final maxId = rows.fold<int>(0, (m, r) {
      final id = (r['id'] as num?)?.toInt() ?? 0;
      return id > m ? id : m;
    });
    if (_lastSeenId == null) {
      _lastSeenId = maxId; // first load: the banner shows old ones, no phone pop-up
      return;
    }
    final fresh = rows
        .where((r) => ((r['id'] as num?)?.toInt() ?? 0) > _lastSeenId! && r['read_at'] == null)
        .toList();
    if (maxId > _lastSeenId!) _lastSeenId = maxId;
    for (final r in fresh) {
      _show(r);
    }
  }

  /// "Unpaid: 5 gal delivered" / "Please pay ₱125.00 ..." in the customer's language.
  static String titleOf(Map<String, dynamic> r) => tr('Unpaid order');

  static String bodyOf(Map<String, dynamic> r) {
    final gal = (r['gallons'] as num?) ?? 0;
    final due = (r['amount'] as num?) ?? 0;
    return tr('Your order of {0} gal was delivered but is still unpaid. Please pay {1} to the driver or at the station.',
        [fmtNum(gal), money(due)]);
  }

  Future<void> _show(Map<String, dynamic> r) async {
    if (!_pluginReady) return;
    try {
      await _plugin.show(
        (r['id'] as num).toInt(),
        titleOf(r),
        bodyOf(r),
        const NotificationDetails(android: _channel),
      );
    } catch (e) {
      debugPrint('Could not show notification: $e');
    }
  }

  /// The customer closed the banner for this order. It is still unpaid; the
  /// order history keeps showing it.
  Future<void> dismiss(Map<String, dynamic> r) async {
    unpaid.value = unpaid.value.where((x) => x['id'] != r['id']).toList();
    try {
      await Supabase.instance.client
          .from('customer_notifications')
          .update({'read_at': DateTime.now().toUtc().toIso8601String()})
          .eq('id', r['id']);
    } catch (e) {
      debugPrint('Could not mark notification read: $e');
    }
  }

  /// Call on sign-out.
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    _lastSeenId = null;
    unpaid.value = const [];
  }
}
