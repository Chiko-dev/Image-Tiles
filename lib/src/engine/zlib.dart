/// zlib from the device's own library, or from the browser on the web.
library;

export 'zlib_io.dart' if (dart.library.js_interop) 'zlib_web.dart';
