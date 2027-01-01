// ignore_for_file: deprecated_member_use
import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Tactile, lightweight 3D-style identity surface used by conversation rows.
class CinematicAvatar extends StatefulWidget {
  const CinematicAvatar({
    super.key,
    required this.label,
    this.size = 52,
    this.paletteIndex = 0,
    this.isGroup = false,
    this.showPresence = false,
  });

  final String label;
  final double size;
  final int paletteIndex;
  final bool isGroup;
  final bool showPresence;

  @override
  State<CinematicAvatar> createState() => _CinematicAvatarState();
}

class _CinematicAvatarState extends State<CinematicAvatar>
    with SingleTickerProviderStateMixin {
  static const _palettes = <List<Color>>[
    [Color(0xFFE9E5FF), Color(0xFFB8ACFF), Color(0xFF6656D9)],
    [Color(0xFFE0F2FE), Color(0xFF9DD9F4), Color(0xFF397EB5)],
    [Color(0xFFFCE7F3), Color(0xFFF5B5D5), Color(0xFFB94E8A)],
    [Color(0xFFE3F4EC), Color(0xFF9AD8B8), Color(0xFF368B68)],
  ];

  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 5200),
  )..repeat();
  Offset _dragTilt = Offset.zero;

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
  Widget build(BuildContext context) {
    final colors = _palettes[widget.paletteIndex % _palettes.length];
    final initial = widget.label.trim().isEmpty
        ? '?'
        : widget.label.trim().characters.first.toUpperCase();
    final diameter = widget.size;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: (details) {
        setState(() {
          _dragTilt = Offset(
            (_dragTilt.dx + details.delta.dx / diameter).clamp(-0.22, 0.22).toDouble(),
            (_dragTilt.dy + details.delta.dy / diameter).clamp(-0.22, 0.22).toDouble(),
          );
        });
      },
      onPanEnd: (_) => setState(() => _dragTilt = Offset.zero),
      child: SizedBox(
        width: diameter + 5,
        height: diameter + 5,
        child: AnimatedBuilder(
          animation: _motion,
          builder: (context, child) {
            final phase = _motion.value * math.pi * 2;
            final float = math.sin(phase) * 0.035;
            return Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.002)
                ..rotateX(_dragTilt.dy + math.sin(phase * 0.5) * 0.025)
                ..rotateY(_dragTilt.dx + math.cos(phase * 0.5) * 0.035)
                ..translate(0.0, float * diameter),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  CustomPaint(
                    size: Size.square(diameter + 4),
                    painter: _AvatarOrbitPainter(
                      phase: phase,
                      color: colors.last,
                    ),
                  ),
                  Container(
                    width: diameter - 5,
                    height: diameter - 5,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: colors,
                      ),
                      border: Border.all(color: Colors.white.withOpacity(0.92), width: 2),
                      boxShadow: [
                        BoxShadow(
                          color: colors.last.withOpacity(0.22),
                          blurRadius: 13,
                          offset: const Offset(0, 5),
                        ),
                        const BoxShadow(
                          color: Color(0x1A20164D),
                          blurRadius: 4,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Center(
                      child: Text(
                        initial,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: diameter * 0.39,
                          fontWeight: FontWeight.w900,
                          shadows: const [
                            Shadow(color: Color(0x5520144D), blurRadius: 5, offset: Offset(0, 2)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (widget.isGroup)
                    Positioned(
                      right: -1,
                      bottom: 0,
                      child: Container(
                        width: diameter * 0.36,
                        height: diameter * 0.36,
                        decoration: BoxDecoration(
                          color: const Color(0xFF5143B5),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                        child: Icon(Icons.groups_rounded, size: diameter * 0.21, color: Colors.white),
                      ),
                    ),
                  if (widget.showPresence)
                    Positioned(
                      right: 1,
                      bottom: 2,
                      child: Container(
                        width: diameter * 0.2,
                        height: diameter * 0.2,
                        decoration: BoxDecoration(
                          color: const Color(0xFF22B77A),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _AvatarOrbitPainter extends CustomPainter {
  const _AvatarOrbitPainter({required this.phase, required this.color});

  final double phase;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final rect = Rect.fromCenter(
      center: center,
      width: size.width * 0.9,
      height: size.height * 0.9,
    );
    final orbit = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = color.withOpacity(0.42);
    canvas.drawArc(rect, phase, math.pi * 1.35, false, orbit);
    final dot = Offset(
      center.dx + math.cos(phase) * size.width * 0.45,
      center.dy + math.sin(phase) * size.height * 0.45,
    );
    canvas.drawCircle(dot, 2.1, Paint()..color = color.withOpacity(0.85));
  }

  @override
  bool shouldRepaint(covariant _AvatarOrbitPainter oldDelegate) =>
      oldDelegate.phase != phase || oldDelegate.color != color;
}
