import 'package:flutter/material.dart';

import '../services/walk_in_outbox.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';

/// "3 sales saved on this phone, not sent yet · Send now". Hidden when empty.
/// Sales the server refused are listed with Retry / Discard.
class OutboxBanner extends StatelessWidget {
  const OutboxBanner({super.key, this.onSent});

  /// Called after "Send now" sent at least one sale (refresh the screen).
  final VoidCallback? onSent;

  @override
  Widget build(BuildContext context) {
    final box = WalkInOutbox.instance;
    return ValueListenableBuilder<List<PendingSale>>(
      valueListenable: box.pending,
      builder: (context, items, _) {
        if (items.isEmpty) return const SizedBox.shrink();
        final waiting = items.where((p) => p.error == null).toList();
        final refused = items.where((p) => p.error != null).toList();
        final cash = waiting.fold<double>(0, (s, p) => s + p.cash);
        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.warnBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.warnStrong.withValues(alpha: 0.3)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (waiting.isNotEmpty)
              Row(children: [
                const Icon(Icons.cloud_off, color: AppColors.warnStrong),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${waiting.length} sale(s) · ${money(cash)} saved on this phone, not sent yet. '
                    'They are sent automatically when there is signal.',
                    style: const TextStyle(color: AppColors.warnText, fontWeight: FontWeight.w600, fontSize: 12.5),
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: box.sending,
                  builder: (context, busy, _) => TextButton(
                    onPressed: busy
                        ? null
                        : () async {
                            final n = await box.flush();
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text(n > 0 ? '$n sale(s) sent.' : 'Still no connection. Will keep trying.'),
                            ));
                            if (n > 0) onSent?.call();
                          },
                    child: busy
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Send now'),
                  ),
                ),
              ]),
            for (final p in refused) ...[
              if (waiting.isNotEmpty) const Divider(height: 16),
              Text(
                'Not accepted: ${p.isDirect ? 'Direct delivery' : 'Walk-in'} · ${fmtNum(p.gallons)} gal · '
                '${formatShortDate(p.soldAt)} ${formatTime12(p.soldAt)}',
                style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.warnText),
              ),
              Text(p.error ?? '', style: const TextStyle(fontSize: 12, color: AppColors.warnStrong)),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(onPressed: () => box.retry(p.clientId), child: const Text('Retry')),
                TextButton(
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('Discard this sale?'),
                        content: const Text('It never reached the server. Only discard it if it was a mistake '
                            'or you recorded it again.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
                          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Discard')),
                        ],
                      ),
                    );
                    if (ok == true) await box.discard(p.clientId);
                  },
                  child: const Text('Discard'),
                ),
              ]),
            ],
          ]),
        );
      },
    );
  }
}
