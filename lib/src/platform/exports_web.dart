import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart';

import '../engine/export_name.dart';

// Chrome and Edge on a computer can write to a real folder. Safari and phones
// cannot, so there the exports are kept in the browser's own storage.

bool get canChooseFolder => window.has('showDirectoryPicker');

/// Whether [browseFolder] can show the folder outside this page.
bool get canBrowse => canChooseFolder && window.has('showOpenFilePicker');

Future<String?> folderName() async =>
    canChooseFolder ? (await _folder())?.name : 'This browser';

String get folderHint => canChooseFolder
    ? 'Pick any folder on this computer, such as one inside Documents. '
          'Chrome may ask you to allow it again after a restart.'
    : 'This browser cannot save into a folder by itself. Exports are kept '
          'here on this device, and may be cleared if you do not open the page '
          'for a while. Use Print or share, then Save to Files, to keep a copy.';

/// Returns false when the user cancels.
Future<bool> chooseFolder() async {
  try {
    final options = JSObject()
      ..['id'] = 'exports'.toJS
      ..['mode'] = 'readwrite'.toJS
      ..['startIn'] = 'documents'.toJS;
    final folder = await window
        .callMethod<JSPromise<FileSystemDirectoryHandle>>(
          'showDirectoryPicker'.toJS,
          options,
        )
        .toDart;
    await _put(_settings, folder, 'folder');
    return true;
  } on Object catch (e) {
    if (_cancelled(e)) return false;
    rethrow;
  }
}

/// Saves [files] in a new folder and returns that folder's final name.
Future<String> saveExport(String folder, List<ExportFile> files) async {
  if (canChooseFolder) {
    final root = await _allowedFolder();
    final name = await freeName(folder, (n) async {
      try {
        await root.getDirectoryHandle(n).toDart;
        return true;
      } on Object catch (e) {
        if ('$e'.contains('NotFoundError')) return false;
        rethrow;
      }
    });
    final own = await root
        .getDirectoryHandle(name, FileSystemGetDirectoryOptions(create: true))
        .toDart;
    for (final file in files) {
      final target = await own
          .getFileHandle(file.name, FileSystemGetFileOptions(create: true))
          .toDart;
      final writer = await target.createWritable().toDart;
      await writer.write(file.bytes.toJS).toDart;
      await writer.close().toDart;
    }
    return name;
  }

  final names = {for (final e in await listExports()) e.folder};
  final name = await freeName(folder, (n) async => names.contains(n));
  // The list is stored apart from the files so that showing it stays quick.
  final now = DateTime.now();
  for (final (i, file) in files.indexed) {
    final key = '${now.microsecondsSinceEpoch}-$i';
    await _put(_files, file.bytes.toJS, key);
    final entry = JSObject()
      ..['key'] = key.toJS
      ..['folder'] = name.toJS
      ..['file'] = file.name.toJS
      ..['saved'] = now.millisecondsSinceEpoch.toJS;
    await _put(_index, entry, key);
  }
  // Asks the browser not to clear this when space runs low.
  unawaited(
    window.navigator.storage.persist().toDart.then((_) {}, onError: (_) {}),
  );
  return name;
}

Future<List<SavedExport>> listExports() async {
  final found = <SavedFile>[];
  if (canChooseFolder) {
    if (await _folder() == null) return const [];
    await for (final folder in _children(await _allowedFolder())) {
      if (folder.kind != 'directory') continue;
      await for (final file in _children(folder as FileSystemDirectoryHandle)) {
        if (file.kind != 'file' || ExportFormat.of(file.name) == null) continue;
        final data = await (file as FileSystemFileHandle).getFile().toDart;
        found.add(
          SavedFile(
            folder: folder.name,
            name: file.name,
            id: file,
            saved: DateTime.fromMillisecondsSinceEpoch(data.lastModified),
          ),
        );
      }
    }
  } else {
    final rows = await _run<JSArray<JSObject>>(
      _index,
      'readonly',
      (store) => store.getAll(),
    );
    for (final row in rows!.toDart) {
      found.add(
        SavedFile(
          folder: (row['folder']! as JSString).toDart,
          name: (row['file']! as JSString).toDart,
          id: (row['key']! as JSString).toDart,
          saved: DateTime.fromMillisecondsSinceEpoch(
            (row['saved']! as JSNumber).toDartInt,
          ),
        ),
      );
    }
  }
  return SavedExport.from(found);
}

