import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../services/driver_notification_service.dart';
import '../../services/walk_in_outbox.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../utils/validators.dart';
import 'remittance_code.dart';

double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;

/// DRIVER: hand over the cash you hold. The server adds up app-order cash not yet
/// remitted + direct deliveries and walk-in sales not yet confirmed, and gives a
/// one-time code. The admin scans the QR, counts the cash and confirms. The database
/// then sends a driver notification (Realtime) and this screen turns green; no
/// repeated checking. The screen stays on while the QR is shown.
class RemitCashScreen extends StatefulWidget {
  const RemitCashScreen({super.key});

  @override
  State<RemitCashScreen> createState() => _RemitCashScreenState();
}

class _RemitCashScreenState extends State<RemitCashScreen> with WidgetsBindingObserver {
  SupabaseClient get _db => Supabase.instance.client;

  bool _loading = true;
  String? _error;
  bool _nothingToRemit = false;
  Map<String, dynamic>? _req; // from start_remittance()
  Map<String, dynamic>? _done; // status row once confirmed
  Timer? _timer;
  int _tick = 0;
  DateTime? _expiresAt; // local time = now + seconds the server says are left
  StreamSubscription<Map<String, dynamic>>? _notif;
  int _notSent = 0; // sales still only on this phone (not in the total)

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _keepScreenOn(true);
    DriverNotificationService.instance.start();
    _notif = DriverNotificationService.instance.events.listen((n) {
      if (n['kind'] == 'remittance_confirmed' && '${n['ref_id']}' == '${_req?['id']}') _checkStatus();
    });
    _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notif?.cancel();
    _timer?.cancel();
    _keepScreenOn(false);
    super.dispose();
  }

  /// Keep the screen from going dark while the QR is waiting to be scanned.
  void _keepScreenOn(bool on) {
    (on ? WakelockPlus.enable() : WakelockPlus.disable()).catchError((_) {});
  }

  /// Back in the app (the admin may have confirmed while it was hidden): check once.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _req != null && _done == null) _checkStatus();
  }

  Duration get _left {
    final e = _expiresAt;
    if (e == null) return Duration.zero;
    final d = e.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  bool get _expired => _req != null && _left == Duration.zero;

  Future<void> _start() async {
    _timer?.cancel();
    setState(() {
      _loading = true;
      _error = null;
      _nothingToRemit = false;
      _done = null;
    });
    try {
      // Send sales saved offline first, so they are part of this remittance.
      await WalkInOutbox.instance.flush();
      _notSent = WalkInOutbox.instance.waitingCount;
      final res = await _db.rpc('start_remittance');
      if (!mounted) return;
      final req = Map<String, dynamic>.from(res as Map);
      // Use the server's count, not the phone clock (it may be set wrong).
      final secs = (req['seconds_left'] as num?)?.toInt() ?? 15 * 60;
      setState(() {
        _req = req;
        _expiresAt = DateTime.now().add(Duration(seconds: secs));
      });
      _keepScreenOn(true);
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    } catch (e) {
      if (!mounted) return;
      final msg = friendlyError(e);
      _keepScreenOn(false); // no QR to show
      setState(() {
        _req = null;
        _nothingToRemit = msg.toLowerCase().contains('no cash to remit');
        _error = msg;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Every second: redraw the countdown (no server calls).
  void _onTick() {
    if (!mounted) return;
    setState(() => _tick++);
    if (_expired) {
      _timer?.cancel();
      _keepScreenOn(false); // expired: let the screen sleep again
    }
  }

  /// Reads this code's status once (after a notification, on resume, or "Check now").
  Future<void> _checkStatus() async {
    if (_req == null) return;
    try {
      final row = await _db
          .from('remittance_requests')
          .select('status, received_amount, confirmed_at, note')
          .eq('id', '${_req!['id']}')
          .maybeSingle();
      if (!mounted || row == null) return;
      if (row['status'] == 'confirmed') {
        _timer?.cancel();
        _keepScreenOn(false);
        setState(() => _done = Map<String, dynamic>.from(row));
      } else if (row['status'] == 'cancelled') {
        // A newer code was made on another screen/phone.
        _timer?.cancel();
        setState(() {
          _req = null;
          _error = 'This code was replaced by a newer one. Tap "Make a new code".';
        });
      }
    } catch (_) {
      // No signal: the notification or "Check now" will try again.
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Remit cash')),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _done != null
                ? _successView()
                : _req == null
                    ? _messageView()
                    : _qrView(),
      ),
    );
  }

  Widget _messageView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(_nothingToRemit ? Icons.check_circle_outline : Icons.error_outline,
              size: 64, color: _nothingToRemit ? AppColors.successGreen : AppColors.warnStrong),
          const SizedBox(height: 16),
          Text(
            _nothingToRemit ? 'Nothing to remit' : 'Could not make a code',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Text(
            _nothingToRemit
                ? 'All the cash you collected has already been handed over.'
                : (_error ?? 'Please try again.'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textMuted),
          ),
          const SizedBox(height: 20),
          if (!_nothingToRemit)
            FilledButton.icon(onPressed: _start, icon: const Icon(Icons.qr_code_2), label: const Text('Make a new code')),
        ]),
      ),
    );
  }

  Widget _qrView() {
    final r = _req!;
    final code = '${r['code']}';
    final total = _n(r['total']);
    final walkCount = (r['walk_in_count'] as num?)?.toInt() ?? 0;
    final directCount = (r['direct_count'] as num?)?.toInt() ?? 0;
    final left = _left;
    final mm = left.inMinutes.toString().padLeft(2, '0');
    final ss = (left.inSeconds % 60).toString().padLeft(2, '0');

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
      children: [
        const Text('Hand this amount to the admin', textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textMuted, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text(money(total), textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 38, fontWeight: FontWeight.w900, color: AppColors.inkDark)),
        const SizedBox(height: 16),
        Center(
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              boxShadow: AppColors.softShadow,
            ),
            child: Opacity(
              opacity: _expired ? 0.15 : 1,
              child: QrImageView(
                data: remitQrData(code),
                size: 240,
                backgroundColor: Colors.white,
                errorCorrectionLevel: QrErrorCorrectLevel.M,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        SelectableText(prettyRemitCode(code), textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: 3)),
        const SizedBox(height: 4),
        Text(
          _expired ? 'This code has expired.' : 'Waiting for the admin to scan · expires in $mm:$ss',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: _expired ? AppColors.warnStrong : AppColors.textMuted),
        ),
        if (!_expired)
          Center(
            child: TextButton.icon(
              onPressed: _checkStatus,
              icon: const Icon(Icons.sync, size: 18),
              label: const Text('Check now'),
            ),
          ),
        if (_notSent > 0)
          Container(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: AppColors.warnBg, borderRadius: BorderRadius.circular(12)),
            child: Text(
              '$_notSent sale(s) are still only on this phone (no signal) and are NOT in this total. '
              'Get signal and tap "Refresh amounts", or remit them next time.',
              style: const TextStyle(color: AppColors.warnText, fontWeight: FontWeight.w600, fontSize: 12.5),
            ),
          ),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppColors.panelIce, borderRadius: BorderRadius.circular(16)),
          child: Column(children: [
            _line('App orders (cash not yet remitted)', money(_n(r['delivery_amount']))),
            const SizedBox(height: 6),
            _line('Direct deliveries ($directCount)', money(_n(r['direct_amount']))),
            const SizedBox(height: 6),
            _line('Walk-in sales ($walkCount)', money(_n(r['walk_in_amount']))),
            const Divider(height: 20),
            _line('Total', money(total), bold: true),
          ]),
        ),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: _start,
          icon: const Icon(Icons.refresh),
          label: Text(_expired ? 'Make a new code' : 'Refresh amounts'),
        ),
        const SizedBox(height: 8),
        const Text(
          'The code works once. If you record another sale, tap Refresh so the amount is up to date. '
          'The screen stays on until the admin confirms; you get a notification when they do.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: AppColors.textMuted),
        ),
      ],
    );
  }

  Widget _successView() {
    final total = _n(_req?['total']);
    final received = _n(_done?['received_amount']);
    final short = total - received;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.verified, size: 80, color: AppColors.successGreen),
          const SizedBox(height: 16),
          const Text('Remittance confirmed', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Text('The admin received ${money(received)}.', style: const TextStyle(fontSize: 16)),
          if (short > 0.005) ...[
            const SizedBox(height: 8),
            Text('Short by ${money(short)}. It stays on your balance to hand over.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.warnStrong, fontWeight: FontWeight.w700)),
          ] else if (short < -0.005) ...[
            const SizedBox(height: 8),
            Text('${money(-short)} more than expected.',
                style: const TextStyle(color: AppColors.textMuted)),
          ],
          if ((_done?['note'] ?? '').toString().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Note: ${_done!['note']}', style: const TextStyle(color: AppColors.textMuted)),
          ],
          const SizedBox(height: 24),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Done')),
        ]),
      ),
    );
  }

  Widget _line(String label, String value, {bool bold = false}) => Row(children: [
        Expanded(child: Text(label, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w500))),
        Text(value, style: TextStyle(fontWeight: bold ? FontWeight.w900 : FontWeight.w700)),
      ]);
}
