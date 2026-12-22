import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../engine/export_name.dart';

const _channel = MethodChannel('image_tiles/native');

/// Android lets people pick any folder. On iOS an app keeps its files in its
/// own folder, which shows up in the Files app.
bool get canChooseFolder => testFolder == null && Platform.isAndroid;

/// Whether [browseFolder] can show the folder outside this app.
bool get canBrowse => canChooseFolder;

@visibleForTesting
Directory? testFolder;

/// The chosen folder's name, or null when none has been chosen yet.
Future<String?> folderName() async => canChooseFolder
    ? await _channel.invokeMethod<String>('folderName')
    : 'Image Tiles';

String get folderHint => canChooseFolder
    ? 'Pick any folder on this device.'
    : 'You can find it in the Files app, under On My iPad or On My iPhone.';

/// Returns false when the user cancels.
Future<bool> chooseFolder() async =>
    await _channel.invokeMethod<String>('chooseFolder') != null;

/// Saves [pdf] in a new folder and returns that folder's final name.
Future<String> saveExport(String folder, String file, Uint8List pdf) async {
  if (canChooseFolder) {
    final temp = File(
      '${(await getTemporaryDirectory()).path}/${DateTime.now().microsecondsSinceEpoch}',
    );
    await temp.writeAsBytes(pdf, flush: true);
    try {
      return (await _channel.invokeMethod<String>('saveExport', {
        'folder': folder,
        'file': file,
        'path': temp.path,
      }))!;
    } finally {
      await temp.delete();
    }
  }
  final root = await _ownFolder();
  final name = await freeName(
    folder,
    (n) => Directory('${root.path}/$n').exists(),
  );
  await Directory('${root.path}/$name').create(recursive: true);
  await File('${root.path}/$name/$file').writeAsBytes(pdf, flush: true);
  return name;
}

Future<List<SavedExport>> listExports() async {
  final found = <SavedExport>[];
  if (canChooseFolder) {
    final rows = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'listExports',
    );
    for (final row in rows ?? const <Map<Object?, Object?>>[]) {
      found.add(
        SavedExport(
          folder: row['folder']! as String,
          file: row['file']! as String,
          id: row['id']!,
          saved: DateTime.fromMillisecondsSinceEpoch(row['saved']! as int),
        ),
      );
    }
  } else {
    final root = await _ownFolder();
    if (!await root.exists()) return found;
    await for (final folder in root.list()) {
      if (folder is! Directory) continue;
      await for (final file in folder.list()) {
        if (file is! File || !file.path.toLowerCase().endsWith('.pdf')) {
          continue;
        }
        found.add(
          SavedExport(
            folder: folder.path.split('/').last,
            file: file.path.split('/').last,
            id: file.path,
            saved: (await file.stat()).modified,
          ),
        );
      }
    }
  }
  return SavedExport.newestFirst(found);
}

Future<Uint8List> readExport(SavedExport export) async {
  if (!canChooseFolder) return File(export.id as String).readAsBytes();
  final path = await _channel.invokeMethod<String>('readExport', {
    'id': export.id,
  });
  final copy = File(path!);
  final bytes = await copy.readAsBytes();
  await copy.delete();
  return bytes;
}

/// Shows the folder in the device's file manager.
Future<(String, Uint8List)?> browseFolder() async {
  await _channel.invokeMethod<void>('openFolder');
  return null;
}

Future<Directory> _ownFolder() async =>
    testFolder ?? await getApplicationDocumentsDirectory();
