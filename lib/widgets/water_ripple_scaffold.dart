import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/water_theme.dart';

class _TouchRipple {
  final Offset center;
  final DateTime createdAt;
  _TouchRipple(this.center, this.createdAt);
}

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
    _ticker = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    )..repeat();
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
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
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
            // Ambient water gradient + gentle wave + interactive touch ripples
            Positioned.fill(
              child: IgnorePointer(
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
            // Foreground app content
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
    // 1. Soft aquatic background gradient
    final bgPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0xFFE6F4FE),
          Color(0xFFF5FAFF),
          Color(0xFFDDF0FD),
        ],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, bgPaint);

    // 2. Subtle ambient wave layer near bottom
    final wavePath = Path()..moveTo(0, size.height);
    final baseHeight = size.height * 0.84;
    for (double x = 0; x <= size.width; x += 8) {
      final y = baseHeight +
          math.sin((x / size.width * 2 * math.pi) + wavePhase) * 10 +
          math.cos((x / size.width * 3 * math.pi) - wavePhase) * 6;
      wavePath.lineTo(x, y);
    }
    wavePath
      ..lineTo(size.width, size.height)
      ..close();

    final wavePaint = Paint()
      ..color = WaterTheme.aquaBlue.withValues(alpha: 0.08)
      ..style = PaintingStyle.fill;
    canvas.drawPath(wavePath, wavePaint);

    // 3. Concentric water ripples where the user touched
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
          ..color = WaterTheme.aquaBlue.withValues(alpha: opacity * (1 - ring * 0.25))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2 - (ring * 0.4);

        canvas.drawCircle(ripple.center, radius, ringPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _WaterSurfacePainter oldDelegate) => true;
}
