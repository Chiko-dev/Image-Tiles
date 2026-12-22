import 'dart:typed_data';
import 'dart:ui' as ui;

import '../engine/layout.dart';
import '../engine/pdf_export.dart';
import '../engine/source_image.dart';
import '../platform/platform.dart' as platform;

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
      return Artwork._(name, bytes, source, preview, w, h);
    } on Object {
      throw ImageProblem(
        source == null
            ? 'This file type cannot be opened. Export the art as PNG or JPEG and try again.'
            : 'This image is damaged and could not be read.',
      );
    }
  }

  /// Makes the PDF with one page per sheet.
  Future<Uint8List> export(TileLayout layout) async {
    if (_source != null) return platform.makePdf(layout, _source, null);
    final DecodedPixels pixels;
    try {
      pixels = await platform.decodeFull(_bytes);
    } on Object {
      throw const ImageProblem(_tooLarge);
    }
    // Never export a picture the device quietly shrank to fit its limits.
    if (pixels.width != pixelW || pixels.height != pixelH) {
      throw const ImageProblem(_tooLarge);
    }
    return platform.makePdf(layout, null, pixels);
  }

  static const _tooLarge =
      'This image is too large in its current format. Export it as PNG or JPEG and try again.';

  void dispose() => preview.dispose();
}
