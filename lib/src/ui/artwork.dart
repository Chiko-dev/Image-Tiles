import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../engine/cutout.dart' show hasBlankBackground;
import '../engine/join_marks.dart';
import '../engine/layout.dart';
import '../engine/outline.dart';
import '../engine/pdf_export.dart';
import '../engine/png_tiles.dart' show keepsPixels;
import '../engine/sharpen.dart';
import '../engine/source_image.dart';
import '../engine/stencil.dart' show StencilStyle;
import '../platform/platform.dart' as platform;

/// A small square of original pixels, as straight RGBA.
class Detail {
  const Detail(this.rgba, this.side);
  final Uint8List rgba;
  final int side;
}

/// An opened image: the untouched file plus a screen-sized preview of it.
class Artwork {
  Artwork._(
    this.name,
    this._bytes,
    this._source,
    this.preview,
    this.pixelW,
    this.pixelH,
  );

  /// Where the drawing is, without the blank paper around it.
  late final Outline outline;

  /// Where the art is light and dark.
  late final InkMap ink;

  final String name;
  final Uint8List _bytes;

  /// Null when the format has to go through the device's decoder on export.
  final SourceImage? _source;

  /// Only ever drawn on screen. Exports always start from the file.
  final ui.Image preview;

  /// Full-resolution size, upright.
  final int pixelW;
  final int pixelH;

  double get aspect => pixelW / pixelH;

  /// Sharper than any tablet screen, and within every phone's texture limit.
  static const _previewSide = 4096;

  static Future<Artwork> open(Uint8List bytes, String name) async {
    final source = SourceImage.probe(bytes);
    try {
      final (preview, w, h) = await platform.decodePreview(
        bytes,
        source,
        _previewSide,
      );
      final art = Artwork._(name, bytes, source, preview, w, h);
      await art._study();
      return art;
    } on Object {
      throw ImageProblem(
        source == null
            ? 'This file type cannot be opened. Export the art as PNG or JPEG and try again.'
            : 'This image is damaged and could not be read.',
      );
    }
  }

  /// Makes the PDF with one page per sheet. With [sharpen] at 0, or when the
  /// art has enough pixels for this size, it holds the original pixels.
  Future<Uint8List> exportPdf(TileLayout layout, {double sharpen = 0}) async {
    final redraw = _redraws(layout, sharpen);
    if (_source != null && !redraw) {
      return platform.makePdf(layout, _source, null, 0);
    }
    final pixels = await _decode(
      redraw && _source != null ? _tooLargeToSharpen : _tooLarge,
    );
    return platform.makePdf(layout, null, pixels, redraw ? sharpen : 0);
  }

  /// Makes one PNG per sheet, from A1 row by row, with the same promise unless
  /// the art is turned by something else than quarter turns.
  Future<List<Uint8List>> exportPngs(
    TileLayout layout, {
    double sharpen = 0,
  }) async {
    final redraw = _redraws(layout, sharpen);
    final source = _source;
    if (source is PngSource && !redraw && keepsPixels(layout)) {
      return platform.makePngs(layout, source, null, 0);
    }
    final pixels = await _decode(
      source == null
          ? _tooLarge
          : redraw
          ? _tooLargeToSharpen
          : _tooLargeForPng,
    );
    return platform.makePngs(layout, null, pixels, redraw ? sharpen : 0);
  }

  /// The same picture as a stencil. It may have more pixels, but always the same
  /// shape.
  Future<Artwork> toStencil(StencilStyle style) async => open(
    await platform.makeStencil(await _decode(_tooLargeForStencil), style),
    name,
  );

  /// The subject of the same picture on white, at the same size.
  Future<Artwork> withoutBackground(void Function(double) onProgress) async {
    final pixels = await _decode(_tooLargeForCutout);
    if (hasBlankBackground(pixels)) {
      throw const ImageProblem(
        'This art already has a blank background, so nothing was changed.',
      );
    }
    return open(await platform.cutOut(pixels, onProgress), name);
  }

  bool _redraws(TileLayout layout, double sharpen) =>
      sharpen > 0 && sharpenFactor(pixelW, pixelH, layout.artW) != null;

  Future<DecodedPixels> _decode(String tooLarge) async {
    final DecodedPixels pixels;
    try {
      pixels = await platform.decodeFull(_bytes);
    } on Object {
      throw ImageProblem(tooLarge);
    }
    // Never export a picture the device quietly shrank to fit its limits.
    if (pixels.width != pixelW || pixels.height != pixelH) {
      throw ImageProblem(tooLarge);
    }
    return pixels;
  }

  Future<void> _study() async {
    final w = preview.width, h = preview.height;
    final scale = math.min(1.0, 2048 / math.max(w, h));
    final smallW = math.max(1, (w * scale).round());
    final smallH = math.max(1, (h * scale).round());
    final all = ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final small = await _pixels(all, smallW, smallH);
    outline = findOutline(small, smallW, smallH);
    ink = InkMap.of(small, smallW, smallH);
  }

  /// The square with the most line work in it, for a close-up.
  Future<Detail> detail() async {
    final side = math.min(72, math.min(preview.width, preview.height));
    // A small copy is enough to find where the lines are.
    final scale = math.min(1.0, 256 / math.max(preview.width, preview.height));
    final w = math.max(1, (preview.width * scale).round());
    final h = math.max(1, (preview.height * scale).round());
    final small = await _pixels(
      ui.Rect.fromLTWH(
        0,
        0,
        preview.width.toDouble(),
        preview.height.toDouble(),
      ),
      w,
      h,
    );
    double shade(int x, int y) {
      final i = (y * w + x) * 4;
      final a = small[i + 3] / 255;
      return (small[i] + small[i + 1] + small[i + 2]) / 3 * a + 255 * (1 - a);
    }

    final cell = math.max(2, (side * scale).ceil());
    var best = -1.0;
    var left = 0, top = 0;
    for (var y0 = 0; y0 + cell <= h; y0 += cell) {
      for (var x0 = 0; x0 + cell <= w; x0 += cell) {
        var steps = 0.0;
        for (var y = y0; y < y0 + cell - 1; y++) {
          for (var x = x0; x < x0 + cell - 1; x++) {
            final v = shade(x, y);
            steps += (v - shade(x + 1, y)).abs() + (v - shade(x, y + 1)).abs();
          }
        }
        if (steps > best) {
          best = steps;
          left = (x0 / scale).round();
          top = (y0 / scale).round();
        }
      }
    }
    left = math.min(left, preview.width - side);
    top = math.min(top, preview.height - side);
    final area = ui.Rect.fromLTWH(
      left.toDouble(),
      top.toDouble(),
      side.toDouble(),
      side.toDouble(),
    );
    return Detail(await _pixels(area, side, side), side);
  }

  Future<Uint8List> _pixels(ui.Rect from, int w, int h) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      preview,
      from,
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()
        ..filterQuality = from.width > w
            ? ui.FilterQuality.medium
            : ui.FilterQuality.none,
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(w, h);
    picture.dispose();
    try {
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      return data!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  static const _tooLargeToSharpen =
      'This image is too large to sharpen on this device. Slide Sharpen to Off to export the original.';

  static const _tooLargeForStencil =
      'This image is too large to turn into a stencil on this device.';

  static const _tooLargeForCutout =
      'This image is too large to remove its background on this device.';

  static const _tooLargeForPng =
      'This image is too large to cut into PNG images on this device. Choose PDF instead.';

  static const _tooLarge =
      'This image is too large in its current format. Export it as PNG or JPEG and try again.';

  void dispose() => preview.dispose();
}
