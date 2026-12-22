import 'dart:math' as math;
import 'dart:typed_data';

import 'pdf_export.dart' show DecodedPixels;
import 'png_file.dart';
import 'png_split.dart';
import 'source_image.dart';

/// Width and height of the picture that the subject is searched in.
const cutoutSide = 896;

/// Whether the rim of [px] is plain white or see-through, so that there is no
/// background to take away.
bool hasBlankBackground(DecodedPixels px) {
  final w = px.width, h = px.height;
  var blank = 0;
  bool light(int x, int y) {
    final i = (y * w + x) * 4, a = px.rgba[i + 3];
    for (var c = 0; c < 3; c++) {
      if (px.rgba[i + c] * a + 255 * (255 - a) < 250 * 255) return false;
    }
    return true;
  }

  for (var x = 0; x < w; x++) {
    if (light(x, 0)) blank++;
    if (light(x, h - 1)) blank++;
  }
  for (var y = 0; y < h; y++) {
    if (light(0, y)) blank++;
    if (light(w - 1, y)) blank++;
  }
  return blank > 0.97 * 2 * (w + h);
}

/// A small square copy of [px], one colour after the other, from -0.5 to 0.5.
Float32List cutoutInput(DecodedPixels px) {
  const n = cutoutSide;
  final w = px.width, h = px.height;
  final out = Float32List(3 * n * n);
  for (var y = 0; y < n; y++) {
    final top = y * h ~/ n, bottom = math.max(top + 1, (y + 1) * h ~/ n);
    for (var x = 0; x < n; x++) {
      final left = x * w ~/ n, right = math.max(left + 1, (x + 1) * w ~/ n);
      var r = 0, g = 0, b = 0;
      for (var v = top; v < bottom; v++) {
        for (var i = (v * w + left) * 4; i < (v * w + right) * 4; i += 4) {
          final a = px.rgba[i + 3], white = 255 * (255 - a);
          r += px.rgba[i] * a + white;
          g += px.rgba[i + 1] * a + white;
          b += px.rgba[i + 2] * a + white;
        }
      }
      final all = (bottom - top) * (right - left) * 255 * 255;
      final at = y * n + x;
      out[at] = r / all - 0.5;
      out[n * n + at] = g / all - 0.5;
      out[2 * n * n + at] = b / all - 0.5;
    }
  }
  return out;
}

/// Lays the subject of [px] on white paper. Returns a PNG file.
///
/// [mask] says how sure it is that each spot belongs to the subject, from 0 to
/// 1, for the picture from [cutoutInput]. Inside the subject every pixel stays
/// exactly as it is. Only the edge blends into white.
Future<Uint8List> cutOut(DecodedPixels px, Float32List mask) async {
  const n = cutoutSide;
  var sure = 0, maybe = 0;
  for (final v in mask) {
    if (v > 0.5) sure++;
    if (v > 0.05) maybe++;
  }
  if (sure < mask.length * 0.002 || sure < maybe * 0.35) {
    throw const ImageProblem(
      'No clear subject was found, so the background stays. It works best when '
      'the whole subject is in the picture.',
    );
  }

  final w = px.width, h = px.height;
  final packer = RowPacker();
  final line = Uint8List(w * 3 + 1)..[0] = 1;
  final sinceBreak = Stopwatch()..start();
  for (var y = 0, at = 0; y < h; y++) {
    final v = ((y + 0.5) * n / h - 0.5).clamp(0.0, n - 1.0);
    final y0 = v.floor(), y1 = math.min(n - 1, y0 + 1);
    final fy = v - y0;
    var r0 = 0, g0 = 0, b0 = 0;
    for (var x = 0, o = 1; x < w; x++, at += 4) {
      final u = ((x + 0.5) * n / w - 0.5).clamp(0.0, n - 1.0);
      final x0 = u.floor(), x1 = math.min(n - 1, x0 + 1);
      final fx = u - x0;
      final upper = mask[y0 * n + x0] * (1 - fx) + mask[y0 * n + x1] * fx;
      final lower = mask[y1 * n + x0] * (1 - fx) + mask[y1 * n + x1] * fx;
      final m = upper * (1 - fy) + lower * fy;
      // Nearly certain is certain, on both sides.
      final part = ((m - 0.1) / 0.8).clamp(0.0, 1.0);
      final cover = part * px.rgba[at + 3] / 255;
      int blend(int c) =>
          cover == 1 ? c : (c * cover + 255 * (1 - cover)).round();
      final r = blend(px.rgba[at]);
      final g = blend(px.rgba[at + 1]);
      final b = blend(px.rgba[at + 2]);
      // PNG's "Sub" filter: each byte is the step from the pixel before it.
      line[o++] = r - r0;
      line[o++] = g - g0;
      line[o++] = b - b0;
      (r0, g0, b0) = (r, g, b);
    }
    await packer.add(line);
    // Lets a browser draw its progress ring now and then.
    if (sinceBreak.elapsedMilliseconds > 250) {
      await Future<void>.delayed(Duration.zero);
      sinceBreak.reset();
    }
  }
  return pngFile(
    width: w,
    height: h,
    depth: 8,
    channels: 3,
    data: await packer.close(),
  );
}
