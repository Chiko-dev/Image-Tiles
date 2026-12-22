import 'dart:math' as math;
import 'dart:typed_data';

import 'pdf_export.dart' show DecodedPixels;
import 'plane.dart';
import 'png_file.dart';
import 'png_split.dart';

/// Pixels along the longest side while looking for lines. All distances below
/// are measured in these, so every picture gets the same amount of detail.
const _workSide = 1600;

/// Small pictures are drawn larger, because lines can be crisp at any size.
const _drawnSide = 3000;

/// Limits of the shadows, from light to dark, with the lengths of the dashes
/// and gaps along them. Darker shadows get closer dashes.
const _shadows = [
  (165, 10, 12),
  (130, 9, 8),
  (95, 8, 6),
  (65, 6, 4),
  (38, 5, 3),
];

/// Redraws a picture as black outlines on white, without any fills. Dashed
/// lines follow the edges of its shadows. Returns a PNG file.
///
/// Lines are found where the picture is darker than right beside it, and are
/// then followed along their own direction, which joins broken pieces and skips
/// grain.
Future<Uint8List> drawLines(DecodedPixels px) async {
  final longest = math.max(px.width, px.height);
  final scale = _workSide / longest;
  final w = math.max(2, (px.width * scale).round());
  final h = math.max(2, (px.height * scale).round());
  final breather = Breather();

  final picture = Plane.resized(px, w, h);
  final (darkest, lightest) = picture.range();
  final tones = picture.values;
  for (var i = 0; i < tones.length; i++) {
    final v = ((tones[i] - darkest) / (lightest - darkest)).clamp(0.0, 1.0);
    // Opens up the shadows, where outlines are as important as elsewhere.
    tones[i] = 255 * math.pow(v, 0.6).toDouble();
  }
  await breather.rest();

  final calm = picture.blurred(1);
  final (acrossX, acrossY) = _directions(calm);
  await breather.rest();
  final strength = await _follow(calm, acrossX, acrossY, breather);
  await breather.rest();

  // A line is where the strength peaks. Its width depends on the peak, not on
  // how soft the edge is, so blurred edges get no thick bands.
  final peak = _highest(strength, 3).blurred(1).values;
  final ink = Uint8List(w * h);
  for (var i = 0; i < ink.length; i++) {
    if (strength.values[i] > math.max(1.0, peak[i] * 0.5)) ink[i] = 1;
  }
  _dropSpecks(ink, w, h, 60);
  final inked = Plane(w, h, Float32List.fromList([...ink.map((v) => v * 1.0)]));
  final edge = inked.blurred(1).values;
  final height = Float32List(w * h);
  for (var i = 0; i < height.length; i++) {
    height[i] = edge[i] > 0.04
        ? ((strength.values[i] - math.max(1.0, peak[i] * 0.5)) /
                  math.max(0.5, peak[i] * 0.25))
              .clamp(-2.0, 2.0)
        : -2;
  }
  await breather.rest();

  final larger = math.max(1, (_drawnSide / longest).ceil());
  final outW = px.width * larger, outH = px.height * larger;
  final canvas = _Canvas(outW, outH);
  final near = inked.blurred(3).values;
  final soft = picture.blurred(8);
  for (final (tone, dash, gap) in _shadows) {
    for (final line in _outlinesAt(soft, tone.toDouble())) {
      _dashes(line, dash, gap, near, w, canvas, outW / w);
    }
    if (breather.due) await breather.rest();
  }

  final packer = RowPacker();
  final out = Uint8List(outW + 1)..[0] = 1;
  final enlarger = _Enlarger(height, w, h, outW, outH);
  final row = Float32List(outW);
  for (var y = 0; y < outH; y++) {
    enlarger.row(y, row);
    var before = 0;
    for (var x = 0; x < outW; x++) {
      final line = 255 - (255 * ramp((row[x] + 0.35) / 0.7)).round();
      final value = math.min(line, 255 - canvas.ink[y * outW + x]);
      out[x + 1] = value - before;
      before = value;
    }
    await packer.add(out);
    if (breather.due) await breather.rest();
  }
  return pngFile(
    width: outW,
    height: outH,
    depth: 8,
    channels: 1,
    data: await packer.close(),
  );
}

