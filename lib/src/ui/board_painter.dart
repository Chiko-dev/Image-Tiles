import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../engine/layout.dart';
import '../engine/paper.dart';
import 'theme.dart';

/// One moment of the board. Columns and rows are fractional while sheets are
/// arriving or leaving, which is what makes the zoom out smooth.
class BoardFrame {
  const BoardFrame({
    required this.sheet,
    required this.cols,
    required this.rows,
    this.artW = 0,
    this.artH = 0,
    this.dx = 0,
    this.dy = 0,
  });

  final Sheet sheet;
  final double cols;
  final double rows;
  final double artW;
  final double artH;
  final double dx;
  final double dy;

  static const gap = 6.0;

  /// Screen pixels per millimetre that shows every sheet inside [area].
  double scaleIn(Size area) => math.max(
    0.001,
    math.min(
      (area.width - gap * (cols - 1)) / (cols * sheet.pageW),
      (area.height - gap * (rows - 1)) / (rows * sheet.pageH),
    ),
  );
}

class BoardPainter extends CustomPainter {
  BoardPainter({
    required this.frame,
    required this.area,
    this.image,
    this.guides,
    this.showOutline = true,
    super.repaint,
  });

  final ValueGetter<BoardFrame> frame;

  /// Where the sheets may go, in the canvas's own coordinates.
  final Rect area;
  final ui.Image? image;
  final bool showOutline;

  /// Whether to mark the middle from top to bottom, and from side to side.
  final ValueGetter<(bool, bool)>? guides;

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame();
    final s = f.sheet;
    final k = f.scaleIn(area.size);
    final pageW = s.pageW * k, pageH = s.pageH * k;
    final stepX = pageW + BoardFrame.gap, stepY = pageH + BoardFrame.gap;

    for (var row = 0; row < f.rows.ceil(); row++) {
      for (var col = 0; col < f.cols.ceil(); col++) {
        final presence = math.min(f.cols - col, f.rows - row).clamp(0.0, 1.0);
        if (presence < 0.02) continue;
        final center =
            area.center +
            Offset(
              (col - (f.cols - 1) / 2) * stepX,
              (row - (f.rows - 1) / 2) * stepY,
            );
        final page = Rect.fromCenter(
          center: center,
          width: pageW,
          height: pageH,
        );
        _paintSheet(canvas, f, page, col, row, k, presence);
      }
    }
    final (upright, level) = guides?.call() ?? (false, false);
    final board = Rect.fromCenter(
      center: area.center,
      width: f.cols * stepX - BoardFrame.gap,
      height: f.rows * stepY - BoardFrame.gap,
    ).inflate(10);
    final line = Paint()
      ..strokeWidth = 2
      ..color = Tint.accent;
    if (upright) canvas.drawLine(board.topCenter, board.bottomCenter, line);
    if (level) canvas.drawLine(board.centerLeft, board.centerRight, line);
  }

  void _paintSheet(
    Canvas canvas,
    BoardFrame f,
    Rect page,
    int col,
    int row,
    double k,
    double presence,
  ) {
    final s = f.sheet;
    canvas.drawRect(
      page,
      Paint()..color = Colors.white.withValues(alpha: presence),
    );

    final cell = page.deflate(s.marginMm * k);
    // Centre of the whole poster, seen from this sheet.
    final origin = Offset(
      cell.left + (f.cols / 2 - col) * s.cellW * k,
      cell.top + (f.rows / 2 - row) * s.cellH * k,
    );
    final art = Rect.fromCenter(
      center: origin + Offset(f.dx, f.dy) * k,
      width: f.artW * k,
      height: f.artH * k,
    );

    final picture = image;
    if (picture == null || f.artW == 0) {
      canvas.drawRect(
        cell,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = const Color(0xFFD9D9DE),
      );
    } else {
      canvas.save();
      canvas.clipRect(cell);
      canvas.drawImageRect(
        picture,
        Rect.fromLTWH(
          0,
          0,
          picture.width.toDouble(),
          picture.height.toDouble(),
        ),
        art,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..color = Colors.black.withValues(alpha: presence),
      );
      canvas.restore();
      if (showOutline) _paintOutline(canvas, page, cell, art, presence);
    }
    _paintLabel(canvas, page, cell, col, row, presence, f);
  }

  void _paintOutline(
    Canvas canvas,
    Rect page,
    Rect cell,
    Rect art,
    double presence,
  ) {
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = Tint.accent.withValues(alpha: 0.8 * presence);
    canvas.save();
    canvas.clipRect(cell.inflate(1));
    canvas.drawRect(art, line);
    canvas.restore();
    for (final corner in [
      art.topLeft,
      art.topRight,
      art.bottomLeft,
      art.bottomRight,
    ]) {
      if (!cell.inflate(1.5).contains(corner)) continue;
      canvas
        ..drawCircle(
          corner,
          4.5,
          Paint()..color = Colors.white.withValues(alpha: presence),
        )
        ..drawCircle(corner, 4.5, line);
    }
  }

  void _paintLabel(
    Canvas canvas,
    Rect page,
    Rect cell,
    int col,
    int row,
    double presence,
    BoardFrame f,
  ) {
    if (page.width < 56 || f.cols * f.rows <= 1.01) return;
    final text = TextPainter(
      text: TextSpan(
        text: TileLayout.label(col, row),
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: const Color(0xFF55555E).withValues(alpha: presence),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final at = page.topRight + Offset(-text.width - 7, 4);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (at & text.size).inflate(3),
        const Radius.circular(4),
      ),
      Paint()..color = Colors.white.withValues(alpha: 0.85 * presence),
    );
    text.paint(canvas, at);
    text.dispose();
  }

  @override
  bool shouldRepaint(BoardPainter old) =>
      old.area != area || old.image != image || old.showOutline != showOutline;
}
