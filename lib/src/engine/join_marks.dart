import 'dart:math' as math;
import 'dart:typed_data';

import 'layout.dart';

/// How dark each part of a picture is, from 0 (white) to 255.
class InkMap {
  const InkMap(this.width, this.height, this.ink);

  /// Shrinks [rgba] so that no side is longer than [most]. Every spot takes the
  /// darkest pixel in it, so that thin lines do not fade away.
  factory InkMap.of(Uint8List rgba, int w, int h, {int most = 700}) {
    final step = math.max(1, (math.max(w, h) / most).ceil());
    final width = (w / step).ceil(), height = (h / step).ceil();
    final ink = Uint8List(width * height);
    for (var y = 0, at = 0; y < h; y++) {
      final row = y ~/ step * width;
      for (var x = 0; x < w; x++, at += 4) {
        final light =
            (rgba[at] * 77 + rgba[at + 1] * 150 + rgba[at + 2] * 29) >> 8;
        final v = (255 - light) * rgba[at + 3] ~/ 255;
        final i = row + x ~/ step;
        if (v > ink[i]) ink[i] = v;
      }
    }
    return InkMap(width, height, ink);
  }

  final int width, height;
  final Uint8List ink;

  /// The share of ink at ([u], [v]), in shares of the picture's size from its
  /// middle. Outside the picture there is none.
  double at(double u, double v) {
    final x = ((u + 0.5) * width).floor(), y = ((v + 0.5) * height).floor();
    if (x < 0 || y < 0 || x >= width || y >= height) return 0;
    return ink[y * width + x] / 255;
  }
}

/// A numbered cross on the line where two sheets meet. Both sheets print it in
/// the same place on the art.
class JoinMark {
  JoinMark({
    required this.number,
    required this.col,
    required this.row,
    required this.upright,
    required this.x,
    required this.y,
    required this.tone,
  });

  final int number;

  /// The sheet on the left of the join, or above it.
  final int col, row;

  /// Whether the sheets lie side by side, so that the join runs up and down.
  final bool upright;

  /// Millimetres from the top left of the joined printable areas.
  final double x, y;

  /// Gray of the lines, from 0 (black) to 1 (white).
  final double tone;

  /// Light enough to stay out of most stencils, for marks on blank paper.
  static const lightTone = 0.6;

  bool isOn(int c, int r) =>
      c == col && r == row ||
      (upright ? c == col + 1 && r == row : c == col && r == row + 1);

  /// How far the lines reach from the middle.
  static const reachMm = 4.6;
  static const lineMm = 0.2;

  /// Straight lines in millimetres from the middle of the mark.
  ///
  /// The number is there twice, on either side of the join, so that it can be
  /// read on each sheet once the other one is cut away or covers it.
  late final List<(double, double, double, double)> lines = [
    (-3, 0, 3, 0),
    (0, -3, 0, 3),
    for (var i = 0; i < 16; i++)
      (
        1.3 * math.cos(i * math.pi / 8),
        1.3 * math.sin(i * math.pi / 8),
        1.3 * math.cos((i + 1) * math.pi / 8),
        1.3 * math.sin((i + 1) * math.pi / 8),
      ),
    ..._number(1.3, -4.1),
    ..._number(-1.3 - _numberWidth, 1.7),
  ];

  static const _high = 2.4, _step = 1.95;

  double get _numberWidth => ('$number'.length - 1) * _step + 0.6 * _high;

  Iterable<(double, double, double, double)> _number(
    double left,
    double top,
  ) sync* {
    for (final (i, digit) in '$number'.codeUnits.indexed) {
      final x = left + i * _step;
      for (final stroke in _digits[digit - 0x30]) {
        for (var p = 0; p + 3 < stroke.length; p += 2) {
          yield (
            x + stroke[p] * _high,
            top + stroke[p + 1] * _high,
            x + stroke[p + 2] * _high,
            top + stroke[p + 3] * _high,
          );
        }
      }
    }
  }

