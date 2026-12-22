import 'dart:math' as math;
import 'dart:typed_data';

import 'line_stencil.dart';
import 'pdf_export.dart' show DecodedPixels;
import 'plane.dart';
import 'png_file.dart';
import 'png_split.dart';

/// How a stencil looks.
enum StencilStyle {
  /// Dark lines, hair and fur, with solid black in the deepest shadows.
  texture('Texture'),

  /// Only outlines, with dashed lines where shading goes.
  lines('Lines');

  const StencilStyle(this.label);
  final String label;
}

/// Turns any picture into a stencil. Returns a PNG file.
Future<Uint8List> makeStencil(DecodedPixels px, StencilStyle style) =>
    switch (style) {
      StencilStyle.texture => _texture(px),
      StencilStyle.lines => drawLines(px),
    };

/// One gray pixel for each original one.
/// Every spot is compared with its surroundings. What is clearly darker, such
/// as an outline or a hair, becomes a line, and soft shading turns white. Only
/// the deepest shadows stay solid black.
Future<Uint8List> _texture(DecodedPixels px) async {
  final w = px.width, h = px.height;
  final longest = math.max(w, h);
  // Surroundings hold no fine detail, so a smaller copy is enough for them.
  final step = math.max(1, longest ~/ 1000);
  final small = Plane.shrink(px, step);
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
  final breather = Breather();
  for (var y = 0, at = 0; y < h; y++) {
    around.enlargedRow(y, step, rowAround);
    near.enlargedRow(y, step, rowNear);
    var before = 0;
    for (var x = 0; x < w; x++, at += 4) {
      var v = (grayAt(px.rgba, at) - darkest) * toFull;
      v = v < 0 ? 0 : (v > 255 ? 255 : v);
      // The added amount keeps grain in dark places from turning into lines.
      final darker = 1 - (v + 14) / (rowAround[x] + 14);
      final paper = 1 - ramp((darker - 0.03) / 0.57);
      final value = (255 * paper * ramp((rowNear[x] - 6) / 18)).round();
      line[x + 1] = value - before;
      before = value;
    }
    await packer.add(line);
    if (breather.due) await breather.rest();
  }
  return pngFile(
    width: w,
    height: h,
    depth: 8,
    channels: 1,
    data: await packer.close(),
  );
}
