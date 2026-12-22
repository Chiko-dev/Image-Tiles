import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/layout.dart';
import 'package:image_tiles/src/engine/outline.dart';
import 'package:image_tiles/src/engine/paper.dart';

void main() {
  const w = 200, h = 300;

  Uint8List picture(List<int> Function(int x, int y) color) =>
      Uint8List.fromList([
        for (var y = 0; y < h; y++)
          for (var x = 0; x < w; x++) ...color(x, y),
      ]);

  (double, double, double, double) box(Outline o) {
    final x = [for (final p in o) (p.$1 + 0.5) * w]..sort();
    final y = [for (final p in o) (p.$2 + 0.5) * h]..sort();
    return (x.first, y.first, x.last, y.last);
  }

  const white = [255, 255, 255, 255], black = [0, 0, 0, 255];

  void expectBox(Outline o, double l, double t, double r, double b) {
    final (left, top, right, bottom) = box(o);
    expect(left, closeTo(l, 0.01));
    expect(top, closeTo(t, 0.01));
    expect(right, closeTo(r, 0.01));
    expect(bottom, closeTo(b, 0.01));
  }

  test('faint shading counts and a lone speck does not', () {
    final o = findOutline(
      picture((x, y) {
        final speck = x == 5 && y == 5;
        final leaf = x >= 60 && x < 100 && y >= 40 && y < 150;
        final shade = x >= 90 && x < 150 && y >= 140 && y < 260;
        if (speck || leaf) return black;
        if (shade) return [247, 247, 247, 255];
        return white;
      }),
      w,
      h,
    );
    expectBox(o, 60, 40, 150, 260);
  });

  test('see-through and slightly grainy paper are both blank', () {
    bool inside(int x, int y) => x >= 50 && x < 120 && y >= 70 && y < 200;
    expectBox(
      findOutline(picture((x, y) => inside(x, y) ? black : [0, 0, 0, 0]), w, h),
      50,
      70,
      120,
      200, //
    );
    expectBox(
      findOutline(
        picture((x, y) {
          final v = inside(x, y) ? 40 : 238 + (x * 7 + y * 13) % 6;
          return [v, v, v - 5, 255];
        }),
        w,
        h,
      ),
      50,
      70,
      120,
      200, //
    );
  });

  test('a picture without blank paper is kept whole', () {
    expect(
      findOutline(picture((x, y) => [x, y % 256, (x * y) % 256, 255]), w, h),
      fullOutline,
    );
    expect(findOutline(picture((x, y) => black), w, h), fullOutline);
    expect(findOutline(picture((x, y) => white), w, h), fullOutline);
  });

  TileLayout layout(Outline outline, {double angle = 0, double artLeft = 50}) =>
      TileLayout(
        sheet: const Sheet(),
        cols: 2,
        rows: 2,
        artW: 300,
        artH: 450,
        artLeft: artLeft,
        artTop: 62,
        angle: angle,
        outline: outline,
      );

  test('the pieces line up across sheets', () {
    // Wide at the top left, narrow at the bottom right, like a flower stem.
    const outline = [(-.2, -.45), (.1, -.45), (.25, .4), (.05, .4)];
    for (final angle in [0.0, 20.0, 90.0, 215.0]) {
      final l = layout(outline, angle: angle);
      final a1 = l.cutPiece(0, 0)!, a2 = l.cutPiece(1, 0)!;
      final b1 = l.cutPiece(0, 1)!, b2 = l.cutPiece(1, 1)!;
      expect(a1.left, closeTo(b1.left, 1e-9));
      expect(a2.right, closeTo(b2.right, 1e-9));
      expect(a1.top, closeTo(a2.top, 1e-9));
      expect(b1.bottom, closeTo(b2.bottom, 1e-9));
      // Joins are cut exactly where the sheets continue.
      expect((a1.right, a2.left), (l.sheet.cellW, 0));
      expect((a1.bottom, b1.top), (l.sheet.cellH, 0));
    }
  });

  test('a sheet with nothing drawn on it gets no lines', () {
    // The drawing ends 1 mm before the second column.
    const outline = [(-.4, -.4), (.2, -.4), (.2, .4), (-.4, .4)];
    final l = layout(outline, artLeft: 200 - 1 - 0.7 * 300);
    expect(l.cutPiece(1, 0), isNull);
    expect(l.cutPiece(0, 0)!.right, l.sheet.cellW);
  });
}
