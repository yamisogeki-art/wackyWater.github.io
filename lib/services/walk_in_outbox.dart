import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// One walk-in / direct-delivery sale saved on the phone, not yet on the server.
class PendingSale {
  PendingSale(this.data, {this.error});

  /// Columns for walk_in_sales (client_id, gallons, sold_at, area, sale_type, ...).
  final Map<String, dynamic> data;

  /// Set when the SERVER refused it (bad data, too old...). Network problems
  /// are not errors: those sales are simply retried.
  String? error;

  String get clientId => '${data['client_id']}';
  double get gallons => (data['gallons'] as num?)?.toDouble() ?? 0;
  bool get isDirect => data['sale_type'] == 'direct_delivery';
  DateTime get soldAt => DateTime.tryParse('${data['sold_at']}')?.toLocal() ?? DateTime.now();

  /// What the driver collected (null = paid in full; the phone's own estimate is in 'total_estimate').
  double get cash =>
      (data['collected_amount'] as num?)?.toDouble() ?? (data['_total_estimate'] as num?)?.toDouble() ?? 0;

  Map<String, dynamic> toJson() => {'data': data, 'error': error};
  static PendingSale fromJson(Map<String, dynamic> j) =>
      PendingSale(Map<String, dynamic>.from(j['data'] as Map), error: j['error'] as String?);
}

enum SaleSendResult { sent, queued, rejected }

/// Walk-in and direct-delivery sales are first written to the phone, then sent.
/// With no signal they stay here and are sent later: every 30 seconds, when the
/// app comes back to the front, or when the driver taps "Send now".
/// Each sale has its own client_id, so sending the same sale twice stores it once
/// (supabase/11_driver_remittance_module.sql).
class WalkInOutbox with WidgetsBindingObserver {
  WalkInOutbox._();
  static final WalkInOutbox instance = WalkInOutbox._();

  /// Sales on the phone that are not on the server yet.
  final ValueNotifier<List<PendingSale>> pending = ValueNotifier<List<PendingSale>>(const []);

  /// True while sending.
  final ValueNotifier<bool> sending = ValueNotifier<bool>(false);

  String? _uid;
  Timer? _timer;
  bool _observing = false;

  SupabaseClient get _db => Supabase.instance.client;
  String get _key => 'walk_in_outbox_$_uid';

  /// Sales that will be retried automatically (not refused by the server).
  int get waitingCount => pending.value.where((p) => p.error == null).length;

  /// Call when a driver signs in (DriverHomeScreen).
  Future<void> start() async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) return;
    if (_uid != uid) {
      _uid = uid;
      await _loadFromPhone();
    }
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    _timer ??= Timer.periodic(const Duration(seconds: 30), (_) {
      if (waitingCount > 0) flush();
    });
    unawaited(flush());
  }

  /// Call on sign-out. Unsent sales stay on the phone for that driver's next sign-in.
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
    _uid = null;
    pending.value = const [];
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && waitingCount > 0) flush();
  }

  Future<void> _loadFromPhone() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_key);
    if (raw == null) {
      pending.value = const [];
      return;
    }
    try {
      pending.value = (jsonDecode(raw) as List)
          .map((e) => PendingSale.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      pending.value = const [];
    }
  }

  Future<void> _saveToPhone() async {
    if (_uid == null) return;
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(pending.value.map((e) => e.toJson()).toList()));
  }

  /// Random id (UUID v4) made on the phone.
  static String newClientId() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  /// Saves a sale on the phone, then tries to send it.
  /// [totalEstimate] is only for showing the amount while it is not sent.
  /// Returns sent, queued (no signal, will retry) or rejected (see [lastError]).
  Future<SaleSendResult> add(Map<String, dynamic> sale, {required double totalEstimate}) async {
    await start();
    final item = PendingSale({
      ...sale,
      'client_id': newClientId(),
      '_total_estimate': totalEstimate,
    });
    pending.value = [...pending.value, item];
    await _saveToPhone();

    final r = await _send(item);
    if (r == SaleSendResult.rejected) {
      // The driver is looking at the screen: show the error and let them fix it.
      lastError = item.error;
      await _remove(item.clientId);
    }
    if (r == SaleSendResult.sent) unawaited(flush()); // signal is back: send older ones too
    return r;
  }

  String? lastError;

  Future<void> _remove(String clientId) async {
    pending.value = pending.value.where((p) => p.clientId != clientId).toList();
    await _saveToPhone();
  }

  /// Server refused it for good (bad data, rules) vs. a network/sign-in problem (retry).
  static bool _isRefusal(Object e) {
    if (e is! PostgrestException) return false;
    final c = e.code ?? '';
    if (c.isEmpty || c.startsWith('PGRST') || c == '57014') return false;
    return true; // P0001 (rule in a trigger), 23xxx (constraint), 42501 (not allowed), 42703...
  }

  Future<SaleSendResult> _send(PendingSale item) async {
    final row = Map<String, dynamic>.from(item.data)..remove('_total_estimate');
    try {
      await _db
          .from('walk_in_sales')
          .upsert(row, onConflict: 'client_id', ignoreDuplicates: true)
          .timeout(const Duration(seconds: 12));
      await _remove(item.clientId);
      return SaleSendResult.sent;
    } catch (e) {
      if (_isRefusal(e)) {
        item.error = (e as PostgrestException).message;
        pending.value = [...pending.value];
        await _saveToPhone();
        return SaleSendResult.rejected;
      }
      return SaleSendResult.queued;
    }
  }

  /// Sends every waiting sale (oldest first). Returns how many were sent.
  Future<int> flush() async {
    if (sending.value || _uid == null) return 0;
    if (_db.auth.currentUser?.id != _uid) return 0; // never send under another account
    sending.value = true;
    var sent = 0;
    try {
      final items = pending.value.where((p) => p.error == null).toList()
        ..sort((a, b) => a.soldAt.compareTo(b.soldAt));
      for (final item in items) {
        final r = await _send(item);
        if (r == SaleSendResult.sent) sent++;
        if (r == SaleSendResult.queued) break; // still offline: try again later
      }
    } finally {
      sending.value = false;
    }
    return sent;
  }

  /// Try a refused sale again (e.g. after the admin fixed a setting).
  Future<void> retry(String clientId) async {
    for (final p in pending.value) {
      if (p.clientId == clientId) p.error = null;
    }
    pending.value = [...pending.value];
    await _saveToPhone();
    await flush();
  }

  /// Remove a refused sale from the phone (it never reached the server).
  Future<void> discard(String clientId) => _remove(clientId);
}
