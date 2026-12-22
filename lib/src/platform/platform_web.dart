import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui_web' as ui_web;

import 'package:file_picker/file_picker.dart';
import 'package:web/web.dart';

import '../engine/layout.dart';
import '../engine/pdf_export.dart';
import '../engine/source_image.dart';

/// The browser shows its own menu with the photo library and files.
const hasSeparatePhotoPicker = false;

/// Browsers cannot print a PDF from a page. On an iPad, Print is part of the
/// share menu instead.
const canPrint = false;

bool get canShare {
  try {
    return window.navigator.canShare(_shareData(Uint8List(1), 'test.pdf'));
  } on Object {
    return false;
  }
}

Future<(String, Uint8List)?> pickImage({required bool photos}) async {
  final picked = await FilePicker.pickFile(
    // Naming the formats, instead of asking for "any image", keeps Safari from
    // converting photos to JPEG before handing them over.
    type: FileType.custom,
    allowedExtensions: const [
      'png',
      'jpg',
      'jpeg',
      'webp',
      'heic',
      'heif',
      'tif',
      'tiff',
      'gif',
      'bmp',
    ],
  );
  if (picked == null) return null;
  return (picked.name, await picked.readAsBytes());
}

/// Decodes an upright preview no larger than [maxSide]. Returns it with the
/// image's full upright size.
Future<(ui.Image, int, int)> decodePreview(
  Uint8List bytes,
  SourceImage? source,
  int maxSide,
) async {
  final blob = Blob([bytes.toJS].toJS);
  var w = source?.displayW, h = source?.displayH;
  if (w == null || h == null) {
    final whole = await window.createImageBitmap(blob).toDart;
    w = whole.width;
    h = whole.height;
    whole.close();
  }
  final scale = math.min(1.0, maxSide / math.max(w, h));
  final bitmap = await window
      .createImageBitmap(
        blob,
        ImageBitmapOptions(
          resizeWidth: math.max(1, (w * scale).round()),
          resizeHeight: math.max(1, (h * scale).round()),
          resizeQuality: 'high',
        ),
      )
      .toDart;
  return (await ui_web.createImageFromImageBitmap(bitmap), w, h);
}

/// Decodes every pixel, for formats a PDF cannot hold directly.
Future<DecodedPixels> decodeFull(Uint8List bytes) async {
  final bitmap = await window.createImageBitmap(Blob([bytes.toJS].toJS)).toDart;
  try {
    final w = bitmap.width, h = bitmap.height;
    final rgba = Uint8List(w * h * 4);
    // Safari limits a canvas to about 16 million pixels, so read in strips.
    const strip = 256;
    final canvas = OffscreenCanvas(w, math.min(strip, h));
    final context =
        canvas.getContext('2d')! as OffscreenCanvasRenderingContext2D;
    for (var y = 0; y < h; y += strip) {
      final rows = math.min(strip, h - y);
      context
        ..clearRect(0, 0, w, strip)
        ..drawImage(bitmap, 0, -y);
      final data = context.getImageData(0, 0, w, rows).data.toDart;
      rgba.setRange(y * w * 4, (y + rows) * w * 4, data);
    }
    return DecodedPixels(w, h, rgba);
  } finally {
    bitmap.close();
  }
}

Future<Uint8List> makePdf(
  TileLayout layout,
  SourceImage? source,
  DecodedPixels? decoded,
) async {
  // Let the progress panel appear before the work starts.
  await Future<void>.delayed(const Duration(milliseconds: 60));
  return exportPdf(layout: layout, source: source, decoded: decoded);
}

Future<void> printPdf(
  Uint8List pdf,
  String name,
  TileLayout layout,
  ui.Rect anchor,
) => throw UnsupportedError('Not available in a browser');

Future<void> sharePdf(Uint8List pdf, String name, ui.Rect anchor) async {
  try {
    await window.navigator.share(_shareData(pdf, name)).toDart;
  } on Object catch (e) {
    // Closing the share menu is reported as an error too.
    if ('$e'.contains('AbortError')) return;
    throw const ImageProblem('Sharing did not open. Try Save instead.');
  }
}

ShareData _shareData(Uint8List pdf, String name) => ShareData(
  files: [
    File([pdf.toJS].toJS, name, FilePropertyBag(type: 'application/pdf')),
  ].toJS,
);

/// Starts a download. The browser shows its own progress.
Future<bool> savePdf(Uint8List pdf, String name) async {
  final url = URL.createObjectURL(
    Blob([pdf.toJS].toJS, BlobPropertyBag(type: 'application/pdf')),
  );
  final link = document.createElement('a') as HTMLAnchorElement
    ..href = url
    ..download = name;
  document.body!.append(link);
  link
    ..click()
    ..remove();
  // Safari asks before downloading and needs the address until then.
  Future<void>.delayed(
    const Duration(minutes: 5),
    () => URL.revokeObjectURL(url),
  );
  return true;
}

/// Websites cannot be a target in another app's share menu on iPad.
Future<void> listenForImages(
  Future<void> Function(String name, Uint8List bytes) onImage,
) async {}
