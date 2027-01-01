// ignore_for_file: deprecated_member_use
import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Lightweight, real-time 3D wireframe artwork for the authentication backdrop.
/// The sphere is projected from rotating 3D coordinates, so it stays native
/// across Android, web and desktop without a WebView or external model asset.
class CinematicAuthBackdrop extends StatefulWidget {
  const CinematicAuthBackdrop({super.key});

  @override
  State<CinematicAuthBackdrop> createState() => _CinematicAuthBackdropState();
}

class _CinematicAuthBackdropState extends State<CinematicAuthBackdrop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rotation = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 28),
  )..repeat();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _rotation.stop();
    } else if (!_rotation.isAnimating) {
      _rotation.repeat();
    }
  }

  @override
  void dispose() {
    _rotation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: CustomPaint(
          painter: _OrbPainter(_rotation),
          size: Size.infinite,
        ),
      );
}

class _OrbPainter extends CustomPainter {
  _OrbPainter(this.rotation) : super(repaint: rotation);
  final Animation<double> rotation;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final shortest = math.min(size.width, size.height);
    final radius = (shortest * 0.205).clamp(76.0, 142.0).toDouble();
    final center = Offset(size.width * 0.79, size.height * 0.235);
    final angle = rotation.value * math.pi * 2;

    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          const Color(0xFF8B7CFF).withValues(alpha: 0.19),
          const Color(0xFF6254D9).withValues(alpha: 0.07),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: center, radius: radius * 1.9));
    canvas.drawCircle(center, radius * 1.9, glow);

    final spherePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..color = const Color(0xFFB8B0FF).withValues(alpha: 0.34);
    final brightPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..color = const Color(0xFFD8D2FF).withValues(alpha: 0.62);

    Offset project(double x, double y, double z) {
      final cy = math.cos(angle);
      final sy = math.sin(angle);
      final rx = x * cy + z * sy;
      final rz = -x * sy + z * cy;
      final tilt = 0.42;
      final ry = y * math.cos(tilt) - rz * math.sin(tilt);
      final depth = y * math.sin(tilt) + rz * math.cos(tilt);
      final perspective = 3.4 / (3.4 + depth);
      return center + Offset(rx * radius * perspective, ry * radius * perspective);
    }

    // Longitudes: each curve is sampled in 3D then perspective-projected.
    for (var meridian = 0; meridian < 12; meridian++) {
      final longitude = meridian * math.pi / 12;
      final path = Path();
      for (var step = 0; step <= 64; step++) {
        final latitude = -math.pi / 2 + math.pi * step / 64;
        final point = project(
          math.cos(latitude) * math.cos(longitude),
          math.sin(latitude),
          math.cos(latitude) * math.sin(longitude),
        );
        if (step == 0) {
          path.moveTo(point.dx, point.dy);
        } else {
          path.lineTo(point.dx, point.dy);
        }
      }
      canvas.drawPath(path, meridian % 3 == 0 ? brightPaint : spherePaint);
    }

    // Latitude rings.
    for (var ring = -3; ring <= 3; ring++) {
      final latitude = ring * math.pi / 8;
      final path = Path();
      for (var step = 0; step <= 96; step++) {
        final longitude = math.pi * 2 * step / 96;
        final point = project(
          math.cos(latitude) * math.cos(longitude),
          math.sin(latitude),
          math.cos(latitude) * math.sin(longitude),
        );
        if (step == 0) {
          path.moveTo(point.dx, point.dy);
        } else {
          path.lineTo(point.dx, point.dy);
        }
      }
      canvas.drawPath(path, ring == 0 ? brightPaint : spherePaint);
    }

    // Two tilted orbital paths create a layered depth cue around the globe.
    for (var orbit = 0; orbit < 2; orbit++) {
      final orbitPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = orbit == 0 ? 1.1 : 0.7
        ..color = const Color(0xFF9C91FF).withValues(alpha: orbit == 0 ? 0.38 : 0.22);
      final rect = Rect.fromCenter(
        center: center,
        width: radius * (orbit == 0 ? 3.05 : 2.55),
        height: radius * (orbit == 0 ? 0.92 : 1.28),
      );
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(orbit == 0 ? -0.28 : 0.58);
      canvas.translate(-center.dx, -center.dy);
      canvas.drawOval(rect, orbitPaint);
      canvas.restore();
    }

    // A few soft particles keep the backdrop alive without competing with text.
    final particlePaint = Paint()..color = const Color(0xFFC8C1FF).withValues(alpha: 0.5);
    for (var i = 0; i < 18; i++) {
      final phase = angle + i * 2.399;
      final distance = radius * (1.35 + (i % 4) * 0.34);
      final point = center +
          Offset(math.cos(phase) * distance, math.sin(phase * 1.13) * distance * 0.72);
      canvas.drawCircle(point, i % 5 == 0 ? 1.8 : 1.0, particlePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _OrbPainter oldDelegate) =>
      oldDelegate.rotation != rotation;
}
