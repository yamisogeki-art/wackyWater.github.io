import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../utils/validators.dart';
import 'remittance_code.dart';

double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;

/// ADMIN: scan the QR on the driver's phone (or type the code). Scanning a valid
/// code records the cash as RECEIVED right away (no extra Confirm step): the
/// walk-in / direct sales in the bundle are locked and the app-order cash is saved
/// as a remittance (confirm_remittance in supabase/10_qr_remittance.sql).
/// If the cash counted is short, the admin sets "Cash short" BEFORE scanning.
class ScanRemittanceScreen extends StatefulWidget {
  const ScanRemittanceScreen({super.key});

  @override
  State<ScanRemittanceScreen> createState() => _ScanRemittanceScreenState();
}

class _ScanRemittanceScreenState extends State<ScanRemittanceScreen> {
  final _scanner = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    // "normal", not "noDuplicates": the same QR must work again after the sheet is closed.
    detectionSpeed: DetectionSpeed.normal,
  );
  bool _busy = false; // a code is being looked up / shown
  bool _confirmedAny = false;
  ({double amount, String reason})? _short; // used by the next scan only
  DateTime _quietUntil = DateTime(2000); // short pause after a sheet closes / a wrong QR

  SupabaseClient get _db => Supabase.instance.client;

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  /// Camera start/stop can fail (no camera, permission denied); the error view handles that.
  Future<void> _safe(Future<void> Function() f) async {
    try {
      await f();
    } catch (_) {}
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: error ? Colors.red : null),
    );
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_busy || DateTime.now().isBefore(_quietUntil)) return;
    for (final b in capture.barcodes) {
      final code = parseRemitCode(b.rawValue);
      if (code != null) {
        await _open(code);
        return;
      }
    }
    // The camera sees the same wrong QR many times a second: say it once, then wait.
    _quietUntil = DateTime.now().add(const Duration(seconds: 3));
    _snack('This is not a WackySmart remittance QR.', error: true);
  }

  Future<void> _typeCode() async {
    final c = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Type the code'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(labelText: 'Code on the driver\'s phone', hintText: 'ABCDE-12345'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Open')),
        ],
      ),
    );
    c.dispose();
    if (code == null) return;
    final parsed = parseRemitCode(code);
    if (parsed == null) {
      _snack('The code has 10 letters/numbers, e.g. ABCDE-12345.', error: true);
      return;
    }
    await _open(parsed);
  }

  Future<void> _open(String code) async {
    setState(() => _busy = true);
    await _safe(_scanner.stop);
    try {
      final res = await _db.rpc('lookup_remittance', params: {'p_code': code});
      if (!mounted) return;
      final info = Map<String, dynamic>.from(res as Map);
      Map<String, dynamic>? result;
      if ('${info['status']}' == 'pending') {
        // Scanning = received. Full amount, unless "Cash short" was set before scanning.
        final short = _short;
        final done = await _db.rpc('confirm_remittance', params: {
          'p_code': code,
          'p_received': short?.amount ?? _n(info['total']),
          'p_note': short?.reason,
        });
        result = Map<String, dynamic>.from(done as Map);
        _confirmedAny = true;
        if (mounted) setState(() => _short = null);
      }
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
        builder: (_) => _RemittanceSheet(code: code, info: info, result: result),
      );
    } catch (e) {
      _snack(friendlyError(e), error: true);
    } finally {
      if (mounted) {
        // Give the admin a moment to move the phone away before it scans again.
        _quietUntil = DateTime.now().add(const Duration(milliseconds: 1500));
        setState(() => _busy = false);
        await _safe(_scanner.start);
      }
    }
  }

  /// Cash counted is less (or more) than the driver's total: set it before scanning.
  Future<void> _setShort() async {
    final amount = TextEditingController(text: _short?.amount.toStringAsFixed(2) ?? '');
    final reason = TextEditingController(text: _short?.reason ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cash counted differs'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Enter the cash you actually counted. The next QR you scan records this amount '
              'instead of the driver\'s full total. Walk-in sales the cash does not cover stay owed.',
              style: TextStyle(fontSize: 13)),
          const SizedBox(height: 12),
          TextField(
            controller: amount,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Cash counted ₱'),
          ),
          const SizedBox(height: 8),
          TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (required)')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Use for next scan')),
        ],
      ),
    );
    final a = double.tryParse(amount.text.trim().replaceAll(',', ''));
    final r = reason.text.trim();
    amount.dispose();
    reason.dispose();
    if (ok != true) return;
    if (a == null || a <= 0 || r.isEmpty) {
      _snack('Enter the amount and a reason.', error: true);
      return;
    }
    setState(() => _short = (amount: a, reason: r));
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _confirmedAny);
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          title: const Text('Scan remittance QR'),
          actions: [
            IconButton(
              tooltip: 'Flashlight',
              icon: const Icon(Icons.flashlight_on_outlined),
              onPressed: () => _scanner.toggleTorch(),
            ),
          ],
        ),
        body: Stack(children: [
          MobileScanner(
            controller: _scanner,
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  'Camera not available (${error.errorCode.name}).\nUse "Type code" below.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
          // Viewfinder frame
          IgnorePointer(
            child: Center(
              child: Container(
                width: 250,
                height: 250,
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.foam, width: 3),
                  borderRadius: BorderRadius.circular(24),
                ),
              ),
            ),
          ),
          if (_busy) const Center(child: CircularProgressIndicator()),
          Positioned(
            left: 20,
            right: 20,
            bottom: 28,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text(
                'Count the cash first, then point the camera at the QR on the driver\'s Remit cash screen. '
                'Scanning records the cash as received.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
              if (_short != null) ...[
                const SizedBox(height: 10),
                InputChip(
                  label: Text('Next scan records ${money(_short!.amount)} (${_short!.reason})'),
                  onDeleted: () => setState(() => _short = null),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(spacing: 10, alignment: WrapAlignment.center, children: [
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _typeCode,
                  icon: const Icon(Icons.keyboard),
                  label: const Text('Type code'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _setShort,
                  icon: const Icon(Icons.money_off),
                  label: const Text('Cash short?'),
                ),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Result of a scan: "Received" (recorded automatically), or why the code cannot be used.
class _RemittanceSheet extends StatelessWidget {
  final String code;
  final Map<String, dynamic> info;
  final Map<String, dynamic>? result; // set when the scan recorded the cash
  const _RemittanceSheet({required this.code, required this.info, this.result});

  Map<String, dynamic> get i => info;
  double get _total => _n(i['total']);

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      child: result != null ? _doneView(context) : _detailsView(context),
    );
  }

  Widget _doneView(BuildContext context) {
    final r = result!;
    final short = _total - _n(r['received']);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      const SizedBox(height: 12),
      const Icon(Icons.verified, size: 72, color: AppColors.successGreen),
      const SizedBox(height: 12),
      Text('Received ${money(_n(r['received']))}',
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
      Text('from ${r['driver_name'] ?? 'driver'} · payment received', style: const TextStyle(color: AppColors.textMuted)),
      if (short.abs() >= 0.01) ...[
        const SizedBox(height: 8),
        Text(short > 0 ? 'Short by ${money(short)} from ${money(_total)}' : 'Over by ${money(-short)} from ${money(_total)}',
            style: const TextStyle(color: AppColors.warnStrong, fontWeight: FontWeight.w700)),
      ],
      const SizedBox(height: 16),
      _line('Walk-in / direct sales confirmed (${r['walk_in_confirmed']})', money(_n(r['walk_in_amount']))),
      const SizedBox(height: 6),
      _line('App-order cash recorded', money(_n(r['delivery_amount']))),
      if (((r['walk_in_still_waiting'] as num?) ?? 0) > 0) ...[
        const SizedBox(height: 12),
        Text(
          '${r['walk_in_still_waiting']} walk-in sale(s) not covered by this cash are still waiting. '
          'The driver hands them over next time.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.warnStrong, fontWeight: FontWeight.w700),
        ),
      ],
      const SizedBox(height: 20),
      SizedBox(
        width: double.infinity,
        child: FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Scan next')),
      ),
    ]);
  }

  Widget _detailsView(BuildContext context) {
    final status = '${i['status']}';
    const open = false; // an open code is recorded at scan time, so this view is for used / expired codes
    final walkIns = List<Map<String, dynamic>>.from((i['walk_ins'] as List?) ?? const []);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Center(
        child: Container(width: 40, height: 4, decoration: BoxDecoration(color: AppColors.border, borderRadius: BorderRadius.circular(4))),
      ),
      const SizedBox(height: 14),
      Row(children: [
        const CircleAvatar(backgroundColor: AppColors.lightAqua, child: Icon(Icons.local_shipping_outlined, color: AppColors.deepOcean)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${i['driver_name'] ?? 'Driver'}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            Text('Code ${prettyRemitCode(code)}', style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
          ]),
        ),
      ]),
      if (!open) ...[
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.warnBg, borderRadius: BorderRadius.circular(14)),
          child: Text(
            switch (status) {
              'confirmed' => 'Already used: ${money(_n(i['received_amount']))} received '
                  '${i['confirmed_at'] == null ? '' : formatTime12(DateTime.parse('${i['confirmed_at']}').toLocal())}.',
              'expired' => 'This code has expired. Ask the driver to tap "Make a new code".',
              _ => 'This code was replaced by a newer one. Scan the code on the driver\'s phone now.',
            },
            style: const TextStyle(color: AppColors.warnText, fontWeight: FontWeight.w700),
          ),
        ),
      ],
      const SizedBox(height: 16),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: AppColors.panelIce, borderRadius: BorderRadius.circular(16)),
        child: Column(children: [
          _line('App orders', money(_n(i['delivery_amount']))),
          const SizedBox(height: 6),
          if (i['direct_amount'] != null) ...[
            _line('Direct deliveries (${i['direct_count']})', money(_n(i['direct_amount']))),
            const SizedBox(height: 6),
          ],
          _line('Walk-in sales (${i['walk_in_count']})', money(_n(i['walk_in_amount']))),
          const Divider(height: 20),
          _line('Expected cash', money(_total), bold: true),
        ]),
      ),
      if (walkIns.isNotEmpty)
        Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('Show ${walkIns.length} walk-in / direct sales', style: const TextStyle(fontSize: 14)),
            children: [
              for (final w in walkIns)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${w['sale_type'] == 'direct_delivery' && w['customer_name'] != 'Direct delivery' ? 'Direct · ' : ''}'
                      '${w['customer_name']} · ${fmtNum(_n(w['gallons']))} gal'),
                  subtitle: Text([
                    if (parseLocal(w['sold_at']) != null)
                      '${formatShortDate(parseLocal(w['sold_at'])!)} ${formatTime12(parseLocal(w['sold_at'])!)}',
                    if (w['area'] != null) '${w['area']}',
                  ].join(' · ')),
                  trailing: Text(money(_n(w['collected'])), style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
            ],
          ),
        ),
      ...[
        const SizedBox(height: 16),
        OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    ]);
  }

  Widget _line(String label, String value, {bool bold = false}) => Row(children: [
        Expanded(child: Text(label, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w500))),
        Text(value, style: TextStyle(fontWeight: bold ? FontWeight.w900 : FontWeight.w700)),
      ]);
}
