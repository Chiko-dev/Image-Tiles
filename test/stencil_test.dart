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

  test('blank and tiny pictures work', () async {
    for (final (w, h) in [(1, 1), (3, 200), (50, 50)]) {
      final out = await platform.decodeFull(
        await makeStencil(picture(w, h, (x, y) => 255)),
      );
      expect((out.width, out.height), (w, h));
      expect(out.rgba.every((v) => v == 255), isTrue);
    }
  });
}
