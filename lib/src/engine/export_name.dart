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

/// One finished PDF inside its own folder.
class SavedExport {
  const SavedExport({
    required this.folder,
    required this.file,
    required this.id,
    required this.saved,
  });

  final String folder;
  final String file;

  /// How the platform finds the file again.
  final Object id;
  final DateTime saved;

  static List<SavedExport> newestFirst(List<SavedExport> exports) =>
      exports..sort((a, b) => b.saved.compareTo(a.saved));
}
