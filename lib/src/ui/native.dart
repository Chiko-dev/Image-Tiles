import 'package:flutter/services.dart';

/// The two things only the operating system can do: print a finished PDF
/// without touching it, and hand over an image shared from another app.
abstract final class Native {
  static const _channel = MethodChannel('image_tiles/native');

  /// Opens the system print dialog.
  static Future<void> printPdf(
    String path, {
    required String name,
    required double pageWmm,
    required double pageHmm,
    required int pages,
    required Rect anchor,
  }) => _channel.invokeMethod('print', {
    'path': path,
    'name': name,
    'pageWmm': pageWmm,
    'pageHmm': pageHmm,
    'pages': pages,
    'x': anchor.left,
    'y': anchor.top,
    'w': anchor.width,
    'h': anchor.height,
  });

  /// Calls [onImage] with the path of every image opened from another app,
  /// including the one that launched this app.
  static Future<void> listenForImages(
    Future<void> Function(String path) onImage,
  ) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'imageOpened') await _take(onImage);
    });
    await _take(onImage);
  }

  static Future<void> _take(Future<void> Function(String path) onImage) async {
    try {
      final path = await _channel.invokeMethod<String>('takeOpenedImage');
      if (path != null) await onImage(path);
    } on MissingPluginException {
      // Running in a widget test.
    }
  }
}
