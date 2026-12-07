import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/admin_notification_service.dart';
import '../../services/app_update_service.dart';
import 'admin_dashboard_tab.dart';
import 'admin_drawer.dart';
import 'admin_driver_map_screen.dart';
import 'daily_transactions_screen.dart';
import 'delivery_requests_screen.dart';
import 'delivery_schedule_screen.dart';
import 'model_forecast_screen.dart';

/// Admin area. There is no bottom bar: every page is opened from the slide-out
/// menu (AdminDrawer), which each page shows through its own top-left menu button.
class AdminHomeScreen extends StatefulWidget {
  const AdminHomeScreen({super.key});

  @override
  State<AdminHomeScreen> createState() => _AdminHomeScreenState();
}

class _AdminHomeScreenState extends State<AdminHomeScreen> {
  // Each page is built the first time it is opened (not all at login), then
  // kept alive so it keeps its state while you move between pages.
  static final List<Widget Function()> _builders = [
    () => const AdminDashboardTab(),
    () => const AdminDriverMapScreen(),
    () => const DeliveryRequestsScreen(),
    () => const DeliveryScheduleScreen(),
    () => const DailyTransactionsScreen(),
    () => const ModelForecastScreen(),
  ];
  final Map<int, Widget> _built = {};

  @override
  void initState() {
    super.initState();
    AdminNav.tab.value = AdminNav.dashboard; // always start on the dashboard
    AdminNotificationService.instance.start(); // new orders, records, reports
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppUpdateService.instance.checkOnStartup(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Back button: go to the dashboard first, then leave the app.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (AdminNav.tab.value != AdminNav.dashboard) {
          AdminNav.tab.value = AdminNav.dashboard;
        } else {
          SystemNavigator.pop();
        }
      },
      child: ValueListenableBuilder<int>(
        valueListenable: AdminNav.tab,
        builder: (context, index, _) {
          _built.putIfAbsent(index, () => _builders[index]());
          return Scaffold(
            body: IndexedStack(
              index: index,
              children: [
                for (var i = 0; i < _builders.length; i++) _built[i] ?? const SizedBox.shrink(),
              ],
            ),
          );
        },
      ),
    );
  }
}
