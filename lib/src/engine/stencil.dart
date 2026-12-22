import 'dart:math' as math;
import 'dart:typed_data';

import 'pdf_export.dart' show DecodedPixels;
import 'png_file.dart';
import 'png_split.dart';

/// Turns any picture into a stencil, with one gray pixel for each original one.
///
/// Every spot is compared with its surroundings. What is clearly darker, such
/// as an outline or a hair, becomes a line, and soft shading turns white. Only
/// the deepest shadows stay solid black.
///
/// Returns a PNG file.
Future<Uint8List> makeStencil(DecodedPixels px) async {
  final w = px.width, h = px.height;
  final longest = math.max(w, h);
  // Surroundings hold no fine detail, so a smaller copy is enough for them.
  final step = math.max(1, longest ~/ 1000);
  final small = _Plane.shrink(px, step);
  final (darkest, lightest) = small.range();
  final toFull = 255 / (lightest - darkest);
  for (var i = 0; i < small.values.length; i++) {
    small.values[i] = ((small.values[i] - darkest) * toFull)
        .clamp(0, 255)
        .toDouble();
  }
  final around = small.blurred((longest * 0.009 / step).round());
  final near = small.blurred((longest * 0.0015 / step).round());

  final packer = RowPacker();
  final line = Uint8List(w + 1)..[0] = 1;
  final rowAround = Float32List(w), rowNear = Float32List(w);
  final sinceBreak = Stopwatch()..start();
  for (var y = 0, at = 0; y < h; y++) {
    around.enlargedRow(y, step, rowAround);
    near.enlargedRow(y, step, rowNear);
    var before = 0;
    for (var x = 0; x < w; x++, at += 4) {
      var v = (_gray(px.rgba, at) - darkest) * toFull;
      v = v < 0 ? 0 : (v > 255 ? 255 : v);
      // The added amount keeps grain in dark places from turning into lines.
      final darker = 1 - (v + 14) / (rowAround[x] + 14);
      final paper = 1 - _ramp((darker - 0.03) / 0.57);
      final value = (255 * paper * _ramp((rowNear[x] - 6) / 18)).round();
      line[x + 1] = value - before;
      before = value;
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
    channels: 1,
    data: await packer.close(),
  );
}

double _ramp(double t) => t <= 0 ? 0 : (t >= 1 ? 1 : t * t * (3 - 2 * t));

/// Brightness of the pixel at [at] on white paper, from 0 to 255.
double _gray(Uint8List rgba, int at) {
  final a = rgba[at + 3];
  final v = rgba[at] * 0.299 + rgba[at + 1] * 0.587 + rgba[at + 2] * 0.114;
  return a == 255 ? v : v * a / 255 + 255 - a;
}

class _Plane {
  _Plane(this.width, this.height, this.values);

  /// Averages squares of [step] by [step] pixels.
  factory _Plane.shrink(DecodedPixels px, int step) {
    final w = (px.width / step).ceil(), h = (px.height / step).ceil();
    final values = Float32List(w * h);
    final counts = Uint32List(w * h);
    for (var y = 0, at = 0; y < px.height; y++) {
      final row = y ~/ step * w;
      for (var x = 0; x < px.width; x++, at += 4) {
        final i = row + x ~/ step;
        values[i] += _gray(px.rgba, at);
        counts[i]++;
      }
    }
    for (var i = 0; i < values.length; i++) {
      values[i] /= counts[i];
    }
    return _Plane(w, h, values);
  }

  final int width;
  final int height;
  final Float32List values;

  /// The darkest and lightest tones, without rare extremes. Pale or dim
  /// pictures get the full range this way.
  (double, double) range() {
    final counts = Uint32List(256);
    for (final v in values) {
      counts[v.round().clamp(0, 255)]++;
    }
    int tone(double share) {
      var left = share * values.length;
      for (var i = 0; i < 256; i++) {
        left -= counts[i];
        if (left <= 0) return i;
      }
      return 255;
    }

    final dark = tone(0.005), light = math.max(tone(0.99), 40);
    return (math.min(dark, light - 40).toDouble(), light.toDouble());
  }

  /// Averages over [radius] three times, which comes close to a smooth blur.
  _Plane blurred(int radius) {
    if (radius < 1) return this;
    var from = Float32List.fromList(values);
    var to = Float32List(values.length);
    for (var pass = 0; pass < 6; pass++) {
      final sideways = pass.isEven;
      final lines = sideways ? height : width;
      final length = sideways ? width : height;
      final next = sideways ? 1 : width;
      for (var l = 0; l < lines; l++) {
        final start = sideways ? l * width : l;
        double value(int i) => from[start + i.clamp(0, length - 1) * next];
        var sum = 0.0;
        for (var i = -radius; i <= radius; i++) {
          sum += value(i);
        }
        for (var i = 0; i < length; i++) {
          to[start + i * next] = sum / (2 * radius + 1);
          sum += value(i + radius + 1) - value(i - radius);
        }
      }
      (from, to) = (to, from);
    }
    return _Plane(width, height, from);
  }

  /// Row [y] of this plane made [step] times larger again, without blocks.
  void enlargedRow(int y, int step, Float32List out) {
    if (step == 1) {
      out.setRange(0, out.length, values, y * width);
      return;
    }
    final down = ((y + 0.5) / step - 0.5).clamp(0.0, height - 1.0);
    final top = down.floor(), bottom = math.min(top + 1, height - 1);
    final fy = down - top;
    for (var x = 0; x < out.length; x++) {
      final across = ((x + 0.5) / step - 0.5).clamp(0.0, width - 1.0);
      final left = across.floor(), right = math.min(left + 1, width - 1);
      final fx = across - left;
      final a = values[top * width + left], b = values[top * width + right];
      final c = values[bottom * width + left];
      final d = values[bottom * width + right];
      out[x] = (a + (b - a) * fx) * (1 - fy) + (c + (d - c) * fx) * fy;
    }
  }
}
