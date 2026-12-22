/// Everything that differs between a phone or tablet app and a web page.
/// Both files declare the same functions.
library;

export 'platform_io.dart' if (dart.library.js_interop) 'platform_web.dart';