/// For every pixel, the direction across the lines around it.
// Every index is kept inside the picture, so browsers can skip checking it.
@pragma('dart2js:index-bounds:trust')
(Float32List, Float32List) _directions(Plane p) {
  final w = p.width, h = p.height, v = p.values;
  final xx = Plane(w, h, Float32List(w * h));
  final xy = Plane(w, h, Float32List(w * h));
  final yy = Plane(w, h, Float32List(w * h));
  for (var y = 0; y < h; y++) {
    final up = math.max(0, y - 1) * w, here = y * w;
    final down = math.min(h - 1, y + 1) * w;
    for (var x = 0; x < w; x++) {
      final l = math.max(0, x - 1), r = math.min(w - 1, x + 1);
      final gx =
          v[up + r] +
          2 * v[here + r] +
          v[down + r] -
          v[up + l] -
          2 * v[here + l] -
          v[down + l];
      final gy =
          v[down + l] +
          2 * v[down + x] +
          v[down + r] -
          v[up + l] -
          2 * v[up + x] -
          v[up + r];
      xx.values[here + x] = gx * gx;
      xy.values[here + x] = gx * gy;
      yy.values[here + x] = gy * gy;
    }
  }
  final a = xx.blurred(2).values, b = xy.blurred(2).values;
  final c = yy.blurred(2).values;
  final outX = Float32List(w * h), outY = Float32List(w * h);
  for (var i = 0; i < outX.length; i++) {
    final angle = math.atan2(2 * b[i], a[i] - c[i]) / 2;
    outX[i] = math.cos(angle);
    outY[i] = math.sin(angle);
  }
  return (outX, outY);
}

/// How much darker each spot is than what lies across the line it is on,
/// averaged along that line.
Future<Plane> _follow(
  Plane p,
  Float32List acrossX,
  Float32List acrossY,
  Breather breather,
) async {
  final w = p.width, h = p.height, v = p.values;
  double bell(num at, double width) => math.exp(-at * at / (2 * width * width));

  const reach = 5;
  final narrow = [for (var t = -reach; t <= reach; t++) bell(t, 1)];
  final wide = [for (var t = -reach; t <= reach; t++) bell(t, 1.6)];
  final narrowSum = narrow.reduce((a, b) => a + b);
  final wideSum = wide.reduce((a, b) => a + b);
  final weights = Float64List.fromList([
    for (var i = 0; i < narrow.length; i++)
      wide[i] / wideSum - narrow[i] / narrowSum,
  ]);
  final across = Float32List(w * h);
  // Each row is a function of its own, because browsers run those much faster
  // than loops that can pause.
  for (var y = 0; y < h; y++) {
    _compareAcross(v, acrossX, acrossY, weights, w, h, y, across);
    if (breather.due) await breather.rest();
  }

  final fade = Float64List.fromList([for (var i = 0; i <= 16; i++) bell(i, 8)]);
  final out = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    _averageAlong(across, acrossX, acrossY, fade, w, h, y, out);
    if (breather.due) await breather.rest();
  }
  return Plane(w, h, out);
}

/// Fills row [y] of [out] with how much darker each spot is than its sides.
// Every index is kept inside the picture, so browsers can skip checking it.
@pragma('dart2js:index-bounds:trust')
@pragma('dart2js:never-inline')
void _compareAcross(
  Float32List v,
  Float32List acrossX,
  Float32List acrossY,
  Float64List weights,
  int w,
  int h,
  int y,
  Float32List out,
) {
  final reach = weights.length ~/ 2;
  final right = w - 1.0, bottom = h - 1.0;
  for (var x = 0, i = y * w; x < w; x++, i++) {
    final stepX = acrossX[i], stepY = acrossY[i];
    var px = x - stepX * reach, py = y - stepY * reach;
    var sum = 0.0;
    for (var t = 0; t < weights.length; t++, px += stepX, py += stepY) {
      final ax = px < 0 ? 0.0 : (px > right ? right : px);
      final ay = py < 0 ? 0.0 : (py > bottom ? bottom : py);
      var ix = ax.toInt(), iy = ay.toInt();
      if (ix > w - 2) ix = w - 2;
      if (iy > h - 2) iy = h - 2;
      final fx = ax - ix, fy = ay - iy;
      final at = iy * w + ix;
      final upper = v[at] + (v[at + 1] - v[at]) * fx;
      final lower = v[at + w] + (v[at + w + 1] - v[at + w]) * fx;
      sum += weights[t] * (upper + (lower - upper) * fy);
    }
    out[i] = sum;
  }
}

