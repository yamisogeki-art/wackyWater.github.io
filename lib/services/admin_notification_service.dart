import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../screens/admin/admin_notifications_screen.dart';

/// Admin alerts: new orders, cancellations, deliveries, submitted driver
/// records, walk-in sales, emergency reports and damaged gallons.
///
/// The database writes every alert into `admin_notifications` (see
/// supabase/03_notifications_and_fixes.sql). While the admin app is open or
/// running in the background, this service listens for new rows and shows
/// them as Android notifications. It also keeps the unread count for the bell.
class AdminNotificationService {
  AdminNotificationService._();
  static final AdminNotificationService instance = AdminNotificationService._();

  /// Set in main.dart so a tapped notification can open the list.
  GlobalKey<NavigatorState>? navigatorKey;

  final ValueNotifier<int> unread = ValueNotifier<int>(0);

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _pluginReady = false;
  StreamSubscription<List<Map<String, dynamic>>>? _sub;
  int? _lastSeenId; // highest id already known; null until the first load

  static const _channel = AndroidNotificationDetails(
    'admin_alerts',
    'Admin alerts',
    channelDescription: 'New orders, driver records and reports',
    importance: Importance.high,
    priority: Priority.high,
  );

  Future<void> _initPlugin() async {
    if (_pluginReady) return;
    await _plugin.initialize(
      const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
      onDidReceiveNotificationResponse: (_) => openList(),
    );
    // Android 13+ asks the admin once for permission to show notifications.
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
    _pluginReady = true;
  }

  /// Call when an admin signs in (AdminHomeScreen does this).
  Future<void> start() async {
    if (_sub != null) return;
    try {
      await _initPlugin();
    } catch (e) {
      debugPrint('Local notifications unavailable: $e');
    }
    _lastSeenId = null;
    _sub = Supabase.instance.client
        .from('admin_notifications')
        .stream(primaryKey: ['id'])
        .order('created_at', ascending: false)
        .limit(100)
        .listen(_onRows, onError: (Object e) => debugPrint('admin_notifications stream: $e'));
  }

  void _onRows(List<Map<String, dynamic>> rows) {
    unread.value = rows.where((r) => r['read_at'] == null).length;
    final maxId = rows.fold<int>(0, (m, r) {
      final id = (r['id'] as num?)?.toInt() ?? 0;
      return id > m ? id : m;
    });
    if (_lastSeenId == null) {
      _lastSeenId = maxId; // first load: don't pop up old alerts
      return;
    }
    final fresh = rows.where((r) => ((r['id'] as num?)?.toInt() ?? 0) > _lastSeenId! && r['read_at'] == null).toList()
      ..sort((a, b) => ((a['id'] as num).toInt()).compareTo((b['id'] as num).toInt()));
    _lastSeenId = maxId > _lastSeenId! ? maxId : _lastSeenId;
    for (final r in fresh) {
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

  void openList() {
    final nav = navigatorKey?.currentState;
    nav?.push(MaterialPageRoute(builder: (_) => const AdminNotificationsScreen()));
  }

  Future<void> markRead(Iterable<int> ids) async {
    final list = ids.toList();
    if (list.isEmpty) return;
    await Supabase.instance.client
        .from('admin_notifications')
        .update({'read_at': DateTime.now().toUtc().toIso8601String()})
        .inFilter('id', list);
  }

  /// Call on sign-out.
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    _lastSeenId = null;
    unread.value = 0;
  }
}

/// Bell icon with the unread count; opens the notifications list.
class AdminNotificationBell extends StatelessWidget {
  const AdminNotificationBell({super.key, this.color});
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: AdminNotificationService.instance.unread,
      builder: (context, n, _) => IconButton(
        tooltip: n == 0 ? 'Notifications' : '$n unread notifications',
        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AdminNotificationsScreen())),
        icon: Badge(
          isLabelVisible: n > 0,
          label: Text(n > 99 ? '99+' : '$n'),
          child: Icon(n > 0 ? Icons.notifications_active : Icons.notifications_none, color: color),
        ),
      ),
    );
  }
}
