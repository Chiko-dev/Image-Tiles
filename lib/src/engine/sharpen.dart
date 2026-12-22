import 'dart:math' as math;
import 'dart:typed_data';

import 'layout.dart';

/// Detail that looks crisp when a print is held in the hand.
const sharpPpi = 300.0;

/// More than this from one original pixel adds file size but no visible gain.
const _maxFactor = 4.0;

/// Keeps the finished file within what a tablet can hold in memory.
const _maxPixels = 80e6;

/// How much larger the picture is redrawn for a print [artWmm] wide, or null
/// when it has enough pixels already.
double? sharpenFactor(int pixelW, int pixelH, double artWmm) {
  final wanted = artWmm / 25.4 * sharpPpi / pixelW;
  final room = math.sqrt(_maxPixels / (pixelW * pixelH));
  final factor = math.min(math.min(wanted, _maxFactor), room);
  return factor > 1.05 ? factor : null;
}

/// Redraws a picture with more pixels and firm edges.
///
/// Enlarging alone turns every edge into a soft ramp. This makes each ramp
/// steeper without moving its middle, so lines keep their width and place. A
/// result never leaves the range of the original pixels around it, so no halos
/// or new shades appear, and gentle shading is left as it is.
class Sharpener {
  /// [rgba] holds straight alpha. It is laid on white, as it will be on paper.
  Sharpener(
    Uint8List rgba,
    this.srcW,
    this.srcH, {
    required double factor,
    required this.strength,
  }) : width = math.max(1, (srcW * factor).round()),
       height = math.max(1, (srcH * factor).round()),
       channels = _isGray(rgba) ? 1 : 3,
       _rgba = rgba {
    _gain = 1.2 * factor;
    _x = _Taps(srcW, width);
    _y = _Taps(srcH, height);
    _source = List.generate(3, (_) => Float32List(srcW * channels));
  }

  final Uint8List _rgba;
  final int srcW;
  final int srcH;
  final int width;
  final int height;

  /// 1 when the art has no colour, else 3.
  final int channels;

  /// 0 to 1.
  final double strength;

  late final double _gain;
  late final _Taps _x;
  late final _Taps _y;

  // Original rows, already stretched sideways: their smooth version and the
  // darkest and lightest values nearby.
  final _rows = <int, (Float32List, Float32List, Float32List)>{};
  late final List<Float32List> _source;
  final _sourceRow = [-1, -1, -1];

  static bool _isGray(Uint8List p) {
    for (var i = 0; i < p.length; i += 4) {
      if (p[i + 3] != 0 && (p[i] != p[i + 1] || p[i] != p[i + 2])) return false;
    }
    return true;
  }

  /// One original row on white. Three are kept: the row and its neighbours.
  Float32List _sourceAt(int row) {
    final y = row.clamp(0, srcH - 1);
    final slot = y % 3;
    final out = _source[slot];
    if (_sourceRow[slot] == y) return out;
    _sourceRow[slot] = y;
    var from = y * srcW * 4;
    var to = 0;
    for (var x = 0; x < srcW; x++, from += 4) {
      final a = _rgba[from + 3];
      final paper = 255.0 - a;
      for (var c = 0; c < channels; c++) {
        out[to++] = a == 255
            ? _rgba[from + c].toDouble()
            : _rgba[from + c] * a / 255 + paper;
      }
    }
    return out;
  }

  // Browsers skip the index checks in the two busiest loops: every index comes
  // from _Taps, which stays inside the picture.
  @pragma('dart2js:index-bounds:trust')
  (Float32List, Float32List, Float32List) _stretched(int y) {
    final known = _rows[y];
    if (known != null) return known;
    final above = _sourceAt(y - 1),
        row = _sourceAt(y),
        below = _sourceAt(y + 1);
    final n = channels;
    final low = Float32List(srcW * n), high = Float32List(srcW * n);
    // Darkest and lightest of the three rows first, then of three columns.
    final lows = Float32List(srcW * n), highs = Float32List(srcW * n);
    for (var i = 0; i < lows.length; i++) {
      final a = above[i], b = row[i], c = below[i];
      var lo = a < b ? a : b;
      var hi = a < b ? b : a;
      if (c < lo) lo = c;
      if (c > hi) hi = c;
      lows[i] = lo;
      highs[i] = hi;
    }
    for (var i = 0; i < low.length; i++) {
      final l = i >= n ? i - n : i;
      final r = i + n < low.length ? i + n : i;
      var lo = lows[i], hi = highs[i];
      if (lows[l] < lo) lo = lows[l];
      if (lows[r] < lo) lo = lows[r];
      if (highs[l] > hi) hi = highs[l];
      if (highs[r] > hi) hi = highs[r];
      low[i] = lo;
      high[i] = hi;
    }

    final smooth = Float32List(width * n);
    final outLow = Float32List(width * n), outHigh = Float32List(width * n);
    final at = _x.at, w = _x.weights;
    for (var x = 0, o = 0; x < width; x++) {
      final k = x * 4;
      final i0 = at[k] * n, i1 = at[k + 1] * n;
      final i2 = at[k + 2] * n, i3 = at[k + 3] * n;
      final w0 = w[k], w1 = w[k + 1], w2 = w[k + 2], w3 = w[k + 3];
      final f = _x.fraction[x];
      for (var c = 0; c < n; c++, o++) {
        final lo1 = low[i1 + c], lo2 = low[i2 + c];
        final hi1 = high[i1 + c], hi2 = high[i2 + c];
        // Most of a drawing is empty paper, which needs no work.
        if (lo1 == hi1 && lo2 == hi2 && lo1 == lo2) {
          smooth[o] = outLow[o] = outHigh[o] = lo1;
          continue;
        }
        smooth[o] =
            row[i0 + c] * w0 +
            row[i1 + c] * w1 +
            row[i2 + c] * w2 +
            row[i3 + c] * w3;
        outLow[o] = lo1 + (lo2 - lo1) * f;
        outHigh[o] = hi1 + (hi2 - hi1) * f;
      }
    }
    _rows.removeWhere((k, _) => k < y - 4);
    return _rows[y] = (smooth, outLow, outHigh);
  }

