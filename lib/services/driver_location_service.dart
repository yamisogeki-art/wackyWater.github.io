import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Streams the signed-in driver's GPS position and upserts it into the
/// `driver_locations` table. Admin's map screen subscribes to that
/// table via Supabase realtime.
///
/// One shared instance ([DriverLocationService.instance]) so that going
/// offline from any screen really stops the upload. The server stamps
/// `updated_at` (trigger), and a heartbeat every minute keeps a parked
/// driver showing as online.
///
/// Note: Android pauses location updates when the app is in the background.
/// Continuous tracking with the screen off needs a foreground service and
/// ACCESS_BACKGROUND_LOCATION (and the driver's informed consent).
class DriverLocationService {
  DriverLocationService._();
  static final DriverLocationService instance = DriverLocationService._();

  /// Kept for older call sites: `DriverLocationService()` returns the shared instance.
  factory DriverLocationService() => instance;

  static final ValueNotifier<bool> driverOnlineState = ValueNotifier<bool>(false);

  StreamSubscription<Position>? _positionSub;
  Timer? _heartbeat;
  Position? _last;
  bool get isTracking => _positionSub != null;

  Future<bool> _ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) return false;
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    return permission == LocationPermission.always || permission == LocationPermission.whileInUse;
  }

  Future<void> _upload(Position p) async {
    final driverId = Supabase.instance.client.auth.currentUser?.id;
    if (driverId == null) return;
    try {
      await Supabase.instance.client.from('driver_locations').upsert({
        'driver_id': driverId,
        'latitude': p.latitude,
        'longitude': p.longitude,
        'updated_at': DateTime.now().toUtc().toIso8601String(), // overwritten by the server trigger
      });
    } catch (e) {
      debugPrint('driver_locations upload failed: $e');
    }
  }

  /// Starts broadcasting location. Call when the driver toggles "online".
  Future<bool> start() async {
    if (isTracking) {
      driverOnlineState.value = true;
      return true;
    }
    if (!await _ensurePermission() || Supabase.instance.client.auth.currentUser == null) {
      driverOnlineState.value = false;
      return false;
    }

    _positionSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 20),
    ).listen(
      (position) {
        _last = position;
        _upload(position);
      },
      onError: (Object e) => debugPrint('Location stream error: $e'),
    );

    _heartbeat = Timer.periodic(const Duration(seconds: 60), (_) async {
      final p = _last ?? await currentPosition();
      if (p != null) await _upload(p);
    });

    final first = await currentPosition();
    if (first != null) {
      _last = first;
      await _upload(first);
    }

    driverOnlineState.value = true;
    return true;
  }

  static Future<Position?> currentPosition() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission != LocationPermission.always && permission != LocationPermission.whileInUse) {
        return null;
      }
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      ).timeout(const Duration(seconds: 15));
    } catch (_) {
      return null;
    }
  }

  /// Stops broadcasting location (offline toggle or logout).
  Future<void> stop() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    await _positionSub?.cancel();
    _positionSub = null;
    _last = null;
    driverOnlineState.value = false;
  }
}
