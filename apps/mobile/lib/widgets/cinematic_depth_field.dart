// ignore_for_file: deprecated_member_use
import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Lightweight animated depth artwork for screens and large visual surfaces.
/// It is rendered natively with CustomPainter: no WebView, model downloads or keys.
class CinematicDepthField extends StatefulWidget {
  const CinematicDepthField({
    super.key,
    this.opacity = 0.16,
    this.tint = const Color(0xFF8D80FF),
  });

  final double opacity;
  final Color tint;

  @override
  State<CinematicDepthField> createState() => _CinematicDepthFieldState();
}

class _CinematicDepthFieldState extends State<CinematicDepthField>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 34),
  )..repeat();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _motion.stop();
    } else if (!_motion.isAnimating) {
      _motion.repeat();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _DepthFieldPainter(
          animation: _motion,
          tint: widget.tint,
          opacity: widget.opacity.clamp(0.0, 1.0).toDouble(),
        ),
        size: Size.infinite,
      );
}

class _DepthFieldPainter extends CustomPainter {
  _DepthFieldPainter({
    required this.animation,
    required this.tint,
    required this.opacity,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final Color tint;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || opacity <= 0) return;
    final phase = animation.value * math.pi * 2;
    final center = Offset(size.width * 0.84, size.height * 0.18);
    final radius = math.min(size.width, size.height).clamp(100.0, 380.0).toDouble();

    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          tint.withOpacity(opacity * 0.25),
          tint.withOpacity(opacity * 0.09),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: center, radius: radius * 1.8));
    canvas.drawCircle(center, radius * 1.8, glow);

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8
      ..color = tint.withOpacity(opacity * 0.48);
    final bright = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..color = tint.withOpacity(opacity * 0.72);

    // Elliptical orbital paths with a gentle shifting perspective.
    for (var i = 0; i < 4; i++) {
      final width = radius * (1.7 + i * 0.34);
      final height = radius * (0.48 + i * 0.11);
      final rect = Rect.fromCenter(
        center: center + Offset(math.sin(phase + i) * 8, math.cos(phase * 0.7) * 5),
        width: width,
        height: height,
      );
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(-0.34 + i * 0.12 + math.sin(phase * 0.35) * 0.035);
      canvas.translate(-center.dx, -center.dy);
      canvas.drawOval(rect, i == 1 ? bright : line);
      canvas.restore();
    }

    // Curved latitude bands create a subtle wireframe/depth cue.
    final globeCenter = Offset(size.width * 0.88, size.height * 0.22);
    final globeRadius = radius * 0.58;
    for (var band = -2; band <= 2; band++) {
      final y = band * globeRadius * 0.31;
      final bandWidth = math.sqrt(
        math.max(0.0, 1 - math.pow(y / globeRadius, 2)),
      ) * globeRadius;
      final rect = Rect.fromCenter(
        center: globeCenter + Offset(0, y),
        width: bandWidth * 2,
        height: math.max(5.0, globeRadius * 0.18).toDouble(),
      );
      canvas.drawOval(rect, band == 0 ? bright : line);
    }

    final particlePaint = Paint()..color = tint.withOpacity(opacity * 0.9);
    for (var i = 0; i < 26; i++) {
      final seed = i * 2.399963;
      final drift = phase * (i.isEven ? 0.12 : -0.09);
      final distance = radius * (0.48 + (i % 7) * 0.22);
      final point = Offset(
        size.width * (0.12 + (i % 6) * 0.15) + math.cos(seed + drift) * distance * 0.12,
        size.height * (0.10 + (i % 9) * 0.095) + math.sin(seed * 1.3 + drift) * distance * 0.10,
      );
      canvas.drawCircle(point, i % 6 == 0 ? 1.8 : 1.0, particlePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _DepthFieldPainter oldDelegate) =>
      oldDelegate.tint != tint || oldDelegate.opacity != opacity;
}
