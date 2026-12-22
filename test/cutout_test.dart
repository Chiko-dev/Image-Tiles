import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/cutout.dart';
import 'package:image_tiles/src/engine/pdf_export.dart';
import 'package:image_tiles/src/engine/source_image.dart';
import 'package:image_tiles/src/platform/platform.dart' as platform;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const w = 1300, h = 900;
  final random = math.Random(4);
  final photo = Uint8List(w * h * 4);
  for (var i = 0; i < photo.length; i++) {
    photo[i] = i % 4 == 3 ? 255 : random.nextInt(256);
  }
  final px = DecodedPixels(w, h, photo);

  Float32List mask(bool Function(double u, double v) inside, [double v = 1]) {
    final out = Float32List(cutoutSide * cutoutSide);
    for (var i = 0; i < out.length; i++) {
      final u = i % cutoutSide / cutoutSide, t = i ~/ cutoutSide / cutoutSide;
      if (inside(u, t)) out[i] = v;
    }
    return out;
  }

  test('the subject keeps every pixel and the rest turns white', () async {
    final out = await platform.decodeFull(
      await cutOut(
        px,
        mask((u, v) => math.sqrt(_sq(u - .5) + _sq(v - .5)) < .3),
      ),
    );
    expect((out.width, out.height), (w, h));
    var changed = 0, left = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        final r = math.sqrt(_sq((x + .5) / w - .5) + _sq((y + .5) / h - .5));
        for (var c = 0; c < 3; c++) {
          if (r < .295 && out.rgba[i + c] != photo[i + c]) changed++;
          if (r > .305 && out.rgba[i + c] != 255) left++;
        }
      }
    }
    expect((changed, left), (0, 0));
  });

  test('without a clear subject it says so', () async {
    for (final m in [
      mask((_, _) => false),
      mask((_, _) => true, 0.3),
      mask((u, v) => u < 0.01 && v < 0.05),
    ]) {
      await expectLater(cutOut(px, m), throwsA(isA<ImageProblem>()));
    }
  });

  test('the small copy keeps colours and places', () {
    final half = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      half[i * 4] = i % w < w ~/ 2 ? 255 : 0;
      half[i * 4 + 3] = 255;
    }
    final small = cutoutInput(DecodedPixels(w, h, half));
    const n = cutoutSide;
    expect(small[n * 10 + 5], 0.5);
    expect(small[n * 10 + n - 5], -0.5);
    expect(small[n * n + n * 10 + 5], -0.5);
  });

  test('art on blank paper is recognised', () {
    final clear = DecodedPixels(w, h, Uint8List(w * h * 4));
    expect(hasBlankBackground(clear), isTrue);
    expect(hasBlankBackground(px), isFalse);
  });
}

double _sq(double v) => v * v;
