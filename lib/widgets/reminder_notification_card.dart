import 'package:flutter/material.dart';
import '../services/translations.dart';
import '../theme/app_colors.dart';

/// In-app version of the "Reminder Notification" mockup: shown on the
/// customer home screen when the estimated next-order date is close.
/// (This is an on-screen card, not an OS push notification.)
class ReminderNotificationCard extends StatelessWidget {
  final int gallons;
  final int daysUntil;
  final VoidCallback onTap;

  ReminderNotificationCard({
    super.key,
    required this.gallons,
    required this.daysUntil,
    required this.onTap,
  });

  String get _message {
    final String when;
    if (daysUntil < 0) {
      when = tr('now - you may already be running low');
    } else if (daysUntil == 0) {
      when = tr('today');
    } else {
      when = tr('within {0} {1}', [daysUntil, daysUntil == 1 ? tr('day') : tr('days')]);
    }
    return tr('Based on your usual schedule, you may need {0} {1} {2}. Order now?', [gallons, gallons == 1 ? tr('gallon') : tr('gallons'), when]);
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.mist,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                child: Icon(Icons.event_outlined, color: AppColors.primary, size: 21),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('Refill reminder'),
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Color(0xFF0C4A6E))),
                    SizedBox(height: 2),
                    Text(_message, style: TextStyle(fontSize: 13, height: 1.35, color: Color(0xFF0C4A6E))),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: AppColors.primary),
            ],
          ),
        ),
      ),
    );
  }
}
