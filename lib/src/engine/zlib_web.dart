import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart';

Future<Uint8List> deflate(Uint8List data) async {
  final d = Deflater();
  await d.add(data);
  return d.close();
}

Future<Uint8List> inflate(Uint8List data) async {
  final out = BytesBuilder(copy: false);
  await inflateParts([data]).forEach(out.add);
  return out.takeBytes();
}

/// Unpacks one zlib stream that is spread over [parts], piece by piece.
Stream<Uint8List> inflateParts(List<Uint8List> parts) async* {
  final stream = DecompressionStream('deflate');
  final writer = stream.writable.getWriter();
  Object? failure;
  // Runs alongside the reads below: the stream only accepts more input once
  // earlier output has been taken.
  unawaited(() async {
    try {
      for (final part in parts) {
        await writer.write(part.toJS).toDart;
      }
      await writer.close().toDart;
    } on Object catch (e) {
      failure = e;
    }
  }());
  try {
    yield* _read(stream.readable);
  } on Object {
    throw const FormatException('Damaged zlib data');
  }
  if (failure != null) throw const FormatException('Damaged zlib data');
}

/// Packs data that arrives in pieces.
class Deflater {
  Deflater() {
    _done = _collect();
  }

  final _stream = CompressionStream('deflate');
  late final _writer = _stream.writable.getWriter();
  late final Future<Uint8List> _done;

  Future<void> add(Uint8List data) => _writer.write(data.toJS).toDart;

  Future<Uint8List> close() async {
    await _writer.close().toDart;
    return _done;
  }

  Future<Uint8List> _collect() async {
    final out = BytesBuilder(copy: false);
    await _read(_stream.readable).forEach(out.add);
    return out.takeBytes();
  }
}

Stream<Uint8List> _read(ReadableStream stream) async* {
  final reader = stream.getReader() as ReadableStreamDefaultReader;
  while (true) {
    final chunk = await reader.read().toDart;
    if (chunk.done) return;
    yield (chunk.value! as JSUint8Array).toDart;
  }
}