  /// Writes row [y] into [out] at [offset]. Call with rising [y].
  @pragma('dart2js:index-bounds:trust')
  void writeRow(int y, Uint8List out, int offset) {
    final k = y * 4;
    final at = _y.at, w = _y.weights;
    final a = _stretched(at[k]).$1;
    final (b, lowB, highB) = _stretched(at[k + 1]);
    final (c, lowC, highC) = _stretched(at[k + 2]);
    final d = _stretched(at[k + 3]).$1;
    final w0 = w[k], w1 = w[k + 1], w2 = w[k + 2], w3 = w[k + 3];
    final f = _y.fraction[y];
    var flat = -1.0;
    var flatByte = 0;
    final extra = (_gain - 1) * strength;
    for (var i = 0; i < a.length; i++) {
      final lo1 = lowB[i], lo2 = lowC[i], hi1 = highB[i], hi2 = highC[i];
      if (lo1 == hi1 && lo2 == hi2 && lo1 == lo2) {
        if (lo1 != flat) {
          flat = lo1;
          flatByte = (lo1 + 0.5).toInt();
        }
        out[offset + i] = flatByte;
        continue;
      }
      final low = lo1 + (lo2 - lo1) * f;
      final high = hi1 + (hi2 - hi1) * f;
      var v = a[i] * w0 + b[i] * w1 + c[i] * w2 + d[i] * w3;
      v = _firm(v, low, high, extra);
      out[offset + i] = (v + 0.5).toInt();
    }
  }
}

/// Moves [v] away from the middle of its surroundings, which run from [low] to
/// [high].
@pragma('vm:prefer-inline')
@pragma('dart2js:prefer-inline')
double _firm(double v, double low, double high, double extra) {
  // Shading differs little between neighbours and stays untouched. Lines
  // differ a lot and get the full effect.
  var edge = (high - low - 16) / 64;
  if (edge > 0) {
    if (edge > 1) edge = 1;
    final middle = (low + high) / 2;
    v = middle + (v - middle) * (1 + extra * edge);
  }
  if (v < low) return low;
  return v > high ? high : v;
}

/// Redraws a picture turned by any angle, on white paper.
///
/// A turned picture cannot keep its pixels, because they no longer line up
/// with the new ones. So it is drawn with [factor] times as many, which keeps
/// its detail, and with the same edge treatment as [Sharpener].
class Turner {
  Turner(
    Uint8List rgba,
    this.srcW,
    this.srcH, {
    required double angle,
    required this.factor,
    required double strength,
  }) : channels = Sharpener._isGray(rgba) ? 1 : 3,
       _extra = (1.2 * factor - 1).clamp(0, 9) * strength {
    final (c, s) = turn(angle);
    _cos = c;
    _sin = s;
    final (w, h) = turnedSize(srcW * factor, srcH * factor, angle);
    width = math.max(1, w.round());
    height = math.max(1, h.round());
    _planeW = srcW + 2 * _rim;
    _planeH = srcH + 2 * _rim;
    _lay(rgba);
  }

  final int srcW;
  final int srcH;
  final double factor;
  final int channels;
  late final int width;
  late final int height;

  final double _extra;
  late final double _cos, _sin;

  /// White paper kept around the original, so that no sample falls outside.
  static const _rim = 3;
  late final int _planeW, _planeH;
  late final Uint8List _plane, _low, _high;
  final _wx = Float64List(4), _wy = Float64List(4);

