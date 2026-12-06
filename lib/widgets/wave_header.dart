import 'package:flutter/material.dart';
import '../services/translations.dart';
import '../theme/app_colors.dart';

/// Wave path shared by the header and the app bar shape.
/// [top] is where the wave's highest point sits; it dips [depth] below that.
Path _wavePath(Rect r, double top, double depth) {
  final w = r.width;
  return Path()
    ..moveTo(r.left, r.top)
    ..lineTo(r.right, r.top)
    ..lineTo(r.right, top + depth * 0.3)
    ..cubicTo(r.left + w * 0.85, top + depth * 1.1, r.left + w * 0.62, top + depth * 1.0, r.left + w * 0.5, top + depth * 0.45)
    ..cubicTo(r.left + w * 0.36, top - depth * 0.15, r.left + w * 0.15, top - depth * 0.1, r.left, top + depth * 0.55)
    ..close();
}

/// App bar shape with a soft wave along the bottom edge. The wave hangs
/// [depth] px below the bar, over the top of the page.
class WaveAppBarBorder extends ShapeBorder {
  final double depth;
  const WaveAppBarBorder({this.depth = 12});

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => getOuterPath(rect);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _wavePath(rect, rect.bottom, depth);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) => WaveAppBarBorder(depth: depth * t);
}

/// Blue gradient header with a curved wave bottom, as in the redesign
/// mockup. Put greetings, titles or stat tiles in [child].
class WaveHeader extends StatelessWidget {
  final Widget child;
  final Color accent;
  final EdgeInsetsGeometry padding;
  final double waveDepth;

  const WaveHeader({
    super.key,
    required this.child,
    this.accent = AppColors.deepOcean,
    this.padding = const EdgeInsets.fromLTRB(20, 16, 20, 48),
    this.waveDepth = 22,
  });

  @override
  Widget build(BuildContext context) {
    return ClipPath(
      clipper: _WaveClipper(waveDepth),
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: AppColors.headerGradient(accent)),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: padding,
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: Colors.white),
              child: IconTheme.merge(data: const IconThemeData(color: Colors.white), child: child),
            ),
          ),
        ),
      ),
    );
  }
}

class _WaveClipper extends CustomClipper<Path> {
  final double depth;
  const _WaveClipper(this.depth);

  @override
  Path getClip(Size size) => _wavePath(Offset.zero & size, size.height - depth, depth * 0.9);

  @override
  bool shouldReclip(_WaveClipper old) => old.depth != depth;
}

/// Small translucent tile for numbers on a blue header (e.g. "3 / 7 Delivered").
class HeaderStat extends StatelessWidget {
  final String value;
  final String label;
  const HeaderStat({super.key, required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Colors.white)),
          Text(label, style: TextStyle(fontSize: 12, color: Colors.white.withValues(alpha: 0.85))),
        ],
      ),
    );
  }
}

/// Pill-shaped order status label with the theme's status colors.
class StatusChip extends StatelessWidget {
  final String status;
  const StatusChip(this.status, {super.key});

  static (String, Color, Color) styleFor(String? status) {
    switch ((status ?? '').toLowerCase()) {
      case 'pending':
        return (tr('Pending'), AppColors.statusPending, AppColors.statusPendingBg);
      case 'assigned':
        return (tr('Assigned'), AppColors.statusAssigned, AppColors.statusAssignedBg);
      case 'in_transit':
        return (tr('In transit'), AppColors.statusInTransit, AppColors.statusInTransitBg);
      case 'delivered':
        return (tr('Delivered'), AppColors.statusDelivered, AppColors.statusDeliveredBg);
      case 'cancelled':
        return (tr('Cancelled'), AppColors.statusCredit, AppColors.statusCreditBg);
      default:
        return (status ?? '-', AppColors.slateMuted, AppColors.panelGray);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (label, fg, bg) = styleFor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg)),
    );
  }
}

/// Small blue all-caps section label ("YOUR ORDER", "DELIVER TO").
class SectionLabel extends StatelessWidget {
  final String text;
  const SectionLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Text(
        text.toUpperCase(),
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: AppColors.labelBlue,
          letterSpacing: 0.7,
        ),
      );
}