/// Fills row [y] of [out] with averages of [from] along the lines.
@pragma('dart2js:index-bounds:trust')
@pragma('dart2js:never-inline')
void _averageAlong(
  Float32List from,
  Float32List acrossX,
  Float32List acrossY,
  Float64List fade,
  int w,
  int h,
  int y,
  Float32List out,
) {
  var total = fade[0];
  for (var k = 1; k < fade.length; k++) {
    total += 2 * fade[k];
  }
  final right = w - 1.0, bottom = h - 1.0;
  for (var x = 0, i = y * w; x < w; x++, i++) {
    var sum = from[i];
    for (var way = -1.0; way <= 1; way += 2) {
      var px = x + 0.5, py = y + 0.5;
      var stepX = -acrossY[i] * way, stepY = acrossX[i] * way;
      for (var k = 1; k < fade.length; k++) {
        px += stepX;
        py += stepY;
        final ax = px < 0 ? 0.0 : (px > right ? right : px);
        final ay = py < 0 ? 0.0 : (py > bottom ? bottom : py);
        final at = ay.toInt() * w + ax.toInt();
        sum += fade[k] * from[at];
        final nextX = -acrossY[at], nextY = acrossX[at];
        // The direction has no front or back, so keep going the same way.
        final same = nextX * stepX + nextY * stepY >= 0;
        stepX = same ? nextX : -nextX;
        stepY = same ? nextY : -nextY;
      }
    }
    out[i] = sum / total;
  }
}

/// The highest value within [radius] of each pixel.
// Every index is kept inside the picture, so browsers can skip checking it.
@pragma('dart2js:index-bounds:trust')
Plane _highest(Plane p, int radius) {
  Float32List pass(
    Float32List from,
    int lines,
    int length,
    int line,
    int next,
  ) {
    final to = Float32List(from.length);
    for (var l = 0; l < lines; l++) {
      for (var i = 0; i < length; i++) {
        final start = math.max(0, i - radius);
        final end = math.min(length - 1, i + radius);
        var best = from[l * line + start * next];
        for (var k = start + 1; k <= end; k++) {
          final v = from[l * line + k * next];
          if (v > best) best = v;
        }
        to[l * line + i * next] = best;
      }
    }
    return to;
  }

  final w = p.width, h = p.height;
  return Plane(w, h, pass(pass(p.values, h, w, w, 1), w, h, 1, w));
}

/// Clears groups of touching pixels smaller than [least].
void _dropSpecks(Uint8List ink, int w, int h, int least) {
  final stack = Int32List(ink.length);
  for (var start = 0; start < ink.length; start++) {
    if (ink[start] != 1) continue;
    var count = 1;
    stack[0] = start;
    ink[start] = 2;
    // Pixels stay in the list, so it also says what to clear.
    for (var i = 0; i < count; i++) {
      final x = stack[i] % w, y = stack[i] ~/ w;
      for (var v = math.max(0, y - 1); v <= math.min(h - 1, y + 1); v++) {
        for (var u = math.max(0, x - 1); u <= math.min(w - 1, x + 1); u++) {
          final at = v * w + u;
          if (ink[at] != 1) continue;
          ink[at] = 2;
          stack[count++] = at;
        }
      }
    }
    if (count >= least) continue;
    for (var i = 0; i < count; i++) {
      ink[stack[i]] = 0;
    }
  }
  for (var i = 0; i < ink.length; i++) {
    if (ink[i] == 2) ink[i] = 1;
  }
}