  // Each stroke lists its corners as x, y, x, y, in shares of the height.
  static const List<List<List<double>>> _digits = [
    [
      [0, .2, .15, 0, .45, 0, .6, .2, .6, .8, .45, 1, .15, 1, 0, .8, 0, .2],
    ],
    [
      [.1, .22, .35, 0, .35, 1],
    ],
    [
      [0, .2, .15, 0, .45, 0, .6, .18, .6, .4, 0, 1, .6, 1],
    ],
    [
      [0, .1, .15, 0, .45, 0, .6, .15, .6, .33, .45, .47, .2, .47],
      [.45, .47, .6, .62, .6, .85, .45, 1, .15, 1, 0, .9],
    ],
    [
      [.45, 1, .45, 0, 0, .7, .6, .7],
    ],
    [
      [.55, 0, .08, 0, .03, .45, .4, .4, .6, .55, .6, .82, .42, 1, .12, 1],
      [.12, 1, 0, .9],
    ],
    [
      [.5, 0, .15, .3, 0, .62, 0, .82, .15, 1, .45, 1, .6, .82, .6, .62],
      [.6, .62, .45, .46, .15, .46, 0, .62],
    ],
    [
      [0, 0, .6, 0, .2, 1],
    ],
    [
      [.15, .47, 0, .32, 0, .15, .15, 0, .45, 0, .6, .15, .6, .32, .45, .47],
      [.15, .47, 0, .65, 0, .85, .15, 1, .45, 1, .6, .85, .6, .65, .45, .47],
      [.15, .47, .45, .47],
    ],
    [
      [.1, 1, .45, .7, .6, .38, .6, .18, .45, 0, .15, 0, 0, .18, 0, .38],
      [0, .38, .15, .54, .45, .54, .6, .38],
    ],
  ];
}

/// Two marks for every pair of sheets that meet, one near each end, so that a
/// tilted sheet shows as well. Each one goes where the art is lightest.
List<JoinMark> placeJoinMarks(TileLayout l) {
  if (l.sheet.overlapMm == 0 || l.count == 1) return const [];
  final marks = <JoinMark>[];
  final (c, s) = turn(l.angle);
  final middleX = l.artLeft + l.artW / 2, middleY = l.artTop + l.artH / 2;

  double inkAt(double x, double y) {
    final dx = x - middleX, dy = y - middleY;
    return l.ink?.at((dx * c + dy * s) / l.artW, (dy * c - dx * s) / l.artH) ??
        0;
  }

  // Every other millimetre of the space that a mark takes up.
  double inkUnder(double x, double y) {
    var sum = 0.0;
    for (var v = -4; v <= 4; v += 2) {
      for (var u = -4; u <= 4; u += 2) {
        sum += inkAt(x + u, y + v);
      }
    }
    return sum / 25;
  }

  void join(int col, int row, bool upright) {
    final a = l.cutPiece(col, row);
    final b = upright ? l.cutPiece(col + 1, row) : l.cutPiece(col, row + 1);
    if (a == null || b == null) return;
    final cell = upright ? l.sheet.cellH : l.sheet.cellW;
    final start = (upright ? row : col) * cell;
    // The corners stay free, because four sheets overlap there.
    final low = start + (upright ? a.top : a.left) + 5;
    final high = start + math.min(upright ? a.bottom : a.right, cell) - 5;
    if (high < low) return;
    final seam = upright
        ? (col + 1) * l.sheet.cellW
        : (row + 1) * l.sheet.cellH;
    final reach = (high - low) * 0.4;
    for (final (from, way)
        in high - low < 20 ? [((low + high) / 2, 0)] : [(low, 1), (high, -1)]) {
      var best = double.infinity, place = from, ink = 0.0;
      for (var step = 0.0; step <= (way == 0 ? 0 : reach); step += 1) {
        final at = from + way * step;
        final here = upright ? inkUnder(seam, at) : inkUnder(at, seam);
        // Far apart is better, but clear of the lines matters more.
        final cost = here + 0.1 * step / (reach + 1);
        if (cost < best) {
          (best, place, ink) = (cost, at, here);
        }
      }
      marks.add(
        JoinMark(
          number: marks.length + 1,
          col: col,
          row: row,
          upright: upright,
          x: upright ? seam : place,
          y: upright ? place : seam,
          // Without blank paper nearby it has to stand out from the art.
          tone: ink < 0.15
              ? JoinMark.lightTone
              : ink < 0.5
              ? 0.1
              : 1,
        ),
      );
    }
  }

  for (var row = 0; row < l.rows; row++) {
    for (var col = 0; col < l.cols; col++) {
      if (col + 1 < l.cols) join(col, row, true);
      if (row + 1 < l.rows) join(col, row, false);
    }
  }
  return marks;
}
