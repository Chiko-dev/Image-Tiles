import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/layout.dart';
import '../engine/paper.dart';
import 'board_painter.dart';
import 'theme.dart';

/// Shown once, after the first image is opened. It plays the one gesture that
/// matters using the user's own art.
class Tutorial extends StatefulWidget {
  const Tutorial({
    super.key,
    required this.image,
    required this.sheet,
    required this.aspect,
    required this.onDone,
  });

  final ui.Image image;
  final Sheet sheet;
  final double aspect;
  final VoidCallback onDone;

  @override
  State<Tutorial> createState() => _TutorialState();
}

class _TutorialState extends State<Tutorial>
    with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 4200),
  );
  late final GridStop _from, _to;

  @override
  void initState() {
    super.initState();
    final plan = GridPlan(widget.sheet, widget.aspect);
    _from = plan.stops.first;
    _to = plan.stops[plan.stopIndexForCount(4)];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock.value = 0.62;
    } else if (!_clock.isAnimating) {
      _clock.repeat();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  /// 0 with fingers together, 1 with fingers apart.
  double get _spread {
    final t = _clock.value;
    if (t < 0.12) return 0;
    if (t < 0.55) return Curves.easeInOut.transform((t - 0.12) / 0.43);
    if (t < 0.85) return 1;
    return 1 - Curves.easeInOut.transform((t - 0.85) / 0.15);
  }

  double get _touch {
    final t = _clock.value;
    if (t < 0.1) return t / 0.1;
    if (t < 0.6) return 1;
    return math.max(0, 1 - (t - 0.6) / 0.08);
  }

  BoardFrame _frame() {
    final s = _spread;
    final zoom = Curves.easeInOut.transform(
      ((s - 0.25) / 0.75).clamp(0.0, 1.0),
    );
    final w = ui.lerpDouble(_from.artW, _to.artW, s)!;
    return BoardFrame(
      sheet: widget.sheet,
      cols: ui.lerpDouble(_from.cols, _to.cols, zoom)!,
      rows: ui.lerpDouble(_from.rows, _to.rows, zoom)!,
      artW: w,
      artH: w / widget.aspect,
    );
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Tint.background,
    child: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 720),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                Expanded(
                  child: ExcludeSemantics(
                    child: ClipRect(
                      child: LayoutBuilder(
                        builder: (context, box) {
                          final area = Offset.zero & box.biggest;
                          return CustomPaint(
                            size: box.biggest,
                            painter: BoardPainter(
                              frame: _frame,
                              area: area,
                              image: widget.image,
                              repaint: _clock,
                            ),
                            foregroundPainter: _FingersPainter(this),
                          );
                        },
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                const Text(
                  'Stretch diagonally to tile',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Move two fingers apart to make your art bigger. New sheets '
                  'appear by themselves. Pinch back in for fewer sheets, or '
                  'drag with one finger to move the art. Drag a corner to turn it.'
                  '${kIsWeb ? ' With a mouse, scroll to resize and drag to move.' : ''}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    height: 1.4,
                    color: Tint.muted,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: widget.onDone,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(180, 50),
                  ),
                  child: const Text('Got it'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _FingersPainter extends CustomPainter {
  _FingersPainter(this.state) : super(repaint: state._clock);

  final _TutorialState state;

  @override
  void paint(Canvas canvas, Size size) {
    final touch = state._touch;
    if (touch <= 0) return;
    final reach = ui.lerpDouble(
      28,
      math.min(size.width, size.height) * 0.36,
      state._spread,
    )!;
    final away = const Offset(0.72, -0.69) * reach;
    final center = size.center(Offset.zero);
    canvas.drawLine(
      center - away,
      center + away,
      Paint()
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = Tint.accent.withValues(alpha: 0.7 * touch),
    );
    for (final tip in [center + away, center - away]) {
      canvas
        ..drawCircle(
          tip,
          24,
          Paint()..color = Tint.accent.withValues(alpha: 0.35 * touch),
        )
        ..drawCircle(
          tip,
          15,
          Paint()..color = Tint.accent.withValues(alpha: touch),
        )
        ..drawCircle(
          tip,
          15,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..color = Colors.white.withValues(alpha: touch),
        );
    }
  }

  @override
  bool shouldRepaint(_FingersPainter old) => false;
}