  void _lay(Uint8List rgba) {
    final n = channels, stride = _planeW * n;
    final plane = Uint8List(stride * _planeH)
      ..fillRange(0, stride * _planeH, 255);
    for (var y = 0, i = 0; y < srcH; y++) {
      var o = (y + _rim) * stride + _rim * n;
      for (var x = 0; x < srcW; x++, i += 4) {
        final a = rgba[i + 3];
        for (var c = 0; c < n; c++) {
          plane[o++] = a == 255
              ? rgba[i + c]
              : (rgba[i + c] * a + 255 * (255 - a) + 127) ~/ 255;
        }
      }
    }
    // Darkest and lightest within one pixel, first sideways, then up and down.
    Uint8List spread(bool lightest) {
      Uint8List pass(Uint8List from, int step) {
        final to = Uint8List.fromList(from);
        for (var i = step; i < from.length - step; i++) {
          var v = from[i];
          final a = from[i - step], b = from[i + step];
          if (lightest ? a > v : a < v) v = a;
          if (lightest ? b > v : b < v) v = b;
          to[i] = v;
        }
        return to;
      }

      return pass(pass(plane, n), stride);
    }

    _plane = plane;
    _low = spread(false);
    _high = spread(true);
  }

  static void _weights(double t, Float64List w) {
    final t2 = t * t, t3 = t2 * t;
    w[0] = (-t3 + 2 * t2 - t) / 2;
    w[1] = (3 * t3 - 5 * t2 + 2) / 2;
    w[2] = (-3 * t3 + 4 * t2 + t) / 2;
    w[3] = (t3 - t2) / 2;
  }

  void writeRow(int y, Uint8List out) {
    final n = channels, stride = _planeW * n;
    final plane = _plane, lows = _low, highs = _high;
    final wx = _wx, wy = _wy;
    final stepX = _cos / factor, stepY = -_sin / factor;
    final fromX = (0.5 - width / 2) / factor;
    final fromY = (y + 0.5 - height / 2) / factor;
    final startX = fromX * _cos + fromY * _sin + srcW / 2 - 0.5 + _rim;
    final startY = -fromX * _sin + fromY * _cos + srcH / 2 - 0.5 + _rim;
    for (var x = 0, o = 0; x < width; x++) {
      final px = startX + x * stepX, py = startY + x * stepY;
      if (px < 1 || py < 1 || px >= _planeW - 2 || py >= _planeH - 2) {
        for (var c = 0; c < n; c++) {
          out[o++] = 255;
        }
        continue;
      }
      final ix = px.toInt(), iy = py.toInt();
      final fx = px - ix, fy = py - iy;
      var ready = false;
      for (var c = 0; c < n; c++) {
        final i = iy * stride + ix * n + c;
        final l0 = lows[i], l1 = lows[i + n];
        final l2 = lows[i + stride], l3 = lows[i + stride + n];
        final h0 = highs[i], h1 = highs[i + n];
        final h2 = highs[i + stride], h3 = highs[i + stride + n];
        // Most of a drawing is empty paper, which needs no work.
        if (l0 == h0 &&
            l0 == h3 &&
            l0 == l3 &&
            l0 == h1 &&
            l0 == h2 &&
            l0 == l1 &&
            l0 == l2) {
          out[o++] = l0;
          continue;
        }
        if (!ready) {
          _weights(fx, wx);
          _weights(fy, wy);
          ready = true;
        }
        var v = 0.0;
        for (var r = 0; r < 4; r++) {
          final at = i + (r - 1) * stride;
          v +=
              wy[r] *
              (plane[at - n] * wx[0] +
                  plane[at] * wx[1] +
                  plane[at + n] * wx[2] +
                  plane[at + 2 * n] * wx[3]);
        }
        final low =
            (l0 + (l1 - l0) * fx) * (1 - fy) + (l2 + (l3 - l2) * fx) * fy;
        final high =
            (h0 + (h1 - h0) * fx) * (1 - fy) + (h2 + (h3 - h2) * fx) * fy;
        out[o++] = (_firm(v, low, high, _extra) + 0.5).toInt();
      }
    }
  }
}

/// Which four original pixels each new pixel is mixed from (Catmull-Rom).
class _Taps {
  _Taps(int from, int to)
    : at = Int32List(to * 4),
      weights = Float32List(to * 4),
      fraction = Float32List(to) {
    for (var i = 0; i < to; i++) {
      final pos = (i + 0.5) * from / to - 0.5;
      final base = pos.floor();
      final t = pos - base;
      fraction[i] = t;
      for (var k = 0; k < 4; k++) {
        at[i * 4 + k] = (base - 1 + k).clamp(0, from - 1);
      }
      final t2 = t * t, t3 = t2 * t;
      weights[i * 4] = (-t3 + 2 * t2 - t) / 2;
      weights[i * 4 + 1] = (3 * t3 - 5 * t2 + 2) / 2;
      weights[i * 4 + 2] = (-3 * t3 + 4 * t2 + t) / 2;
      weights[i * 4 + 3] = (t3 - t2) / 2;
    }
  }

  final Int32List at;
  final Float32List weights;
  final Float32List fraction;
}
