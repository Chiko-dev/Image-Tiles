import 'dart:math' as math;
import 'dart:typed_data';

/// Points around a drawing, measured from the picture's centre in shares of
/// its width and height: (-0.5, -0.5) is the top left corner.
typedef Outline = List<(double, double)>;

/// The whole picture.
const Outline fullOutline = [(-.5, -.5), (.5, -.5), (.5, .5), (-.5, .5)];

/// Finds where the drawing ends and blank paper begins. Faint shading counts as
/// drawing; a lone speck does not.
///
/// [rgba] holds straight alpha. Returns [fullOutline] for pictures without a
/// light, even background, because those have no blank part to cut away.
Outline findOutline(Uint8List rgba, int w, int h) {
  int at(int x, int y, int c) {
    final i = (y * w + x) * 4;
    final a = rgba[i + 3];
    return (rgba[i + c] * a + 255 * (255 - a) + 127) ~/ 255;
  }

  // The colour most of the rim has is the paper.
  final rim = <(int, int)>[
    for (var x = 0; x < w; x++) ...[(x, 0), (x, h - 1)],
    for (var y = 1; y < h - 1; y++) ...[(0, y), (w - 1, y)],
  ];
  final paper = List.generate(3, (c) {
    final values = [for (final (x, y) in rim) at(x, y, c)]..sort();
    return values[values.length ~/ 2];
  });
  if (paper.reduce(math.min) < 200) return fullOutline;
  int distance(int x, int y) => math.max(
    (at(x, y, 0) - paper[0]).abs(),
    math.max((at(x, y, 1) - paper[1]).abs(), (at(x, y, 2) - paper[2]).abs()),
  );
  final even = [
    for (final (x, y) in rim)
      if (distance(x, y) <= 12) distance(x, y),
  ]..sort();
  if (even.length * 2 < rim.length) return fullOutline;
  // Clean exports have no grain at all, so there the faintest tone is found.
  final grain = even[even.length * 95 ~/ 100];
  final limit = 4 + grain * 3 ~/ 2;

  bool drawn(int x, int y) {
    if (distance(x, y) <= limit) return false;
    var near = 0;
    for (var v = math.max(0, y - 1); v <= math.min(h - 1, y + 1); v++) {
      for (var u = math.max(0, x - 1); u <= math.min(w - 1, x + 1); u++) {
        if (distance(u, v) > limit) near++;
      }
    }
    return near >= 3;
  }

  final points = <(double, double)>[];
  for (var y = 0; y < h; y++) {
    var left = 0;
    while (left < w && !drawn(left, y)) {
      left++;
    }
    if (left == w) continue;
    var right = w - 1;
    while (!drawn(right, y)) {
      right--;
    }
    for (final x in [left, right + 1]) {
      points
        ..add((x / w - 0.5, y / h - 0.5))
        ..add((x / w - 0.5, (y + 1) / h - 0.5));
    }
  }
  return points.isEmpty ? fullOutline : _hull(points);
}

/// The tightest band around [points]. It gives the same box at every angle.
Outline _hull(Outline points) {
  points.sort((a, b) {
    final byX = a.$1.compareTo(b.$1);
    return byX != 0 ? byX : a.$2.compareTo(b.$2);
  });
  List<(double, double)> half(Iterable<(double, double)> from) {
    final out = <(double, double)>[];
    for (final p in from) {
      while (out.length > 1) {
        final a = out[out.length - 2], b = out.last;
        final side =
            (b.$1 - a.$1) * (p.$2 - a.$2) - (b.$2 - a.$2) * (p.$1 - a.$1);
        if (side > 0) break;
        out.removeLast();
      }
      out.add(p);
    }
    return out..removeLast();
  }

  return [...half(points), ...half(points.reversed)];
}
