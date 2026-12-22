import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../engine/layout.dart';
import '../engine/outline.dart';
import '../engine/paper.dart';
import '../engine/pdf_export.dart' show cutDashMm;
import 'theme.dart';

/// "15°", or "-15°" for a turn to the left.
String formatAngle(double degrees) {
  final d = ((degrees + 180) % 360 - 180);
  final text = d.toStringAsFixed(d == d.roundToDouble() ? 0 : 1);
  return '${text == '-180' ? '180' : text.replaceFirst(RegExp(r'^-0(\.0)?$'), '0')}°';
}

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
    this.angle = 0,
    this.outline,
  });

  final Sheet sheet;
  final double cols;
  final double rows;
  final double artW;
  final double artH;
  final double dx;
  final double dy;

  /// Clockwise degrees.
  final double angle;

  /// Where the drawing is, to show the cut lines around it.
  final Outline? outline;

  static const gap = 6.0;

  /// Screen pixels per millimetre that shows every sheet inside [area].
  double scaleIn(Size area) => math.max(
    0.001,
    math.min(
      (area.width - gap * (cols - 1)) / (cols * sheet.pageW),
      (area.height - gap * (rows - 1)) / (rows * sheet.pageH),
    ),
  );

  Offset artCenter(Rect area) => onScreen(Offset(dx, dy), area);

  /// The box around all sheets on screen.
  Rect board(Rect area) {
    final k = scaleIn(area.size);
    return Rect.fromCenter(
      center: area.center,
      width: cols * (sheet.pageW * k + gap) - gap,
      height: rows * (sheet.pageH * k + gap) - gap,
    );
  }

  Offset _onBoard(Offset at, Rect area) {
    final b = board(area);
    return Offset(at.dx.clamp(b.left, b.right), at.dy.clamp(b.top, b.bottom));
  }

  /// Where the art can be turned: at its corners, or at the edge of the sheets
  /// when a corner hangs off them.
  List<Offset> handles(Rect area) => [
    for (final corner in corners(area)) _onBoard(corner, area),
  ];

  /// The art's corners on screen, clockwise from its own top left.
  List<Offset> corners(Rect area) {
    final (c, s) = turn(angle);
    return [
      for (final (x, y) in [
        (-artW / 2, -artH / 2),
        (artW / 2, -artH / 2),
        (artW / 2, artH / 2),
        (-artW / 2, artH / 2),
      ])
        onScreen(Offset(dx + x * c - y * s, dy + x * s + y * c), area),
    ];
  }

  /// The four sides, clockwise from the top one: the way each one faces, where
  /// to grab it, and points along the part of it that is on the sheets.
  ///
  /// The place to grab is level with the middle of the drawing. It waits at the
  /// edge of the sheets when the side hangs off them.
  List<({Offset facing, Offset grip, List<Offset> line})> sides(Rect area) {
    final (c, s) = turn(angle);
    final b = drawingBox(outline ?? fullOutline, artW, artH, angle);
    final middle = Offset(
      dx + (b.left + b.right) / 2,
      dy + (b.top + b.bottom) / 2,
    );
    final halfW = cols * sheet.cellW / 2 + sheet.marginMm;
    final halfH = rows * sheet.cellH / 2 + sheet.marginMm;
    double room(double at, double way, double half) => way.abs() < 1e-9
        ? double.infinity
        : math.max(0, (half - at * way.sign) / way.abs());

    final sheets = board(area).inflate(1);
    final step = 4 / scaleIn(area.size);
    return [
      for (final (x, y, reach, length) in [
        (0, -1, artH / 2, artW),
        (1, 0, artW / 2, artH),
        (0, 1, artH / 2, artW),
        (-1, 0, artW / 2, artH),
      ])
        () {
          final facing = Offset(x * c - y * s, x * s + y * c);
          final along = Offset(-facing.dy, facing.dx);
          final center = Offset(dx, dy) + facing * reach;
          final away =
              (center - middle).dx * facing.dx +
              (center - middle).dy * facing.dy;
          final grip = math.min(
            away,
            math.min(
              room(middle.dx, facing.dx, halfW),
              room(middle.dy, facing.dy, halfH),
            ),
          );
          return (
            facing: facing,
            grip: onScreen(middle + facing * grip, area),
            line: [
              for (var at = -length / 2; at <= length / 2; at += step)
                onScreen(center + along * at, area),
            ].where(sheets.contains).toList(),
          );
        }(),
    ];
  }

  /// Turns millimetres from the middle of the poster into a place on screen.
  /// Sheets are drawn apart, so this depends on the sheet it falls on.
  Offset onScreen(Offset mm, Rect area) {
    final k = scaleIn(area.size);
    double place(double at, double count, double cell, double page) {
      final i = (at / cell + count / 2).floor().clamp(0, count.ceil() - 1);
      return (i - (count - 1) / 2) * (page * k + gap) +
          (at - (i + 0.5 - count / 2) * cell) * k;
    }

    return area.center +
        Offset(
          place(mm.dx, cols, sheet.cellW, sheet.pageW),
          place(mm.dy, rows, sheet.cellH, sheet.pageH),
        );
  }
}

