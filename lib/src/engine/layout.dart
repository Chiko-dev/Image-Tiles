import 'dart:math' as math;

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

  (double, double) get boxSize => turnedSize(artW, artH, angle);

  int get count => cols * rows;

  /// "A1" is the top left sheet, "B1" the one below it.
  static String label(int col, int row) =>
      '${String.fromCharCode(65 + row)}${col + 1}';

  /// Artwork position on one page, from the page's top left corner.
  (double, double) artOnPage(int col, int row) => (
    sheet.marginMm + artLeft - col * sheet.cellW,
    sheet.marginMm + artTop - row * sheet.cellH,
  );
}
