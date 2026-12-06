import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

class _TouchRipple {
  final Offset center;
  final DateTime createdAt;
  _TouchRipple(this.center, this.createdAt);
}

/// Universal Scaffold wrapper providing the official Wacky Water splash background,
/// animated bottom wave curves, and interactive touch water ripples across every screen.
class WaterRippleScaffold extends StatefulWidget {
  final PreferredSizeWidget? appBar;
  final Widget? drawer;
  final Widget? bottomNavigationBar;
  final Widget body;

  const WaterRippleScaffold({
    super.key,
    this.appBar,
    this.drawer,
    this.bottomNavigationBar,
    required this.body,
  });

  @override
  State<WaterRippleScaffold> createState() => _WaterRippleScaffoldState();
}

class _WaterRippleScaffoldState extends State<WaterRippleScaffold>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ticker;
  final List<_TouchRipple> _ripples = [];
  DateTime _lastDragSpawn = DateTime.fromMillisecondsSinceEpoch(0);

  static const Duration _rippleLife = Duration(milliseconds: 1100);

  @override
  void initState() {
    super.initState();
    // The controller only runs while touch ripples are visible, so screens
    // are not redrawn every frame when nobody is touching them (saves battery
    // on low-end phones). The waves pause in place between touches.
    _ticker = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    )..addListener(_stopWhenIdle);
  }

  void _stopWhenIdle() {
    final now = DateTime.now();
    _ripples.removeWhere((r) => now.difference(r.createdAt) > _rippleLife);
    if (_ripples.isEmpty && _ticker.isAnimating) _ticker.stop();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _spawnRipple(Offset localPos) {
    final now = DateTime.now();
    _ripples.removeWhere((r) => now.difference(r.createdAt) > _rippleLife);
    _ripples.add(_TouchRipple(localPos, now));
    if (!_ticker.isAnimating) _ticker.repeat();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: widget.appBar,
      drawer: widget.drawer,
      bottomNavigationBar: widget.bottomNavigationBar,
      body: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) => _spawnRipple(e.localPosition),
        onPointerMove: (e) {
          final now = DateTime.now();
          if (now.difference(_lastDragSpawn).inMilliseconds > 90) {
            _lastDragSpawn = now;
            _spawnRipple(e.localPosition);
          }
        },
        child: Stack(
          children: [
            // 1. Official Wacky Water background splash image
            Positioned.fill(
              child: Image.asset(
                'assets/water-bg.jpg',
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) {
                  return Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0xFFE0F2FE),
                          Color(0xFFBAE6FD),
                          Color(0xFF90E0EF),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),

            // 2. Animated wave curves and touch water ripples overlay
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                  animation: _ticker,
                  builder: (context, _) {
                    return CustomPaint(
                      painter: _WaterSurfacePainter(
                        wavePhase: _ticker.value * 2 * math.pi,
                        ripples: List.of(_ripples),
                        rippleLife: _rippleLife,
                      ),
                    );
                  },
                  ),
                ),
              ),
            ),

            // 3. Screen content
            widget.body,
          ],
        ),
      ),
    );
  }
}

class _WaterSurfacePainter extends CustomPainter {
  final double wavePhase;
  final List<_TouchRipple> ripples;
  final Duration rippleLife;

  _WaterSurfacePainter({
    required this.wavePhase,
    required this.ripples,
    required this.rippleLife,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Smooth water wave curves at bottom
    final wavePath1 = Path()..moveTo(0, size.height);
    final baseHeight1 = size.height * 0.90;
    for (double x = 0; x <= size.width; x += 4) {
      final y = baseHeight1 +
          math.sin((x / size.width * 2 * math.pi) + wavePhase) * 12 +
          math.cos((x / size.width * 3 * math.pi) - wavePhase) * 8;
      wavePath1.lineTo(x, y);
    }
    wavePath1
      ..lineTo(size.width, size.height)
      ..close();

    final wavePaint1 = Paint()
      ..color = const Color(0xFF0284C7).withValues(alpha: 0.25)
      ..style = PaintingStyle.fill;
    canvas.drawPath(wavePath1, wavePaint1);

    final wavePath2 = Path()..moveTo(0, size.height);
    final baseHeight2 = size.height * 0.93;
    for (double x = 0; x <= size.width; x += 4) {
      final y = baseHeight2 +
          math.cos((x / size.width * 2 * math.pi) - wavePhase * 1.2) * 10 +
          math.sin((x / size.width * 2.5 * math.pi) + wavePhase) * 6;
      wavePath2.lineTo(x, y);
    }
    wavePath2
      ..lineTo(size.width, size.height)
      ..close();

    final wavePaint2 = Paint()
      ..color = const Color(0xFF026AA7).withValues(alpha: 0.35)
      ..style = PaintingStyle.fill;
    canvas.drawPath(wavePath2, wavePaint2);

    // 2. Concentric water ripples where the user touched
    final now = DateTime.now();
    for (final ripple in ripples) {
      final elapsedMs = now.difference(ripple.createdAt).inMilliseconds;
      if (elapsedMs < 0 || elapsedMs > rippleLife.inMilliseconds) continue;

      final t = elapsedMs / rippleLife.inMilliseconds;
      final eased = Curves.easeOutCubic.transform(t);
      final opacity = (1.0 - t) * 0.35;

      for (int ring = 0; ring < 3; ring++) {
        final ringProgress = (eased - ring * 0.14).clamp(0.0, 1.0);
        if (ringProgress <= 0) continue;

        final radius = ringProgress * 125.0;
        final ringPaint = Paint()
          ..color = AppColors.aquaBlue.withValues(alpha: opacity * (1 - ring * 0.25))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2 - (ring * 0.4);

        canvas.drawCircle(ripple.center, radius, ringPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _WaterSurfacePainter oldDelegate) =>
      oldDelegate.wavePhase != wavePhase || ripples.isNotEmpty || oldDelegate.ripples.isNotEmpty;
}
