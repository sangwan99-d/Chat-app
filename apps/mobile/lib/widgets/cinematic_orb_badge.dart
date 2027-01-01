// The current Flutter stable SDK marks several Material APIs used here as deprecated.\n// Keep this isolated canvas widget compatible across supported Flutter targets.\n// ignore_for_file: deprecated_member_use\nimport 'dart:math' as math;
import 'package:flutter/material.dart';

/// Reusable perspective orb for Chat's home, account and conversation surfaces.
/// Uses Flutter canvas/3D transforms only: no remote assets, API keys or WebView.
class CinematicOrbBadge extends StatefulWidget {
  const CinematicOrbBadge({super.key, this.size = 96, this.compact = false});
  final double size;
  final bool compact;

  @override
  State<CinematicOrbBadge> createState() => _CinematicOrbBadgeState();
}

class _CinematicOrbBadgeState extends State<CinematicOrbBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 16),
  )..repeat();

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _motion,
        builder: (context, child) {
          final phase = _motion.value * math.pi * 2;
          return SizedBox(
            width: size * 1.42,
            height: size * 1.42,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Transform.rotate(
                  angle: -0.32 + math.sin(phase) * 0.07,
                  child: Container(
                    width: size * 1.34,
                    height: size * 0.53,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: Colors.white.withOpacity(widget.compact ? 0.20 : 0.32),
                        width: 1.1,
                      ),
                      borderRadius: BorderRadius.all(Radius.elliptical(size, size * 0.42)),
                    ),
                  ),
                ),
                Transform.rotate(
                  angle: 0.62 - math.sin(phase * 0.7) * 0.08,
                  child: Container(
                    width: size * 1.16,
                    height: size * 0.46,
                    decoration: BoxDecoration(
                      border: Border.all(color: const Color(0xFFBFB7FF).withOpacity(0.42)),
                      borderRadius: BorderRadius.all(Radius.elliptical(size, size * 0.4)),
                    ),
                  ),
                ),
                Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.identity()
                    ..setEntry(3, 2, 0.0018)
                    ..rotateY(math.sin(phase) * 0.16)
                    ..rotateX(math.cos(phase * 0.8) * 0.10),
                  child: Container(
                    width: size * 0.76,
                    height: size * 0.76,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const RadialGradient(
                        center: Alignment(-0.35, -0.42),
                        radius: 0.92,
                        colors: [
                          Color(0xFFE0DCFF),
                          Color(0xFF9C90FF),
                          Color(0xFF6556D9),
                          Color(0xFF292454),
                        ],
                        stops: [0, 0.24, 0.68, 1],
                      ),
                      border: Border.all(color: Colors.white.withOpacity(0.48), width: 1),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF9C90FF).withOpacity(0.35),
                          blurRadius: size * 0.28,
                          spreadRadius: size * 0.015,
                        ),
                        BoxShadow(
                          color: Colors.black.withOpacity(0.18),
                          blurRadius: size * 0.22,
                          offset: Offset(0, size * 0.08),
                        ),
                      ],
                    ),
                    child: CustomPaint(painter: _OrbGridPainter(phase)),
                  ),
                ),
                Positioned(
                  top: size * 0.20 + math.sin(phase * 1.2) * size * 0.04,
                  right: size * 0.22,
                  child: Container(
                    width: widget.compact ? 4 : 6,
                    height: widget.compact ? 4 : 6,
                    decoration: const BoxDecoration(
                      color: Color(0xFFF2EFFF),
                      shape: BoxShape.circle,
                      boxShadow: [BoxShadow(color: Color(0xFFD9D2FF), blurRadius: 9)],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _OrbGridPainter extends CustomPainter {
  const _OrbGridPainter(this.phase);
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipPath(Path()..addOval(rect));
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.65
      ..color = Colors.white.withOpacity(0.24);
    final center = rect.center;
    for (var i = -2; i <= 2; i++) {
      final x = center.dx + i * size.width * 0.19 + math.sin(phase) * size.width * 0.04;
      canvas.drawOval(
        Rect.fromCenter(center: Offset(x, center.dy), width: size.width * 0.28, height: size.height * 0.94),
        paint,
      );
    }
    for (var i = -1; i <= 1; i++) {
      final y = center.dy + i * size.height * 0.22;
      canvas.drawOval(
        Rect.fromCenter(center: Offset(center.dx, y), width: size.width * 0.96, height: size.height * 0.30),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _OrbGridPainter oldDelegate) => oldDelegate.phase != phase;
}
