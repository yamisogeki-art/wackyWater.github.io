import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Streams the signed-in driver's GPS position and upserts it into the
/// `driver_locations` table. Admin's map screen subscribes to that
/// table via Supabase realtime, so every update here shows up live on
/// the admin side within a second or two.
class DriverLocationService {
  static final ValueNotifier<bool> driverOnlineState = ValueNotifier<bool>(false);

  StreamSubscription<Position>? _positionSub;
  bool get isTracking => _positionSub != null;

  Future<bool> _ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) return false;

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    return permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;
  }

  /// Starts broadcasting location. Call when the driver toggles "online".
  Future<bool> start() async {
    if (isTracking) {
      driverOnlineState.value = true;
      return true;
    }

    final granted = await _ensurePermission();
    if (!granted) {
      driverOnlineState.value = false;
      return false;
    }

    final driverId = Supabase.instance.client.auth.currentUser?.id;
    if (driverId == null) {
      driverOnlineState.value = false;
      return false;
    }

    const settings = LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 20, // push an update after moving 20m+
    );

    _positionSub = Geolocator.getPositionStream(locationSettings: settings).listen(
      (position) async {
        await Supabase.instance.client.from('driver_locations').upsert({
          'driver_id': driverId,
          'latitude': position.latitude,
          'longitude': position.longitude,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        });
      },
    );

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
      );
    } catch (_) {
      return null;
    }
  }

  /// Stops broadcasting location. Resets online status upon explicit toggle or logout.
  Future<void> stop() async {
    await _positionSub?.cancel();
    _positionSub = null;
    driverOnlineState.value = false;
  }
}
