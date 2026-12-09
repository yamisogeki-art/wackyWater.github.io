import 'package:flutter/material.dart';

import '../services/customer_notification_service.dart';
import '../services/translations.dart';

/// Red "Unpaid" strip shown to the customer while a delivered order is still
/// unpaid (see CustomerNotificationService). Hidden when there is none.
class UnpaidBanner extends StatelessWidget {
  const UnpaidBanner({super.key, this.onView});

  /// Opens the order history.
  final VoidCallback? onView;

  static const _red = Color(0xFFB91C1C);
  static const _redBg = Color(0xFFFEE2E2);

  @override
  Widget build(BuildContext context) {
    final service = CustomerNotificationService.instance;
    return ValueListenableBuilder<List<Map<String, dynamic>>>(
      valueListenable: service.unpaid,
      builder: (context, rows, _) {
        if (rows.isEmpty) return const SizedBox.shrink();
        final r = rows.first;
        return Material(
          color: _redBg,
          child: Container(
            decoration: const BoxDecoration(border: Border(top: BorderSide(color: _red, width: 2))),
            padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
            child: Row(children: [
              const Icon(Icons.payments_outlined, color: _red),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(
                    rows.length > 1
                        ? '${CustomerNotificationService.titleOf(r)} (${tr('+{0} more', [rows.length - 1])})'
                        : CustomerNotificationService.titleOf(r),
                    style: const TextStyle(fontWeight: FontWeight.w800, color: _red),
                  ),
                  Text(CustomerNotificationService.bodyOf(r),
                      style: const TextStyle(fontSize: 12.5, color: Color(0xFF7F1D1D))),
                ]),
              ),
              if (onView != null)
                TextButton(
                  onPressed: onView,
                  style: TextButton.styleFrom(foregroundColor: _red),
                  child: Text(tr('View')),
                ),
              IconButton(
                tooltip: tr('Close'),
                icon: const Icon(Icons.close, size: 20, color: _red),
                onPressed: () => service.dismiss(r),
              ),
            ]),
          ),
        );
      },
    );
  }
}
