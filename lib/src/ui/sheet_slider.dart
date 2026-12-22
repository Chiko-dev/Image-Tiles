import 'package:material_ui/material_ui.dart';

import '../engine/layout.dart';
import 'board.dart';
import 'theme.dart';

/// Picks the number of sheets. Dots mark the counts that make this artwork
/// bigger; the ones in between would only add blank paper.
class SheetSlider extends StatelessWidget {
  const SheetSlider({super.key, required this.board});

  final Board board;

  static const _inset = 12.0;

  @override
  Widget build(BuildContext context) {
    final plan = board.plan;
    final stops = plan?.stops ?? const <GridStop>[];
    final index = board.stopIndex;
    void go(int i) {
      if (i != board.stopIndex || board.artW != stops[i].artW) {
        board.fillStop(i);
      }
    }

    return LayoutBuilder(
      builder: (context, box) {
        final track = box.maxWidth - 2 * _inset;
        void pick(double x) => go(
          plan!.stopIndexForCount(1 + (x - _inset) / track * (maxSheets - 1)),
        );

        return Semantics(
          slider: true,
          label: 'Number of sheets',
          value: '${board.count}',
          increasedValue: index + 1 < stops.length
              ? '${stops[index + 1].count}'
              : null,
          decreasedValue: index > 0 ? '${stops[index - 1].count}' : null,
          onIncrease: index + 1 < stops.length ? () => go(index + 1) : null,
          onDecrease: plan != null && index > 0 ? () => go(index - 1) : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: plan == null ? null : (d) => pick(d.localPosition.dx),
            onHorizontalDragUpdate: plan == null
                ? null
                : (d) => pick(d.localPosition.dx),
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: board.count.toDouble()),
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              builder: (context, shown, _) => CustomPaint(
                size: Size(box.maxWidth, 48),
                painter: _SliderPainter(
                  shown: shown,
                  counts: [for (final s in stops) s.count],
                  enabled: plan != null,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SliderPainter extends CustomPainter {
  _SliderPainter({
    required this.shown,
    required this.counts,
    required this.enabled,
  });

  final double shown;
  final List<int> counts;
  final bool enabled;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = SheetSlider._inset;
    const y = 18.0;
    double at(num count) =>
        inset + (count - 1) / (maxSheets - 1) * (size.width - 2 * inset);
    final line = Paint()
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(at(1), y),
      Offset(at(maxSheets), y),
      line..color = Tint.line,
    );
    if (!enabled) return;
    canvas.drawLine(
      Offset(at(1), y),
      Offset(at(shown), y),
      line..color = Tint.accent,
    );

    var lastLabelEnd = double.negativeInfinity;
    for (final c in counts) {
      canvas.drawCircle(
        Offset(at(c), y),
        3,
        Paint()..color = c <= shown ? Tint.text : Tint.muted,
      );
      final text = TextPainter(
        text: TextSpan(
          text: '$c',
          style: TextStyle(
            fontSize: 11,
            fontWeight: c == shown.round() ? FontWeight.w700 : FontWeight.w400,
            color: c == shown.round() ? Tint.text : Tint.muted,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final left = at(c) - text.width / 2;
      if (left > lastLabelEnd + 4) {
        text.paint(canvas, Offset(left, 31));
        lastLabelEnd = left + text.width;
      }
      text.dispose();
    }
    canvas.drawCircle(Offset(at(shown), y), 11, Paint()..color = Tint.text);
    canvas.drawCircle(Offset(at(shown), y), 5, Paint()..color = Tint.accent);
  }

  @override
  bool shouldRepaint(_SliderPainter old) =>
      old.shown != shown || old.enabled != enabled || old.counts != counts;
}
