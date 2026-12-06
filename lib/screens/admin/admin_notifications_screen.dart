import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/admin_notification_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../utils/validators.dart';
import '../payments/barangay_filter.dart';
import '../payments/date_range_filter_bar.dart';
import '../payments/walk_in_screen.dart';
import 'admin_emergency_reports_screen.dart';
import 'admin_drawer.dart';

/// Every alert the database raised for the admin, newest first, with
/// Date, Barangay and Type filters.
class AdminNotificationsScreen extends StatefulWidget {
  const AdminNotificationsScreen({super.key});

  @override
  State<AdminNotificationsScreen> createState() => _AdminNotificationsScreenState();
}

class _Kind {
  final String label;
  final IconData icon;
  final Color color;
  const _Kind(this.label, this.icon, this.color);
}

const _kinds = <String, _Kind>{
  'new_order': _Kind('New orders', Icons.add_shopping_cart, AppColors.primary),
  'order_cancelled': _Kind('Cancelled orders', Icons.cancel_outlined, AppColors.statusCredit),
  'delivered': _Kind('Deliveries', Icons.local_shipping_outlined, AppColors.statusDelivered),
  'driver_records': _Kind('Driver records', Icons.receipt_long_outlined, AppColors.statusAssigned),
  'walk_in': _Kind('Walk-in sales', Icons.storefront_outlined, AppColors.statusPending),
  'emergency': _Kind('Emergency reports', Icons.warning_amber_rounded, AppColors.warnStrong),
  'damaged': _Kind('Damaged gallons', Icons.broken_image_outlined, AppColors.slateMuted),
};

class _AdminNotificationsScreenState extends State<AdminNotificationsScreen> {
  late final Stream<List<Map<String, dynamic>>> _stream = Supabase.instance.client
      .from('admin_notifications')
      .stream(primaryKey: ['id'])
      .order('created_at', ascending: false)
      .limit(500);

  DateTimeRange? _range;
  String? _brgy;
  String? _kind; // null = all types

  int _id(Map<String, dynamic> r) => (r['id'] as num).toInt();

  Future<void> _markAll(List<Map<String, dynamic>> rows) async {
    try {
      await AdminNotificationService.instance.markRead(rows.where((r) => r['read_at'] == null).map(_id));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  void _open(Map<String, dynamic> r) {
    if (r['read_at'] == null) {
      AdminNotificationService.instance.markRead([_id(r)]).catchError((_) {});
    }
    // Orders and sales live on admin home tabs: switch tab and go back home.
    final tab = switch ('${r['kind']}') {
      'new_order' || 'order_cancelled' => AdminNav.requests,
      'delivered' || 'driver_records' => AdminNav.sales,
      _ => null,
    };
    if (tab != null) {
      AdminNav.tab.value = tab;
      Navigator.of(context).popUntil((route) => route.isFirst);
      return;
    }
    final Widget? page = switch ('${r['kind']}') {
      'walk_in' => const AdminWalkInScreen(),
      'emergency' => const AdminEmergencyReportsScreen(),
      _ => null,
    };
    if (page != null) Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications')),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: _stream,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Could not load notifications: ${friendlyError(snap.error)}\n\n'
                    'Run supabase/03_notifications_and_fixes.sql if you have not yet.', textAlign: TextAlign.center),
              ),
            );
          }
          final all = snap.data ?? const <Map<String, dynamic>>[];
          final rows = all.where((r) {
            final t = DateTime.tryParse('${r['created_at']}')?.toLocal();
            return DateRangeFilterBar.contains(_range, t) &&
                matchesBarangay(_brgy, r['area'] as String?) &&
                (_kind == null || r['kind'] == _kind);
          }).toList();
          final unread = rows.where((r) => r['read_at'] == null).length;

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
            children: [
              DateRangeFilterBar(range: _range, onChanged: (r) => setState(() => _range = r)),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: BarangayFilter(
                    areas: all.map((r) => r['area'] as String?),
                    value: _brgy,
                    onChanged: (v) => setState(() => _brgy = v),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonFormField<String?>(
                    initialValue: _kind,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Type', isDense: true),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('All types')),
                      for (final e in _kinds.entries) DropdownMenuItem<String?>(value: e.key, child: Text(e.value.label)),
                    ],
                    onChanged: (v) => setState(() => _kind = v),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: Text('${rows.length} notifications · $unread unread',
                      style: const TextStyle(fontSize: 12.5, color: AppColors.textMuted)),
                ),
                if (unread > 0)
                  TextButton.icon(
                    onPressed: () => _markAll(rows),
                    icon: const Icon(Icons.done_all, size: 18),
                    label: const Text('Mark all read'),
                  ),
              ]),
              const SizedBox(height: 4),
              if (rows.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('No notifications match these filters.')),
                )
              else
                for (final r in rows) _tile(r),
            ],
          );
        },
      ),
    );
  }

  Widget _tile(Map<String, dynamic> r) {
    final k = _kinds['${r['kind']}'] ?? const _Kind('Other', Icons.notifications_none, AppColors.slateMuted);
    final isUnread = r['read_at'] == null;
    final t = DateTime.tryParse('${r['created_at']}')?.toLocal();
    return Card(
      color: isUnread ? Colors.white : AppColors.paleSurface,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _open(r),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: k.color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                child: Icon(k.icon, color: k.color, size: 21),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${r['title']}',
                        style: TextStyle(fontWeight: isUnread ? FontWeight.w800 : FontWeight.w600, fontSize: 14)),
                    if ((r['body'] as String?)?.isNotEmpty ?? false)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text('${r['body']}', style: const TextStyle(fontSize: 12.5, color: AppColors.textMuted)),
                      ),
                    if (t != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('${formatShortDate(t)} · ${formatTime12(t)}',
                            style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted)),
                      ),
                  ],
                ),
              ),
              if (isUnread)
                Container(
                  width: 10,
                  height: 10,
                  margin: const EdgeInsets.only(top: 4, left: 6),
                  decoration: BoxDecoration(color: k.color, shape: BoxShape.circle),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