class BoardPainter extends CustomPainter {
  BoardPainter({
    required this.frame,
    required this.area,
    this.image,
    this.guides,
    this.turning,
    this.grips,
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

  /// Whether to show the angle.
  final ValueGetter<bool>? turning;

  /// Whether to mark where the sides can be dragged.
  final ValueGetter<bool>? grips;

  CutBox? _cut;

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame();
    _cut = f.outline == null || f.artW == 0
        ? null
        : CutBox.around(
            outline: f.outline!,
            sheet: f.sheet,
            cols: f.cols,
            rows: f.rows,
            artW: f.artW,
            artH: f.artH,
            dx: f.dx,
            dy: f.dy,
            angle: f.angle,
          );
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
    if (showOutline && image != null && f.artW > 0) {
      if (grips?.call() ?? false) {
        for (final side in f.sides(area)) {
          _paintGrip(canvas, side.grip, side.facing);
        }
      }
      for (final handle in f.handles(area)) {
        _paintHandle(canvas, handle);
      }
      if (turning?.call() ?? false) _paintAngle(canvas, f);
    }
    final (upright, level) = guides?.call() ?? (false, false);
    final board = f.board(area).inflate(10);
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
    final center = origin + Offset(f.dx, f.dy) * k;
    final art = Rect.fromCenter(
      center: Offset.zero,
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
      _turnAround(canvas, center, f.angle);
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
      if (showOutline) {
        _paintOutline(canvas, cell, center, f.angle, art, presence);
      }
    }
    final piece = _cut?.piece(col, row, f.cols, f.rows, s);
    if (piece != null) {
      _paintCutLines(
        canvas,
        Rect.fromLTRB(
          cell.left + piece.left * k,
          cell.top + piece.top * k,
          cell.left + piece.right * k,
          cell.top + piece.bottom * k,
        ),
        cutDashMm * k,
        presence,
      );
    }
    _paintLabel(canvas, page, cell, col, row, presence, f);
  }

  static void _turnAround(Canvas canvas, Offset center, double degrees) =>
      canvas
        ..translate(center.dx, center.dy)
        ..rotate(degrees * math.pi / 180);

  void _paintOutline(
    Canvas canvas,
    Rect cell,
    Offset center,
    double angle,
    Rect art,
    double presence,
  ) {
    canvas.save();
    canvas.clipRect(cell.inflate(1));
    _turnAround(canvas, center, angle);
    canvas.drawRect(
      art,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Tint.accent.withValues(alpha: 0.8 * presence),
    );
    canvas.restore();
  }

  /// The dashes that will be printed around the drawing.
  void _paintCutLines(Canvas canvas, Rect piece, double dash, double presence) {
    final length = math.max(4.0, dash);
    final ends = <Offset>[];
    void line(Offset from, Offset to) {
      final total = (to - from).distance;
      final step = (to - from) / total;
      for (var at = 0.0; at < total; at += 2 * length) {
        ends
          ..add(from + step * at)
          ..add(from + step * math.min(at + length, total));
      }
    }

    final edge = piece.inflate(0.5);
    line(edge.topLeft, edge.topRight);
    line(edge.bottomLeft, edge.bottomRight);
    line(edge.topLeft, edge.bottomLeft);
    line(edge.topRight, edge.bottomRight);
    canvas.drawPoints(
      ui.PointMode.lines,
      ends,
      Paint()
        ..strokeWidth = 1
        ..color = const Color(0xFF6E6E76).withValues(alpha: presence),
    );
  }

  /// A bar along a side, to drag it by.
  void _paintGrip(Canvas canvas, Offset at, Offset facing) {
    final bar = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: 8, height: 34),
      const Radius.circular(4),
    );
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..rotate(facing.direction)
      ..drawRRect(bar, Paint()..color = Colors.white)
      ..drawRRect(
        bar,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = Tint.accent,
      )
      ..restore();
  }

  /// A corner to turn the art by.
  void _paintHandle(Canvas canvas, Offset at) {
    canvas
      ..drawCircle(at, 11, Paint()..color = Colors.white)
      ..drawCircle(
        at,
        11,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = Tint.accent,
      );
    // Three quarters of a circle that ends in an arrow.
    final arrow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = const Color(0xFFD63A17);
    const r = 5.0;
    canvas
      ..drawArc(
        Rect.fromCircle(center: at, radius: r),
        math.pi * 0.5,
        math.pi * 1.5,
        false,
        arrow,
      )
      ..drawPath(
        Path()
          ..moveTo(at.dx + r - 2.8, at.dy - 2.2)
          ..lineTo(at.dx + r, at.dy + 0.8)
          ..lineTo(at.dx + r + 2.8, at.dy - 2.2),
        arrow,
      );
  }

  void _paintAngle(Canvas canvas, BoardFrame f) {
    final at = f._onBoard(f.artCenter(area), area);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: at, width: 92, height: 44),
        const Radius.circular(22),
      ),
      Paint()..color = Tint.panel,
    );
    _paintText(
      canvas,
      at,
      formatAngle(f.angle),
      const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: Tint.text,
      ),
    );
  }

  static void _paintText(Canvas canvas, Offset at, String s, TextStyle style) {
    final text = TextPainter(
      text: TextSpan(text: s, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    text.paint(canvas, at - text.size.center(Offset.zero));
    text.dispose();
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
    final at = page.topRight + Offset(-text.width - 16, 4);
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