/// The lines along which [p] has exactly the value [level], as lists of points.
List<List<(double, double)>> _outlinesAt(Plane p, double level) {
  final w = p.width, h = p.height, v = p.values;
  // Each step between two neighbours that passes the level is a point: number
  // 2i lies right of pixel i, and 2i + 1 below it. Every point joins at most
  // two others.
  final one = Int32List(2 * w * h)..fillRange(0, 2 * w * h, -1);
  final two = Int32List(2 * w * h)..fillRange(0, 2 * w * h, -1);
  final points = <int>[];
  void join(int a, int b) {
    for (final (from, to) in [(a, b), (b, a)]) {
      if (one[from] < 0) {
        one[from] = to;
        points.add(from);
      } else {
        two[from] = to;
      }
    }
  }

  for (var y = 0; y < h - 1; y++) {
    for (var x = 0; x < w - 1; x++) {
      final i = y * w + x;
      final a = v[i] < level, b = v[i + 1] < level;
      final d = v[i + w] < level, c = v[i + w + 1] < level;
      if (a == b && b == c && c == d) continue;
      final top = 2 * i, left = 2 * i + 1;
      final bottom = 2 * (i + w), right = 2 * (i + 1) + 1;
      if (a == c && b == d) {
        join(left, a ? top : bottom);
        join(right, a ? bottom : top);
        continue;
      }
      final cut = [
        if (a != b) top,
        if (b != c) right,
        if (c != d) bottom,
        if (d != a) left,
      ];
      join(cut[0], cut[1]);
    }
  }

  (double, double) place(int point) {
    final i = point ~/ 2;
    final x = (i % w).toDouble(), y = (i ~/ w).toDouble();
    final to = v[point.isEven ? i + 1 : i + w];
    final t = (level - v[i]) / (to - v[i]);
    return point.isEven ? (x + t, y) : (x, y + t);
  }

  final lines = <List<(double, double)>>[];
  final used = Uint8List(2 * w * h);
  void trace(int from) {
    if (used[from] == 1) return;
    final line = <(double, double)>[];
    var at = from;
    while (at >= 0) {
      used[at] = 1;
      line.add(place(at));
      final a = one[at], b = two[at];
      at = a >= 0 && used[a] == 0 ? a : (b >= 0 && used[b] == 0 ? b : -1);
    }
    lines.add(line);
  }

  // Lines that end at the picture's edge first, from one of their ends.
  points
    ..where((i) => two[i] < 0).forEach(trace)
    ..forEach(trace);
  return lines;
}

/// Draws [line] as dashes, except close to inked lines, which already show that
/// edge.
void _dashes(
  List<(double, double)> line,
  int dash,
  int gap,
  Float32List near,
  int w,
  _Canvas canvas,
  double scale,
) {
  if (line.length < 40) return;
  final n = line.length;
  var x = Float64List.fromList([for (final p in line) p.$1]);
  var y = Float64List.fromList([for (final p in line) p.$2]);
  for (var pass = 0; pass < 8; pass++) {
    final nextX = Float64List.fromList(x), nextY = Float64List.fromList(y);
    for (var i = 1; i < n - 1; i++) {
      nextX[i] = (x[i - 1] + 2 * x[i] + x[i + 1]) / 4;
      nextY[i] = (y[i - 1] + 2 * y[i] + y[i + 1]) / 4;
    }
    x = nextX;
    y = nextY;
  }

  // One point for each unit of length.
  final along = <(double, double)>[(x[0], y[0])];
  var left = 1.0;
  for (var i = 1; i < n; i++) {
    final dx = x[i] - x[i - 1], dy = y[i] - y[i - 1];
    final length = math.sqrt(dx * dx + dy * dy);
    var at = left;
    for (; at <= length; at += 1) {
      along.add((x[i - 1] + dx * at / length, y[i - 1] + dy * at / length));
    }
    left = at - length;
  }
  if (along.length < 50) return;

  bool clear(int i) {
    final (px, py) = along[i];
    return near[(py + 0.5).floor() * w + (px + 0.5).floor()] < 0.1;
  }

  for (var start = 0; start < along.length; start += dash + gap) {
    final end = math.min(start + dash, along.length);
    var from = -1;
    for (var i = start; i <= end; i++) {
      final draw = i < end && clear(i);
      if (draw && from < 0) from = i;
      if (draw || from < 0) continue;
      if (i - from >= 4) {
        for (var k = from; k < i - 1; k++) {
          canvas.stroke(along[k], along[k + 1], scale);
        }
      }
      from = -1;
    }
  }
}

