import 'package:flutter/material.dart';
import '../../services/forecast_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../widgets/wave_header.dart';

/// Weekly / 30-day forecast totals from `forecast_summaries`, with the
/// rough 80% range the Python backtest gives each period.
class ForecastPeriodCards extends StatefulWidget {
  const ForecastPeriodCards({super.key});

  @override
  State<ForecastPeriodCards> createState() => _ForecastPeriodCardsState();
}

class _ForecastPeriodCardsState extends State<ForecastPeriodCards> {
  late final Future<List<ForecastSummary>> _future = ForecastSummary.loadLatest();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<ForecastSummary>>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: LinearProgressIndicator(),
          );
        }
        final rows = (snap.data ?? const []).where((s) => s.period != 'tomorrow').toList();
        if (snap.hasError || rows.isEmpty) return const SizedBox.shrink();
        final model = ForecastService.displayName(rows.first.modelVersion);
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(child: SectionLabel('Weekly and monthly forecast')),
                  Text(model, style: const TextStyle(fontSize: 12, color: AppColors.textMuted, fontWeight: FontWeight.w600)),
                ],
              ),
              const SizedBox(height: 10),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.45,
                children: [for (final s in rows) _card(s)],
              ),
              const SizedBox(height: 6),
              const Text(
                'Range = likely low to high, based on past forecast errors. '
                'Orders already placed are never forecast lower.',
                style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _card(ForecastSummary s) {
    final perDay = s.predicted / (s.end.difference(s.start).inDays + 1);
    final highlight = s.period == 'next_30d';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: highlight ? AppColors.primary : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: highlight ? null : Border.all(color: AppColors.borderSoft),
        boxShadow: highlight ? AppColors.softShadow : null,
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: highlight ? Colors.white : AppColors.inkDark),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(s.label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            Text('${fmtNum(s.predicted.round())} gal',
                style: TextStyle(
                    fontSize: 22, fontWeight: FontWeight.w800, color: highlight ? Colors.white : AppColors.primary)),
            Text(
              '${formatShortDate(s.start)} – ${formatShortDate(s.end)} · ~${fmtNum(perDay.round())}/day\n'
              '${fmtNum(s.low.round())}–${fmtNum(s.high.round())} gal',
              style: TextStyle(
                  fontSize: 11.5, height: 1.3, color: highlight ? Colors.white.withValues(alpha: 0.85) : AppColors.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}
