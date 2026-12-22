import 'dart:math' as math;
import 'dart:typed_data';

import 'pdf_export.dart' show DecodedPixels;

/// Rises smoothly from 0 to 1.
@pragma('dart2js:prefer-inline')
double ramp(double t) => t <= 0 ? 0 : (t >= 1 ? 1 : t * t * (3 - 2 * t));

/// Brightness of the pixel at [at] on white paper, from 0 to 255.
@pragma('dart2js:prefer-inline')
double grayAt(Uint8List rgba, int at) {
  final a = rgba[at + 3];
  final v = rgba[at] * 0.299 + rgba[at + 1] * 0.587 + rgba[at + 2] * 0.114;
  return a == 255 ? v : v * a / 255 + 255 - a;
}

/// A gray picture with fine steps, for calculations.
class Plane {
  Plane(this.width, this.height, this.values);

  /// Averages squares of [step] by [step] pixels.
  factory Plane.shrink(DecodedPixels px, int step) {
    final w = (px.width / step).ceil(), h = (px.height / step).ceil();
    final values = Float32List(w * h);
    final counts = Uint32List(w * h);
    for (var y = 0, at = 0; y < px.height; y++) {
      final row = y ~/ step * w;
      for (var x = 0; x < px.width; x++, at += 4) {
        final i = row + x ~/ step;
        values[i] += grayAt(px.rgba, at);
        counts[i]++;
      }
    }
    for (var i = 0; i < values.length; i++) {
      values[i] /= counts[i];
    }
    return Plane(w, h, values);
  }

  /// A copy of [px] of any size. Each new pixel is a weighted average of all the
  /// original ones it covers.
  @pragma('dart2js:index-bounds:trust')
  factory Plane.resized(DecodedPixels px, int w, int h) {
    final across = _Mix(px.width, w), down = _Mix(px.height, h);
    final values = Float32List(w * h);
    final row = Float32List(px.width), narrow = Float32List(w);
    var first = 0;
    for (var y = 0, at = 0; y < px.height; y++) {
      for (var x = 0; x < px.width; x++, at += 4) {
        row[x] = grayAt(px.rgba, at);
      }
      for (var x = 0; x < w; x++) {
        final from = across.first[x], weights = across.weights[x];
        var sum = 0.0;
        for (var i = 0; i < weights.length; i++) {
          sum += row[from + i] * weights[i];
        }
        narrow[x] = sum;
      }
      while (first < h && down.first[first] + down.weights[first].length <= y) {
        first++;
      }
      for (var o = first; o < h && down.first[o] <= y; o++) {
        final weight = down.weights[o][y - down.first[o]];
        for (var x = 0; x < w; x++) {
          values[o * w + x] += narrow[x] * weight;
        }
      }
    }
    return Plane(w, h, values);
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
  @pragma('dart2js:index-bounds:trust')
  Plane blurred(int radius) {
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
        final last = start + (length - 1) * next;
        // Beyond its ends a line goes on with its first or last value.
        final before = from[start], after = from[last];
        var sum = before * (radius + 1);
        for (var i = 1; i <= radius; i++) {
          sum += i < length ? from[start + i * next] : after;
        }
        final share = 1 / (2 * radius + 1);
        final ahead = (radius + 1) * next, behind = radius * next;
        for (var at = start; at <= last; at += next) {
          to[at] = sum * share;
          final enters = at + ahead, leaves = at - behind;
          sum +=
              (enters <= last ? from[enters] : after) -
              (leaves >= start ? from[leaves] : before);
        }
      }
      (from, to) = (to, from);
    }
    return Plane(width, height, from);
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

/// Which original pixels each new one is made of, and how much of each.
class _Mix {
  _Mix(int from, int to) {
    final scale = from / to;
    final reach = math.max(1.0, scale);
    for (var i = 0; i < to; i++) {
      final center = (i + 0.5) * scale - 0.5;
      final start = math.max(0, (center - reach).floor() + 1);
      final end = math.min(from - 1, (center + reach).ceil() - 1);
      final w = Float32List(end - start + 1);
      var sum = 0.0;
      for (var k = start; k <= end; k++) {
        sum += w[k - start] = 1 - (k - center).abs() / reach;
      }
      for (var k = 0; k < w.length; k++) {
        w[k] /= sum;
      }
      first.add(start);
      weights.add(w);
    }
  }

  final first = <int>[];
  final weights = <Float32List>[];
}

/// Lets a browser draw its progress ring now and then during long work.
class Breather {
  final _since = Stopwatch()..start();

  bool get due => _since.elapsedMilliseconds > 250;

  Future<void> rest() async {
    await Future<void>.delayed(Duration.zero);
    _since.reset();
  }
}
