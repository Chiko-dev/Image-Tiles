import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/layout.dart';
import 'package:image_tiles/src/engine/paper.dart';
import 'package:image_tiles/src/engine/png_split.dart';
import 'package:image_tiles/src/engine/source_image.dart';
import 'package:image_tiles/src/ui/artwork.dart';

const layout = TileLayout(
  sheet: Sheet(),
  cols: 2,
  rows: 2,
  artW: 400,
  artH: 560,
  artLeft: 0,
  artTop: 7,
);

/// The raw stream of every image object in [pdf], in file order.
List<(String, Uint8List)> images(Uint8List pdf) {
  final text = latin1.decode(pdf);
  return [
    for (final m in RegExp(
      r'<<(/Type /XObject /Subtype /Image .*?) /Length (\d+)>>\nstream\n',
    ).allMatches(text))
      (m[1]!, Uint8List.sublistView(pdf, m.end, m.end + int.parse(m[2]!))),
  ];
}

Uint8List unfilter(List<int> data, int stride, int bpp) {
  final rows = data.length ~/ (stride + 1);
  final out = Uint8List(rows * stride);
  for (var y = 0; y < rows; y++) {
    for (var x = 0; x < stride; x++) {
      final at = y * stride + x;
      final a = x >= bpp ? out[at - bpp] : 0;
      final b = y > 0 ? out[at - stride] : 0;
      final c = x >= bpp && y > 0 ? out[at - stride - bpp] : 0;
      out[at] =
          data[y * (stride + 1) + 1 + x] +
          [0, a, b, (a + b) >> 1, paeth(a, b, c)][data[y * (stride + 1)]];
    }
  }
  return out;
}

void main() {
  Uint8List fixture(String name) =>
      File('test/fixtures/$name').readAsBytesSync();

  Future<Uint8List> export(String name) async {
    final art = await Artwork.open(fixture(name), name);
    final pdf = await art.exportPdf(layout);
    art.dispose();
    return pdf;
  }

  test('a JPEG goes into the PDF byte for byte, once', () async {
    final found = images(await export('sideways.jpg'));
    expect(found, hasLength(1));
    expect(
      found.single.$2,
      File('test/fixtures/sideways.jpg').readAsBytesSync(),
    );
  });

  test('a transparent PNG keeps every colour and alpha value', () async {
    final found = images(await export('noise_rgba.png'));
    expect(found, hasLength(2));
    final (_, alphaData) = found[0];
    final (colorDict, colorData) = found[1];
    expect(colorDict, contains('/SMask'));
    final color = unfilter(zlib.decode(colorData), 40 * 3, 3);
    final alpha = unfilter(zlib.decode(alphaData), 40, 1);

    final src = SourceImage.probe(fixture('noise_rgba.png'))! as PngSource;
    final packed = [for (final part in src.dataChunks) ...part];
    final original = unfilter(zlib.decode(packed), 40 * 4, 4);
    for (var i = 0; i < 40 * 48; i++) {
      expect([
        ...color.sublist(i * 3, i * 3 + 3),
        alpha[i],
      ], original.sublist(i * 4, i * 4 + 4));
    }
  });

  test('other formats are decoded at full size', () async {
    final found = images(await export('art.webp'));
    final rgb = zlib.decode(found.single.$2);
    expect(rgb, hasLength(30 * 60 * 3));
    expect(rgb.sublist(0, 3), [255, 0, 0]);
    expect(rgb.sublist(rgb.length - 3), [0, 0, 255]);
  });

  test('one page per sheet, in real paper size', () async {
    final text = latin1.decode(await export('noise_rgba.png'));
    expect('/Type /Page '.allMatches(text), hasLength(4));
    expect(
      '/MediaBox [0 0 595.27559 841.88976]'.allMatches(text),
      hasLength(4),
    );
  });

  test(
    'a photo stored sideways opens upright, on screen and in its size',
    () async {
      final art = await Artwork.open(fixture('sideways.jpg'), 'x');
      expect((art.pixelW, art.pixelH), (30, 60));
      expect((art.preview.width, art.preview.height), (30, 60));
      final px = (await art.preview.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      expect(px.getUint8(0), greaterThan(200), reason: 'red on top');
      expect(
        px.getUint8(px.lengthInBytes - 2),
        greaterThan(200),
        reason: 'blue below',
      );
      art.dispose();
    },
  );

  test('damaged and unknown files give a readable message', () async {
    final whole = fixture('noise_rgba.png');
    for (final bad in [
      Uint8List.sublistView(whole, 0, whole.length ~/ 2),
      Uint8List.fromList('8BPS this is not a picture'.codeUnits),
      Uint8List(0),
    ]) {
      await expectLater(Artwork.open(bad, 'bad'), throwsA(isA<ImageProblem>()));
    }
  });
}
