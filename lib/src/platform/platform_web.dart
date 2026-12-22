import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui_web' as ui_web;

import 'package:file_picker/file_picker.dart';
import 'package:web/web.dart' hide Float32List;

import '../engine/cutout.dart' as cutout;
import '../engine/layout.dart';
import '../engine/export_name.dart';
import '../engine/pdf_export.dart';
import '../engine/png_tiles.dart';
import '../engine/source_image.dart';
import '../engine/stencil.dart' as engine;
import '../engine/stencil.dart' show StencilStyle;

/// The browser shows its own menu with the photo library and files.
const hasSeparatePhotoPicker = false;

/// Browsers cannot print a PDF from a page. On an iPad, Print is part of the
/// share menu instead.
const canPrint = false;

bool get canShare {
  try {
    return window.navigator.canShare(
      _shareData([ExportFile('test.pdf', ExportFormat.pdf, Uint8List(1))]),
    );
  } on Object {
    return false;
  }
}

/// Whether [openFiles] works.
const canOpen = true;

/// Whether to offer [downloadPdf]. The share menu can already save files.
bool get canDownload => !canShare;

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
  double sharpen,
) async {
  // Let the progress panel appear before the work starts.
  await Future<void>.delayed(const Duration(milliseconds: 60));
  return exportPdf(
    layout: layout,
    source: source,
    decoded: decoded,
    sharpen: sharpen,
  );
}

/// Cuts the art into one PNG per sheet.
Future<List<Uint8List>> makePngs(
  TileLayout layout,
  PngSource? source,
  DecodedPixels? decoded,
  double sharpen,
) async {
  await Future<void>.delayed(const Duration(milliseconds: 60));
  return exportPngs(
    layout: layout,
    source: source,
    decoded: decoded,
    sharpen: sharpen,
  );
}

/// Turns the art into a stencil, as a PNG file.
Future<Uint8List> makeStencil(DecodedPixels pixels, StencilStyle style) async {
  await Future<void>.delayed(const Duration(milliseconds: 60));
  return engine.makeStencil(pixels, style);
}

/// Whether [cutOut] works.
const canCutOut = true;

/// Takes the background away. Returns a PNG file.
///
/// The first time, the browser downloads what this needs from this website and
/// keeps it. [onProgress] follows that from 0 to 1. The art itself stays here.
Future<Uint8List> cutOut(
  DecodedPixels pixels,
  void Function(double) onProgress,
) async {
  await Future<void>.delayed(const Duration(milliseconds: 60));
  final input = cutout.cutoutInput(pixels);
  final found = Completer<Float32List>();
  void fail() {
    if (found.isCompleted) return;
    found.completeError(
      const ImageProblem(
        'The background could not be removed. Check your internet connection, '
        'close other tabs, and try again.',
      ),
    );
  }

  // A worker keeps the page moving. Ending it also frees all its memory.
  final worker = Worker(
    'cutout/worker.mjs'.toJS,
    WorkerOptions(type: 'module'),
  );
  worker
    ..onerror = ((Event _) => fail()).toJS
    ..onmessage = ((MessageEvent event) {
      final reply = event.data! as _CutoutReply;
      if (reply.progress != null) {
        onProgress(reply.progress!);
      } else if (reply.mask != null) {
        found.complete(reply.mask!.toDart);
      } else {
        console.warn(reply.error?.toJS);
        fail();
      }
    }).toJS
    ..postMessage(input.toJS);
  try {
    return await cutout.cutOut(pixels, await found.future);
  } finally {
    worker.terminate();
  }
}

extension type _CutoutReply(JSObject _) implements JSObject {
  external double? get progress;
  external JSFloat32Array? get mask;
  external String? get error;
}

Future<void> printPdf(ExportFile pdf, ui.Rect anchor) =>
    throw UnsupportedError('Not available in a browser');

Future<void> shareFiles(List<ExportFile> files, ui.Rect anchor) async {
  final data = _shareData(files);
  // Chrome only takes ten files at a time.
  if (!window.navigator.canShare(data)) {
    throw const ImageProblem(
      'This browser cannot share that many images at once. Save the export '
      'instead.',
    );
  }
  try {
    await window.navigator.share(data).toDart;
  } on Object catch (e) {
    // Closing the share menu is reported as an error too.
    if ('$e'.contains('AbortError')) return;
    throw const ImageProblem('Sharing did not open. Try Save instead.');
  }
}

ShareData _shareData(List<ExportFile> files) => ShareData(
  files: [
    for (final file in files)
      File(
        [file.bytes.toJS].toJS,
        file.name,
        FilePropertyBag(type: file.format.mime),
      ),
  ].toJS,
);

/// Starts a download. The browser shows its own progress.
void downloadPdf(ExportFile pdf) {
  final link = document.createElement('a') as HTMLAnchorElement
    ..href = _temporaryUrl(pdf.bytes, pdf.format.mime)
    ..download = pdf.name;
  document.body!.append(link);
  link
    ..click()
    ..remove();
}

/// Shows an export in a new tab: a PDF, which the browser can print, or a page
/// with every PNG sheet.
Future<void> openFiles(Future<List<ExportFile>> files) async {
  // Opened before the file is read: browsers block tabs that come later.
  final tab = window.open('', '_blank');
  if (tab == null) {
    throw const ImageProblem(
      'Your browser blocked the new tab. Allow pop-ups for this page.',
    );
  }
  try {
    final ready = await files;
    tab.location.href = ready.length == 1
        ? _temporaryUrl(ready.single.bytes, ready.single.format.mime)
        : _temporaryUrl(utf8.encode(_gallery(ready)), 'text/html');
  } on Object {
    tab.close();
    rethrow;
  }
}

String _gallery(List<ExportFile> files) {
  const escape = HtmlEscape();
  final page = StringBuffer(
    '<!doctype html><meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width">'
    '<title>Sheets</title><style>'
    'body{margin:0;padding:24px;background:#0e0e10;color:#f4f4f5;'
    'font:15px system-ui;display:grid;gap:24px;'
    'grid-template-columns:repeat(auto-fill,minmax(260px,1fr))}'
    'figure{margin:0}img{width:100%;display:block;background:#fff}'
    'figcaption{padding-top:8px}</style>',
  );
  for (final file in files) {
    final url = _temporaryUrl(file.bytes, file.format.mime);
    final name = escape.convert(file.name);
    page.write(
      '<figure><a href="$url"><img src="$url" alt="$name"></a>'
      '<figcaption>$name</figcaption></figure>',
    );
  }
  return page.toString();
}

String _temporaryUrl(Uint8List data, String type) {
  final url = URL.createObjectURL(
    Blob([data.toJS].toJS, BlobPropertyBag(type: type)),
  );
  // Long enough for a slow "Allow download?" question.
  Future<void>.delayed(
    const Duration(minutes: 5),
    () => URL.revokeObjectURL(url),
  );
  return url;
}

/// Websites cannot be a target in another app's share menu on iPad.
Future<void> listenForImages(
  Future<void> Function(String name, Uint8List bytes) onImage,
) async {}