Future<List<ExportFile>> readExport(SavedExport export) async => [
  for (final file in export.files)
    ExportFile(file.name, export.format, await _read(file)),
];

Future<Uint8List> _read(SavedFile saved) async {
  if (canChooseFolder) {
    final file = await (saved.id as FileSystemFileHandle).getFile().toDart;
    return _bytes(file);
  }
  final key = saved.id as String;
  final data = await _run<JSUint8Array>(
    _files,
    'readonly',
    (store) => store.get(key.toJS),
  );
  return data!.toDart;
}

/// A page cannot open Explorer or Finder, but it can show the system's file
/// window on that folder. Returns the file picked there.
Future<ExportFile?> browseFolder() async {
  final type = JSObject()
    ..['description'] = 'Exports'.toJS
    ..['accept'] = (JSObject()
      ..['application/pdf'] = ['.pdf'.toJS].toJS
      ..['image/png'] = ['.png'.toJS].toJS);
  final options = JSObject()
    ..['startIn'] = await _allowedFolder()
    ..['types'] = [type].toJS;
  try {
    final picked = await window
        .callMethod<JSPromise<JSArray<FileSystemFileHandle>>>(
          'showOpenFilePicker'.toJS,
          options,
        )
        .toDart;
    final file = await picked.toDart.first.getFile().toDart;
    return ExportFile(
      file.name,
      ExportFormat.of(file.name) ?? ExportFormat.pdf,
      await _bytes(file),
    );
  } on Object catch (e) {
    if (_cancelled(e)) return null;
    rethrow;
  }
}

Future<Uint8List> _bytes(File file) async =>
    (await file.arrayBuffer().toDart).toDart.asUint8List();

bool _cancelled(Object e) => '$e'.contains('AbortError');

Future<FileSystemDirectoryHandle?> _folder() => _run<FileSystemDirectoryHandle>(
  _settings,
  'readonly',
  (store) => store.get('folder'.toJS),
);

/// The chosen folder, after making sure the page may still write to it.
Future<FileSystemDirectoryHandle> _allowedFolder() async {
  final folder = (await _folder())!;
  final mode = JSObject()..['mode'] = 'readwrite'.toJS;
  for (final step in ['queryPermission', 'requestPermission']) {
    final state = await folder
        .callMethod<JSPromise<JSString>>(step.toJS, mode)
        .toDart;
    if (state.toDart == 'granted') return folder;
  }
  throw const ExportFolderDenied();
}

class ExportFolderDenied implements Exception {
  const ExportFolderDenied();
}

Stream<FileSystemHandle> _children(FileSystemDirectoryHandle folder) async* {
  final items = folder.callMethod<JSObject>('values'.toJS);
  while (true) {
    final step = await items
        .callMethod<JSPromise<JSObject>>('next'.toJS)
        .toDart;
    if ((step['done']! as JSBoolean).toDart) return;
    yield step['value']! as FileSystemHandle;
  }
}

// Browser storage ------------------------------------------------------------

const _settings = 'settings', _index = 'index', _files = 'files';

Future<IDBDatabase>? _opening;

Future<IDBDatabase> _database() => _opening ??= () {
  final request = window.indexedDB.open('image-tiles', 1);
  request.onupgradeneeded = (Event _) {
    final db = request.result as IDBDatabase;
    for (final name in [_settings, _index, _files]) {
      db.createObjectStore(name);
    }
  }.toJS;
  return _result<IDBDatabase>(request).then((db) => db!);
}();

Future<void> _put(String store, JSAny value, String key) =>
    _run<JSAny>(store, 'readwrite', (s) => s.put(value, key.toJS));

Future<T?> _run<T extends JSAny>(
  String store,
  String mode,
  IDBRequest Function(IDBObjectStore store) action,
) async {
  final db = await _database();
  return _result<T>(
    action(db.transaction(store.toJS, mode).objectStore(store)),
  );
}

Future<T?> _result<T extends JSAny>(IDBRequest request) {
  final done = Completer<T?>();
  request
    ..onsuccess = (Event _) {
      done.complete(request.result as T?);
    }.toJS
    ..onerror = (Event _) {
      done.completeError(
        StateError('Browser storage: ${request.error?.message}'),
      );
    }.toJS;
  return done.future;
}
