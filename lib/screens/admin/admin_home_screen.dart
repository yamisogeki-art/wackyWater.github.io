import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'admin_dashboard_tab.dart' hide DeliveryScheduleScreen;
import 'admin_drawer.dart';
import 'admin_driver_map_screen.dart';
import 'daily_transactions_screen.dart';
import 'delivery_requests_screen.dart';
import 'delivery_schedule_screen.dart';
import 'forecast_screen.dart';

/// Admin area. There is no bottom bar: every page is opened from the slide-out
/// menu (AdminDrawer), which each page shows through its own top-left menu button.
class AdminHomeScreen extends StatefulWidget {
  const AdminHomeScreen({super.key});

  @override
  State<AdminHomeScreen> createState() => _AdminHomeScreenState();
}

class _AdminHomeScreenState extends State<AdminHomeScreen> {
  // Created once so each page keeps its state while you move between them.
  final List<Widget> _pages = [
    const AdminDashboardTab(),
    const AdminDriverMapScreen(),
    const DeliveryRequestsScreen(),
    const DeliveryScheduleScreen(),
    const DailyTransactionsScreen(),
    const ForecastScreen(),
  ];

  @override
  void initState() {
    super.initState();
    AdminNav.tab.value = AdminNav.dashboard; // always start on the dashboard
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
          SystemNavigator.pop(); // leave the app
        }
      },
      child: ValueListenableBuilder<int>(
        valueListenable: AdminNav.tab,
        builder: (context, index, _) => Scaffold(
          body: IndexedStack(index: index, children: _pages),
        ),
      ),
    );
  }
}