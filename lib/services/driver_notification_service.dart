import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../screens/payments/driver_remittance_screen.dart';

/// Driver alerts (for now: "Remittance confirmed").
///
/// The database writes a row into `driver_notifications` when the admin confirms
/// a QR remittance (supabase/11_driver_remittance_module.sql). This service gets
/// it instantly through Supabase Realtime, shows a phone notification and tells
/// any open screen (the QR screen turns green) through [events].
/// Works while the app is open or in the background; when the app is fully
/// closed the driver sees it next time (that would need Firebase Cloud Messaging).
class DriverNotificationService {
  DriverNotificationService._();
  static final DriverNotificationService instance = DriverNotificationService._();

  /// Set in main.dart so a tapped notification can open the Remittance screen.
  GlobalKey<NavigatorState>? navigatorKey;

  final _events = StreamController<Map<String, dynamic>>.broadcast();

  /// New notification rows (only ones that arrived after start()).
  Stream<Map<String, dynamic>> get events => _events.stream;

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _pluginReady = false;
  StreamSubscription<List<Map<String, dynamic>>>? _sub;
  int? _lastSeenId;

  static const _channel = AndroidNotificationDetails(
    'driver_alerts',
    'Driver alerts',
    channelDescription: 'Remittance confirmations from the admin',
    importance: Importance.high,
    priority: Priority.high,
  );

  Future<void> _initPlugin() async {
    if (_pluginReady) return;
    await _plugin.initialize(
      const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
      onDidReceiveNotificationResponse: (_) => _openRemittance(),
    );
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
    _pluginReady = true;
  }

  /// Call when a driver signs in (DriverHomeScreen). Safe to call again.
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
        .from('driver_notifications')
        .stream(primaryKey: ['id'])
        .eq('driver_id', uid)
        .order('created_at', ascending: false)
        .limit(30)
        .listen(_onRows, onError: (Object e) => debugPrint('driver_notifications stream: $e'));
  }

  void _onRows(List<Map<String, dynamic>> rows) {
    final maxId = rows.fold<int>(0, (m, r) {
      final id = (r['id'] as num?)?.toInt() ?? 0;
      return id > m ? id : m;
    });
    if (_lastSeenId == null) {
      _lastSeenId = maxId; // first load: don't pop up old alerts
      return;
    }
    final fresh = rows.where((r) => ((r['id'] as num?)?.toInt() ?? 0) > _lastSeenId!).toList()
      ..sort((a, b) => ((a['id'] as num).toInt()).compareTo((b['id'] as num).toInt()));
    if (maxId > _lastSeenId!) _lastSeenId = maxId;
    for (final r in fresh) {
      _events.add(r);
      _show(r);
    }
  }

  Future<void> _show(Map<String, dynamic> r) async {
    if (!_pluginReady) return;
    try {
      await _plugin.show(
        (r['id'] as num).toInt(),
        '${r['title'] ?? 'WackySmart'}',
        r['body'] as String?,
        const NotificationDetails(android: _channel),
      );
    } catch (e) {
      debugPrint('Could not show notification: $e');
    }
  }

  void _openRemittance() {
    navigatorKey?.currentState?.push(MaterialPageRoute(builder: (_) => const DriverRemittanceScreen()));
  }

  /// Call on sign-out.
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    _lastSeenId = null;
  }
}
