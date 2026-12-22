import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/layout.dart';
import 'package:image_tiles/src/engine/paper.dart';
import 'package:image_tiles/src/engine/sharpen.dart';
import 'package:image_tiles/src/ui/artwork.dart';

Uint8List rgba(int w, int h, List<int> Function(int x, int y) color) =>
    Uint8List.fromList([
      for (var y = 0; y < h; y++)
        for (var x = 0; x < w; x++) ...color(x, y),
    ]);

Uint8List run(Sharpener s) {
  final out = Uint8List(s.width * s.height * s.channels);
  for (var y = 0; y < s.height; y++) {
    s.writeRow(y, out, y * s.width * s.channels);
  }
  return out;
}

void main() {
  test('is only offered when the print needs more pixels', () {
    expect(sharpenFactor(2480, 3508, 200), isNull);
    expect(sharpenFactor(1000, 1000, 254), 3);
    expect(sharpenFactor(100, 100, 2000), 4);
    final f = sharpenFactor(8000, 8000, 5000)!;
    expect(8000 * 8000 * f * f, closeTo(80e6, 1));
  });

  test('comes closer to a disc drawn large than plain enlarging does', () {
    double disc(double x, double y, double size) {
      final r = math.sqrt(
        math.pow(x - size / 2, 2) + math.pow(y - size / 2, 2),
      );
      return 255 * (r - size * 0.35 + 0.5).clamp(0, 1).toDouble();
    }

    final small = rgba(60, 60, (x, y) {
      var sum = 0.0;
      for (var i = 0; i < 64; i++) {
        sum += disc(
          (x + (i % 8 + 0.5) / 8) * 8,
          (y + (i ~/ 8 + 0.5) / 8) * 8,
          480,
        );
      }
      final v = (sum / 64).round();
      return [v, v, v, 255];
    });
    double error(double strength) {
      final out = run(Sharpener(small, 60, 60, factor: 4, strength: strength));
      var sum = 0.0;
      for (var i = 0; i < out.length; i++) {
        sum += (out[i] - disc(i % 240 + 0.5, i ~/ 240 + 0.5, 240)).abs();
      }
      return sum;
    }

    expect(error(1), lessThan(error(0) / 2));
    expect(error(0.5), lessThan(error(0)));
  });

  test('leaves soft shading alone and adds no new shades', () {
    final ramp = rgba(64, 8, (x, y) => [x * 3, x * 3, x * 3, 255]);
    expect(
      run(Sharpener(ramp, 64, 8, factor: 3, strength: 1)),
      run(Sharpener(ramp, 64, 8, factor: 3, strength: 0)),
    );
    final step = rgba(
      20,
      20,
      (x, y) => x < 10 ? [40, 60, 80, 255] : [200, 180, 160, 255],
    );
    final s = Sharpener(step, 20, 20, factor: 3, strength: 1);
    final out = run(s);
    expect(s.channels, 3);
    for (var i = 0; i < out.length; i += 3) {
      expect(out[i], inInclusiveRange(40, 200));
      expect(out[i + 1], inInclusiveRange(60, 180));
      expect(out[i + 2], inInclusiveRange(80, 160));
    }
  });

  test('see-through areas become white paper', () {
    final clear = rgba(8, 8, (x, y) => [0, 0, 0, 0]);
    final out = run(Sharpener(clear, 8, 8, factor: 2, strength: 1));
    expect(out.toSet(), {255});
  });

  test('exports more pixels only when it is on', () async {
    const layout = TileLayout(
      sheet: Sheet(),
      cols: 2,
      rows: 2,
      artW: 400,
      artH: 560,
      artLeft: 0,
      artTop: 7,
    );
    final bytes = File('test/fixtures/sideways.jpg').readAsBytesSync();
    final art = await Artwork.open(bytes, 'sideways.jpg');
    final off = latin1.decode(await art.exportPdf(layout));
    final on = latin1.decode(await art.exportPdf(layout, sharpen: 0.5));
    expect(off, contains('/DCTDecode'));
    expect(on, isNot(contains('/DCTDecode')));
    expect(on, contains('/Width ${art.pixelW * 4} /Height ${art.pixelH * 4} '));
    // Already upright, so the pages must not turn it again.
    expect(on, contains('1 0 0 1 0 0 cm /Art Do'));
    art.dispose();
  });
}
