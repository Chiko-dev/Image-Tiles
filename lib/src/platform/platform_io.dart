import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../engine/layout.dart';
import '../engine/pdf_export.dart';
import '../engine/source_image.dart';

const _channel = MethodChannel('image_tiles/native');

/// Whether Photos and Files are separate places to pick from.
const hasSeparatePhotoPicker = true;

/// Whether [printPdf] works.
const canPrint = true;

/// Whether [sharePdf] works.
bool get canShare => true;

/// Whether [openPdf] works.
const canOpen = false;

/// Whether to offer [downloadPdf].
const canDownload = false;

Future<(String, Uint8List)?> pickImage({required bool photos}) async {
  final picked = await FilePicker.pickFile(
    type: photos ? FileType.image : FileType.any,
    // The default lets iOS hand over a converted copy. This asks for the
    // original file.
    darwinOptions: const DarwinOptions(
      assetRepresentationMode: DarwinAssetRepresentationMode.current,
    ),
  );
  if (picked == null) return null;
  final bytes = await picked.readAsBytes();
  await FilePicker.clearTemporaryFiles();
  return (picked.name, bytes);
}

/// Decodes an upright preview no larger than [maxSide]. Returns it with the
/// image's full upright size.
Future<(ui.Image, int, int)> decodePreview(
  Uint8List bytes,
  SourceImage? source,
  int maxSide,
) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final ui.ImageDescriptor descriptor;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
  } finally {
    buffer.dispose();
  }
  try {
    final w = descriptor.width, h = descriptor.height;
    final scale = math.min(1.0, maxSide / math.max(w, h));
    final codec = await descriptor.instantiateCodec(
      targetWidth: scale < 1 ? math.max(1, (w * scale).round()) : null,
      targetHeight: scale < 1 ? math.max(1, (h * scale).round()) : null,
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    return (frame.image, source?.displayW ?? w, source?.displayH ?? h);
  } finally {
    descriptor.dispose();
  }
}

/// Decodes every pixel, for formats a PDF cannot hold directly.
Future<DecodedPixels> decodeFull(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  try {
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    return DecodedPixels(image.width, image.height, data!.buffer.asUint8List());
  } finally {
    image.dispose();
  }
}

/// Makes the PDF without freezing the screen.
Future<Uint8List> makePdf(
  TileLayout layout,
  SourceImage? source,
  DecodedPixels? decoded,
  double sharpen,
) => Isolate.run(
  () => exportPdf(
    layout: layout,
    source: source,
    decoded: decoded,
    sharpen: sharpen,
  ),
);

/// Opens the system print dialog with the finished file, unchanged.
Future<void> printPdf(Uint8List pdf, String name, Rect anchor) async {
  final file = await _temporaryPdf(pdf, name);
  await _channel.invokeMethod<void>('print', {
    'path': file.path,
    'name': name,
    'x': anchor.left,
    'y': anchor.top,
    'w': anchor.width,
    'h': anchor.height,
  });
}

Future<void> sharePdf(Uint8List pdf, String name, Rect anchor) async {
  final file = await _temporaryPdf(pdf, name);
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile(file.path, mimeType: 'application/pdf')],
      sharePositionOrigin: anchor,
    ),
  );
}

void downloadPdf(Uint8List pdf, String name) =>
    throw UnsupportedError('Only used in a browser');

Future<void> openPdf(Future<Uint8List> pdf) =>
    throw UnsupportedError('Only used in a browser');

Future<File> _temporaryPdf(Uint8List pdf, String name) async {
  final dir = Directory('${(await getTemporaryDirectory()).path}/sheets');
  if (dir.existsSync()) await dir.delete(recursive: true);
  await dir.create(recursive: true);
  return File('${dir.path}/$name').writeAsBytes(pdf, flush: true);
}

/// Calls [onImage] with every image sent here from another app, including the
/// one that launched this app.
Future<void> listenForImages(
  Future<void> Function(String name, Uint8List bytes) onImage,
) async {
  Future<void> take() async {
    try {
      final path = await _channel.invokeMethod<String>('takeOpenedImage');
      if (path == null) return;
      final file = File(path);
      final bytes = await file.readAsBytes();
      await file.delete();
      await onImage('Image Tiles', bytes);
    } on MissingPluginException {
      // Running in a widget test.
    }
  }

  _channel.setMethodCallHandler((call) async {
    if (call.method == 'imageOpened') await take();
  });
  await take();
}
