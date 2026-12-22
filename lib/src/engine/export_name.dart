import 'dart:typed_data';

/// Names that are safe as files and folders on every system.
String safeFileName(String text, {required String fallback}) {
  var name = text
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (name.length > 60) name = name.substring(0, 60);
  // Windows drops dots and spaces at the end of a folder name.
  name = name.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  return name.isEmpty ? fallback : name;
}

/// "Anna - 2026-12-24": readable, and sorts by date for each person.
String exportFolderName(String client, DateTime date, {required String art}) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${safeFileName(client, fallback: art)} - '
      '${date.year}-${two(date.month)}-${two(date.day)}';
}

/// Adds a number when [taken] says the name exists, so that no export ever
/// lands in another one's folder.
Future<String> freeName(
  String name,
  Future<bool> Function(String name) taken,
) async {
  var free = name;
  for (var n = 2; await taken(free); n++) {
    free = '$name ($n)';
  }
  return free;
}

enum ExportFormat {
  pdf('application/pdf'),
  png('image/png');

  const ExportFormat(this.mime);
  final String mime;

  /// Null for files this app does not make.
  static ExportFormat? of(String file) {
    final name = file.toLowerCase();
    return values.where((f) => name.endsWith('.${f.name}')).firstOrNull;
  }
}

/// A finished file on its way to a folder, a printer or another app.
class ExportFile {
  const ExportFile(this.name, this.format, this.bytes);
  final String name;
  final ExportFormat format;
  final Uint8List bytes;
}

/// A file found in an export folder.
class SavedFile {
  const SavedFile({
    required this.folder,
    required this.name,
    required this.id,
    required this.saved,
  });

  final String folder;
  final String name;

  /// How the platform finds the file again.
  final Object id;
  final DateTime saved;
}

/// One export: a PDF, or all the PNG sheets in a folder.
class SavedExport {
  SavedExport(this.format, this.files);

  final ExportFormat format;
  final List<SavedFile> files;

  String get folder => files.first.folder;
  String get title =>
      files.length == 1 ? files.first.name : '${files.length} PNG images';

  /// Groups [found] into exports, newest first.
  static List<SavedExport> from(List<SavedFile> found) {
    final exports = <SavedExport>[];
    final sheets = <String, List<SavedFile>>{};
    for (final file in found) {
      switch (ExportFormat.of(file.name)) {
        case ExportFormat.pdf:
          exports.add(SavedExport(ExportFormat.pdf, [file]));
        case ExportFormat.png:
          (sheets[file.folder] ??= []).add(file);
        case null:
          break;
      }
    }
    for (final files in sheets.values) {
      files.sort((a, b) => _natural(a.name).compareTo(_natural(b.name)));
      exports.add(SavedExport(ExportFormat.png, files));
    }
    return exports
      ..sort((a, b) => b.files.last.saved.compareTo(a.files.last.saved));
  }

  /// Puts A2 before A10.
  static String _natural(String name) =>
      name.replaceAllMapped(RegExp(r'\d+'), (m) => m[0]!.padLeft(6, '0'));
}
