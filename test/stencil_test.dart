import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/pdf_export.dart';
import 'package:image_tiles/src/engine/stencil.dart';
import 'package:image_tiles/src/platform/platform.dart' as platform;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  DecodedPixels picture(int w, int h, int Function(int x, int y) gray) {
    final rgba = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      final v = gray(i % w, i ~/ w);
      rgba.fillRange(i * 4, i * 4 + 3, v);
      rgba[i * 4 + 3] = 255;
    }
    return DecodedPixels(w, h, rgba);
  }

  // The second size also covers the smaller copy that large pictures use.
  for (final k in [1, 3]) {
    test(
      'keeps lines and deep shadows, drops soft shading, at ${k}x',
      () async {
        final w = 800 * k, h = 600 * k;
        final out = await platform.decodeFull(
          await makeStencil(
            picture(w, h, (x, y) {
              final (u, v) = (x ~/ k, y ~/ k);
              if ((u - 200).abs() < 2 && v > 100 && v < 500) return 40;
              if (u > 600 && v > 400) return 2;
              // Shading from light to middle gray.
              return 235 - (90 * math.sin(v / 600 * math.pi)).round();
            }),
            StencilStyle.texture,
          ),
        );
        expect((out.width, out.height), (w, h));
        int at(int x, int y) => out.rgba[(y * k * w + x * k) * 4];
        expect(at(200, 300), lessThan(40), reason: 'the line');
        expect(at(700, 500), lessThan(5), reason: 'the deepest shadow');
        for (final (x, y) in [(100, 300), (400, 80), (400, 300), (300, 550)]) {
          expect(at(x, y), greaterThan(250), reason: 'shading at $x, $y');
        }
      },
    );
  }

  test('draws outlines without fills, and dashes around shadows', () async {
    const w = 800, h = 600;
    final out = await platform.decodeFull(
      await makeStencil(
        picture(w, h, (x, y) {
          if (x > 100 && x < 300 && y > 150 && y < 450) return 10;
          // A soft round shadow.
          final r = math.sqrt(math.pow(x - 580, 2) + math.pow(y - 300, 2));
          return 10 + (240 * (r / 180).clamp(0, 1)).round();
        }),
        StencilStyle.lines,
      ),
    );
    final k = out.width / w;
    expect(k, greaterThanOrEqualTo(3));
    expect(out.width / out.height, closeTo(w / h, 1e-9));
    double dark(double x0, double y0, double x1, double y1) {
      var ink = 0, all = 0;
      for (var y = (y0 * k).round(); y < y1 * k; y++) {
        for (var x = (x0 * k).round(); x < x1 * k; x++, all++) {
          if (out.rgba[(y * out.width + x) * 4] < 128) ink++;
        }
      }
      return ink / all;
    }

    expect(dark(120, 170, 280, 430), 0, reason: 'no fill');
    for (var y = 170.0; y < 430; y += 10) {
      expect(dark(94, y, 106, y + 3), greaterThan(0.1), reason: 'edge at $y');
    }
    // The shadow gets some thin dashes, and more of them near its middle.
    expect(dark(400, 120, 760, 480), inExclusiveRange(0.002, 0.05));
  });

  test('blank and tiny pictures work', () async {
    for (final style in StencilStyle.values) {
      for (final (w, h) in [(1, 1), (3, 200), (50, 50)]) {
        final out = await platform.decodeFull(
          await makeStencil(picture(w, h, (x, y) => 255), style),
        );
        expect(out.width * h, out.height * w);
        expect(out.rgba.every((v) => v == 255), isTrue);
      }
    }
  });
}
