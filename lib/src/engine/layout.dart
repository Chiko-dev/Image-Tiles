import 'dart:math' as math;

import 'join_marks.dart';
import 'outline.dart';
import 'paper.dart';

const maxSheets = 24;

/// Tolerance that keeps "exactly two sheets wide" from rounding up to three.
const _epsilon = 1e-6;

/// The largest artwork that fits one particular grid of sheets.
class GridStop {
  const GridStop(this.cols, this.rows, this.artW);

  final int cols;
  final int rows;
  final double artW;

  int get count => cols * rows;
}

/// Which grids a piece of artwork passes through as it grows.
class GridPlan {
  GridPlan(this.sheet, this.aspect) : stops = _stops(sheet, aspect);

  final Sheet sheet;

  /// Artwork width divided by height.
  final double aspect;

  /// The useful grids of up to [maxSheets] sheets, smallest first. Grids that
  /// would add paper for less than [_snap] of extra size are left out.
  final List<GridStop> stops;

  /// How far past a full grid the artwork must grow before more sheets are
  /// added. Without this a hair too much would cost a whole row of paper.
  static const _snap = 1.03;

  static List<GridStop> _stops(Sheet sheet, double aspect) {
    final widths = <double>[
      for (var i = 1; i <= maxSheets; i++) ...[
        i * sheet.cellW,
        i * sheet.cellH * aspect,
      ],
    ]..sort();
    final stops = <GridStop>[];
    for (final w in widths) {
      final cols = _cells(w, sheet.cellW);
      final rows = _cells(w / aspect, sheet.cellH);
      if (cols * rows > maxSheets) break;
      final stop = GridStop(cols, rows, w);
      if (stops.isNotEmpty &&
          stops.last.cols == cols &&
          stops.last.rows == rows) {
        stops.last = stop;
      } else {
        stops.add(stop);
      }
    }
    final useful = <GridStop>[];
    for (final s in stops) {
      if (useful.isEmpty || s.artW > useful.last.artW * _snap) useful.add(s);
    }
    return useful;
  }

  static int _cells(double length, double cell) =>
      math.max(1, (length / cell - _epsilon).ceil());

  double get minW => stops.first.artW * 0.1;
  double get maxW => stops.last.artW;

  double clampW(double w) => w.clamp(minW, maxW);

  /// Clamps [w] and pulls it back onto a full grid when it is barely past it.
  double snapW(double w) {
    for (final s in stops) {
      if (w > s.artW && w <= s.artW * _snap) return s.artW;
    }
    return clampW(w);
  }

  int stopIndexFor(double w) {
    final i = stops.indexWhere((s) => w <= s.artW * (1 + _epsilon));
    return i < 0 ? stops.length - 1 : i;
  }

  /// The stop whose sheet count is nearest to [count].
  int stopIndexForCount(num count) {
    var best = 0;
    for (var i = 1; i < stops.length; i++) {
      if ((stops[i].count - count).abs() < (stops[best].count - count).abs()) {
        best = i;
      }
    }
    return best;
  }
}

/// Cosine and sine of an angle in degrees, exact for quarter turns.
(double, double) turn(double degrees) => switch (degrees % 360) {
  0 => (1, 0),
  90 => (0, 1),
  180 => (-1, 0),
  270 => (0, -1),
  final d => (math.cos(d * math.pi / 180), math.sin(d * math.pi / 180)),
};

/// The upright box around a [w] by [h] picture turned by [degrees].
(double, double) turnedSize(double w, double h, double degrees) {
  final (c, s) = turn(degrees);
  return (w * c.abs() + h * s.abs(), w * s.abs() + h * c.abs());
}

/// The upright box around the drawing on [artW] by [artH] art turned by
/// [degrees], measured from the art's centre.
///
/// Blank paper outside it may hang off the sheets. [spare] keeps a little of
/// it, in case the finest marks at the edge were taken for paper.
({double left, double top, double right, double bottom}) drawingBox(
  Outline outline,
  double artW,
  double artH,
  double degrees, {
  bool spare = true,
}) {
  final (c, s) = turn(degrees);
  final extra = spare ? math.max(artW, artH) / 300 : 0;
  var left = double.infinity, top = double.infinity;
  var right = -double.infinity, bottom = -double.infinity;
  for (final (u, v) in outline) {
    for (final (ex, ey)
        in spare
            ? [
                (-extra, -extra),
                (extra, -extra),
                (extra, extra),
                (-extra, extra),
              ]
            : [(0, 0)]) {
      final px = (u * artW + ex).clamp(-artW / 2, artW / 2);
      final py = (v * artH + ey).clamp(-artH / 2, artH / 2);
      final x = px * c - py * s, y = px * s + py * c;
      left = math.min(left, x);
      right = math.max(right, x);
      top = math.min(top, y);
      bottom = math.max(bottom, y);
    }
  }
  return (left: left, top: top, right: right, bottom: bottom);
}

/// White left around the drawing when it is cut out.
const cutSpaceMm = 3.0;

