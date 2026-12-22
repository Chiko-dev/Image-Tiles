import 'package:material_ui/material_ui.dart';

import 'board.dart';
import 'theme.dart';

/// Sets how firmly edges are redrawn on large prints. All the way left is off,
/// and then the sheets hold the original pixels.
class SharpenSlider extends StatelessWidget {
  const SharpenSlider({
    super.key,
    required this.board,
    required this.onDragging,
  });

  final Board board;

  /// Called with true when a finger lands and false when it lifts.
  final ValueChanged<bool> onDragging;

  @override
  Widget build(BuildContext context) {
    final usable = board.canSharpen;
    final value = board.sharpen;
    final status = board.art == null
        ? 'Off'
        : !usable
        ? 'Not needed'
        : value == 0
        ? 'Off'
        : '${(value * 100).round()}%';
    return Row(
      children: [
        const SizedBox(width: 8),
        ExcludeSemantics(
          child: Text(
            'Sharpen',
            style: TextStyle(color: usable ? Tint.text : Tint.muted),
          ),
        ),
        Expanded(
          child: _Track(
            value: usable ? value : 0,
            onChanged: usable ? board.setSharpen : null,
            onDragging: onDragging,
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 36, maxWidth: 84),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              status,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: usable && value > 0 ? Tint.accent : Tint.muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
      ],
    );
  }
}

/// Matches the look of the sheets slider above it.
class _Track extends StatelessWidget {
  const _Track({
    required this.value,
    required this.onChanged,
    required this.onDragging,
  });

  final double value;
  final ValueChanged<double>? onChanged;
  final ValueChanged<bool> onDragging;

  static const _inset = 16.0;
  static const _step = 0.05;

  static String _say(double v) => v == 0 ? 'Off' : '${(v * 100).round()}%';

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final change = onChanged;
      void set(double v) {
        final next = (v / _step).round() * _step;
        if (next != value) change!(next.clamp(0, 1));
      }

      void pick(double x) => set((x - _inset) / (box.maxWidth - 2 * _inset));
      void nudge(double by) {
        onDragging(true);
        set(value + by);
        onDragging(false);
      }

      final up = change != null && value < 1;
      final down = change != null && value > 0;
      return Semantics(
        slider: true,
        enabled: change != null,
        label: 'Sharpen',
        value: _say(value),
        increasedValue: up ? _say(value + _step) : null,
        decreasedValue: down ? _say(value - _step) : null,
        onIncrease: up ? () => nudge(_step) : null,
        onDecrease: down ? () => nudge(-_step) : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: change == null
              ? null
              : (d) {
                  onDragging(true);
                  pick(d.localPosition.dx);
                },
          onTapUp: change == null ? null : (_) => onDragging(false),
          onHorizontalDragStart: change == null
              ? null
              : (_) => onDragging(true),
          onHorizontalDragUpdate: change == null
              ? null
              : (d) => pick(d.localPosition.dx),
          onHorizontalDragEnd: change == null ? null : (_) => onDragging(false),
          onHorizontalDragCancel: change == null
              ? null
              : () => onDragging(false),
          child: CustomPaint(
            size: Size(box.maxWidth, 48),
            painter: _TrackPainter(value, enabled: change != null),
          ),
        ),
      );
    },
  );
}

class _TrackPainter extends CustomPainter {
  const _TrackPainter(this.value, {required this.enabled});

  final double value;
  final bool enabled;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final from = Offset(_Track._inset, y);
    final to = Offset(size.width - _Track._inset, y);
    final at = Offset.lerp(from, to, value)!;
    final line = Paint()
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(from, to, line..color = Tint.line);
    if (!enabled) return;
    if (value > 0) canvas.drawLine(from, at, line..color = Tint.accent);
    canvas
      ..drawCircle(at, 11, Paint()..color = Tint.text)
      ..drawCircle(
        at,
        5,
        Paint()..color = value > 0 ? Tint.accent : Tint.muted,
      );
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.value != value || old.enabled != enabled;
}
