import 'package:material_ui/material_ui.dart';

/// A lightweight, touch-driven perspective surface for large hero cards.
/// It uses a single transform and no animation ticker, keeping the effect
/// inexpensive on mobile while preserving a tactile 3D response.
class CinematicParallax extends StatefulWidget {
  const CinematicParallax({
    super.key,
    required this.child,
    this.maxTilt = 0.045,
  });

  final Widget child;
  final double maxTilt;

  @override
  State<CinematicParallax> createState() => _CinematicParallaxState();
}

class _CinematicParallaxState extends State<CinematicParallax> {
  Offset _tilt = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    final tilt = reduceMotion ? Offset.zero : _tilt;
    final transform = Matrix4.identity()
      ..setEntry(3, 2, 0.0016)
      ..rotateX(tilt.dy)
      ..rotateY(tilt.dx);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanUpdate: reduceMotion
          ? null
          : (details) {
              setState(() {
                _tilt = Offset(
                  (_tilt.dx + details.delta.dx / 850)
                      .clamp(-widget.maxTilt, widget.maxTilt)
                      .toDouble(),
                  (_tilt.dy - details.delta.dy / 850)
                      .clamp(-widget.maxTilt, widget.maxTilt)
                      .toDouble(),
                );
              });
            },
      onPanEnd: reduceMotion ? null : (_) => setState(() => _tilt = Offset.zero),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        transform: transform,
        transformAlignment: Alignment.center,
        child: widget.child,
      ),
    );
  }
}