/// One upright rectangle around the drawing, across all sheets. Cutting along
/// it leaves pieces whose edges line up when they are joined.
///
/// Measured in millimetres from the middle of the poster.
class CutBox {
  const CutBox._(this.left, this.top, this.right, this.bottom);

  factory CutBox.around({
    required Outline outline,
    required Sheet sheet,
    required double cols,
    required double rows,
    required double artW,
    required double artH,
    required double dx,
    required double dy,
    required double angle,
  }) {
    final box = drawingBox(outline, artW, artH, angle, spare: false);
    // The space never reaches onto a sheet that has nothing drawn on it.
    double low(double at, double count, double cell) {
      final i = ((at / cell + count / 2) + 1e-6).floor();
      return math.max(at - cutSpaceMm, (math.max(i, 0) - count / 2) * cell);
    }

    return CutBox._(
      low(dx + box.left, cols, sheet.cellW),
      low(dy + box.top, rows, sheet.cellH),
      -low(-dx - box.right, cols, sheet.cellW),
      -low(-dy - box.bottom, rows, sheet.cellH),
    );
  }

  final double left, top, right, bottom;

  /// The part on one sheet, from the top left of its printable area, or null
  /// when nothing is drawn there. Sides that meet the next sheet are exactly 0
  /// or the size of that area.
  ///
  /// When sheets overlap, the piece keeps a tab of repeated art on its right and
  /// bottom, for the next sheet to lie on.
  ({double left, double top, double right, double bottom})? piece(
    int col,
    int row,
    double cols,
    double rows,
    Sheet sheet,
  ) {
    final x = (col - cols / 2) * sheet.cellW;
    final y = (row - rows / 2) * sheet.cellH;
    double within(double v, double size) =>
        v < 1e-3 ? 0 : (v > size - 1e-3 ? size : v);
    final tab = sheet.overlapMm / 2;
    double withTab(double v, double size) =>
        v > size + 1e-3 ? math.min(v, size + tab) : within(v, size);
    final piece = (
      left: within(left - x, sheet.cellW),
      top: within(top - y, sheet.cellH),
      right: withTab(right - x, sheet.cellW),
      bottom: withTab(bottom - y, sheet.cellH),
    );
    return piece.right - piece.left < 0.5 || piece.bottom - piece.top < 0.5
        ? null
        : piece;
  }
}

/// A fully resolved poster: which sheets, and where the artwork sits on them.
///
/// Poster coordinates are millimetres with the origin at the top left of the
/// joined printable areas (margins excluded).
class TileLayout {
  const TileLayout({
    required this.sheet,
    required this.cols,
    required this.rows,
    required this.artW,
    required this.artH,
    required this.artLeft,
    required this.artTop,
    this.angle = 0,
    this.outline,
    this.ink,
  });

  final Sheet sheet;
  final int cols;
  final int rows;
  final double artW;
  final double artH;

  /// Where the artwork's top left corner is before it is turned.
  final double artLeft;
  final double artTop;

  /// Clockwise turn around the artwork's centre, in degrees.
  final double angle;

  /// Where the drawing is. Without it no cut lines are printed.
  final Outline? outline;

  /// Where the art is light, to put the marks there.
  final InkMap? ink;

  /// How much of the overlap a sheet prints past each side of its own part.
  ({double left, double top, double right, double bottom}) extra(
    int col,
    int row,
  ) {
    final strip = sheet.overlapMm / 2;
    return (
      left: col > 0 ? strip : 0,
      top: row > 0 ? strip : 0,
      right: col < cols - 1 ? strip : 0,
      bottom: row < rows - 1 ? strip : 0,
    );
  }

  ({double left, double top, double right, double bottom})? cutPiece(
    int col,
    int row,
  ) => _cut?.piece(col, row, cols.toDouble(), rows.toDouble(), sheet);

  CutBox? get _cut => outline == null
      ? null
      : CutBox.around(
          outline: outline!,
          sheet: sheet,
          cols: cols.toDouble(),
          rows: rows.toDouble(),
          artW: artW,
          artH: artH,
          dx: artLeft + (artW - cols * sheet.cellW) / 2,
          dy: artTop + (artH - rows * sheet.cellH) / 2,
          angle: angle,
        );

  (double, double) get boxSize => turnedSize(artW, artH, angle);

  /// Printed width and height of the drawing, without blank paper around it.
  (double, double) get drawingSize {
    final b = drawingBox(
      outline ?? fullOutline,
      artW,
      artH,
      angle,
      spare: false,
    );
    return (b.right - b.left, b.bottom - b.top);
  }

  int get count => cols * rows;

  /// "A1" is the top left sheet, "B1" the one below it.
  static String label(int col, int row) =>
      '${String.fromCharCode(65 + row)}${col + 1}';

  /// Artwork position on one page, from the page's top left corner.
  (double, double) artOnPage(int col, int row) => (
    sheet.edgeMm + artLeft - col * sheet.cellW,
    sheet.edgeMm + artTop - row * sheet.cellH,
  );
}