/// Holds the dashes at full size, from 0 (blank) to 255 (black).
class _Canvas {
  _Canvas(this.width, this.height) : ink = Uint8List(width * height);

  final int width;
  final int height;
  final Uint8List ink;

  void stroke((double, double) from, (double, double) to, double scale) {
    final half = math.max(0.7, 0.55 * scale);
    final ax = (from.$1 + 0.5) * scale, ay = (from.$2 + 0.5) * scale;
    final bx = (to.$1 + 0.5) * scale, by = (to.$2 + 0.5) * scale;
    final dx = bx - ax, dy = by - ay;
    final length = math.max(1e-9, dx * dx + dy * dy);
    final x0 = math.max(0, (math.min(ax, bx) - half - 1).floor());
    final x1 = math.min(width - 1, (math.max(ax, bx) + half + 1).ceil());
    final y0 = math.max(0, (math.min(ay, by) - half - 1).floor());
    final y1 = math.min(height - 1, (math.max(ay, by) + half + 1).ceil());
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        final px = x + 0.5 - ax, py = y + 0.5 - ay;
        final t = ((px * dx + py * dy) / length).clamp(0.0, 1.0);
        final ox = px - t * dx, oy = py - t * dy;
        final cover = (half + 0.5 - math.sqrt(ox * ox + oy * oy)).clamp(
          0.0,
          1.0,
        );
        final value = (255 * cover).round();
        final at = y * width + x;
        if (value > ink[at]) ink[at] = value;
      }
    }
  }
}

/// Enlarges smoothly, one row at a time (Catmull-Rom).
class _Enlarger {
  _Enlarger(this._from, this._w, this._h, int outW, this._outH)
    : _at = Int32List(outW),
      _weights = Float32List(outW * 4) {
    for (var x = 0; x < outW; x++) {
      final pos = (x + 0.5) * _w / outW - 0.5;
      _at[x] = pos.floor();
      _mix(pos - _at[x], x * 4, _weights);
    }
  }

  final Float32List _from;
  final int _w, _h, _outH;
  final Int32List _at;
  final Float32List _weights;
  final _rows = <int, Float32List>{};

  static void _mix(double t, int at, Float32List out) {
    final t2 = t * t, t3 = t2 * t;
    out[at] = (-t3 + 2 * t2 - t) / 2;
    out[at + 1] = (3 * t3 - 5 * t2 + 2) / 2;
    out[at + 2] = (-3 * t3 + 4 * t2 + t) / 2;
    out[at + 3] = (t3 - t2) / 2;
  }

  Float32List _wide(int row) => _rows.putIfAbsent(row, () {
    final start = row.clamp(0, _h - 1) * _w;
    final out = Float32List(_at.length);
    for (var x = 0; x < out.length; x++) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        final i = (_at[x] - 1 + k).clamp(0, _w - 1);
        sum += _from[start + i] * _weights[x * 4 + k];
      }
      out[x] = sum;
    }
    return out;
  });

  void row(int y, Float32List out) {
    final pos = (y + 0.5) * _h / _outH - 0.5;
    final top = pos.floor();
    _rows.removeWhere((row, _) => row < top - 1);
    final w = Float32List(4);
    _mix(pos - top, 0, w);
    final a = _wide(top - 1), b = _wide(top);
    final c = _wide(top + 1), d = _wide(top + 2);
    for (var x = 0; x < out.length; x++) {
      out[x] = a[x] * w[0] + b[x] * w[1] + c[x] * w[2] + d[x] * w[3];
    }
  }
}
