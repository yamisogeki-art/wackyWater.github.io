import 'package:flutter/material.dart';

import '../services/driver_location_service.dart';
import '../theme/app_colors.dart';

/// Delivery navigation is only for drivers who are Online (sharing their
/// location, so the admin map and customers can follow the truck).
bool get driverIsOnline => DriverLocationService.driverOnlineState.value;

/// Turns the driver Online (asks for location). Shows a message if that fails.
Future<bool> goOnline(BuildContext context) async {
  final ok = await DriverLocationService.instance.start();
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Location permission is required to go online.')),
    );
  }
  return ok;
}

/// Used before opening navigation: true if Online; otherwise asks the driver
/// to go online first and returns whether they did.
Future<bool> ensureOnline(BuildContext context) async {
  if (driverIsOnline) return true;
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.wifi_tethering_off, color: AppColors.warnStrong, size: 36),
      title: const Text('You are offline'),
      content: const Text('Go Online before starting delivery navigation, '
          'so the station can see where the truck is.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
        FilledButton.icon(
          onPressed: () => Navigator.pop(ctx, true),
          icon: const Icon(Icons.power_settings_new),
          label: const Text('Go Online'),
        ),
      ],
    ),
  );
  if (go != true || !context.mounted) return false;
  return goOnline(context);
}

/// Shows [child] only while the driver is Online; otherwise a panel with a
/// "Go Online" button. Rebuilds by itself when the Online switch changes.
class DriverOnlineGate extends StatefulWidget {
  const DriverOnlineGate({super.key, required this.child});

  final Widget child;

  @override
  State<DriverOnlineGate> createState() => _DriverOnlineGateState();
}

class _DriverOnlineGateState extends State<DriverOnlineGate> {
  bool _starting = false;

  Future<void> _go() async {
    setState(() => _starting = true);
    await goOnline(context);
    if (mounted) setState(() => _starting = false);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: DriverLocationService.driverOnlineState,
      builder: (context, online, _) {
        if (online) return widget.child;
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.wifi_tethering_off, size: 64, color: AppColors.textMuted),
              const SizedBox(height: 14),
              const Text('You are offline',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              const Text('Go Online to see the route and start delivery navigation.',
                  textAlign: TextAlign.center, style: TextStyle(color: AppColors.textMuted)),
              const SizedBox(height: 20),
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: AppColors.successGreen),
                  onPressed: _starting ? null : _go,
                  icon: _starting
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.power_settings_new),
                  label: const Text('Go Online', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                ),
              ),
            ]),
          ),
        );
      },
    );
  }
}
