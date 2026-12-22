import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../engine/layout.dart';
import '../engine/pdf_export.dart';
import '../engine/source_image.dart';

/// An opened image: the untouched file plus a screen-sized preview of it.
class Artwork {
  Artwork._(
    this.path,
    this.name,
    this.source,
    this.preview,
    this.pixelW,
    this.pixelH,
  );

  final String path;
  final String name;

  /// Null when the format has to go through the platform decoder on export.
  final SourceImage? source;

  /// Only ever drawn on screen. Exports always start from the file.
  final ui.Image preview;

  /// Full-resolution size, upright.
  final int pixelW;
  final int pixelH;

  double get aspect => pixelW / pixelH;

  /// Sharper than any tablet screen, and within every phone's texture limit.
  static const _previewSide = 4096;

  static Future<Artwork> open(String path, String name) async {
    final source = await Isolate.run(() => SourceImage.probe(path));
    final ui.ImageDescriptor descriptor;
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
    } on Object {
      buffer.dispose();
      throw const ImageProblem(
        'This file type cannot be opened. Export the art as PNG or JPEG and try again.',
      );
    }
    try {
      final longest = math.max(descriptor.width, descriptor.height);
      final scale = longest > _previewSide ? _previewSide / longest : 1.0;
      final codec = await descriptor.instantiateCodec(
        targetWidth: scale < 1
            ? math.max(1, (descriptor.width * scale).round())
            : null,
        targetHeight: scale < 1
            ? math.max(1, (descriptor.height * scale).round())
            : null,
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      return Artwork._(
        path,
        name,
        source,
        frame.image,
        source?.displayW ?? descriptor.width,
        source?.displayH ?? descriptor.height,
      );
    } on Object {
      throw const ImageProblem('This image is damaged and could not be read.');
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  /// Writes the sheets to [outPath] off the UI thread.
  Future<void> export(TileLayout layout, String outPath) async {
    final source = this.source;
    if (source != null) {
      return _write(layout, source, outPath);
    }
    final (w, h, pixels) = await _decodeFull();
    return _writeDecoded(layout, w, h, pixels, outPath);
  }

  // Static so the closures sent to the other isolate cannot capture [preview].
  static Future<void> _write(
    TileLayout layout,
    SourceImage source,
    String outPath,
  ) => Isolate.run(
    () => exportPdf(layout: layout, source: source, outPath: outPath),
  );

  static Future<void> _writeDecoded(
    TileLayout layout,
    int w,
    int h,
    TransferableTypedData pixels,
    String outPath,
  ) => Isolate.run(
    () => exportPdf(
      layout: layout,
      decoded: DecodedPixels(w, h, pixels.materialize().asUint8List()),
      outPath: outPath,
    ),
  );

  Future<(int, int, TransferableTypedData)> _decodeFull() async {
    final codec = await ui.instantiateImageCodec(
      await File(path).readAsBytes(),
    );
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    try {
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      // Never export a picture the device quietly shrank to fit its limits.
      if (data == null || image.width != pixelW || image.height != pixelH) {
        throw const ImageProblem(
          'This image is too large in its current format. Export it as PNG or JPEG and try again.',
        );
      }
      return (
        image.width,
        image.height,
        TransferableTypedData.fromList([data.buffer.asUint8List()]),
      );
    } finally {
      image.dispose();
    }
  }

  void dispose() => preview.dispose();
}
