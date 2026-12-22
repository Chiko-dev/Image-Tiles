import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/export_name.dart';

void main() {
  final date = DateTime(2026, 3, 7);

  test('folder names hold the client and the date', () {
    expect(exportFolderName('Anna', date, art: 'x'), 'Anna - 2026-03-07');
    expect(exportFolderName('  ', date, art: 'dragon'), 'dragon - 2026-03-07');
    expect(exportFolderName('Оля', date, art: 'x'), 'Оля - 2026-03-07');
  });

  test('characters that Windows refuses are removed', () {
    expect(
      safeFileName(r'a/b\c:d*e?"f<g>h|i.', fallback: 'x'),
      'a b c d e f g h i',
    );
    expect(safeFileName('...', fallback: 'x'), 'x');
  });

  test('a taken name gets a number', () async {
    final taken = {'A', 'A (2)'};
    expect(await freeName('A', (n) async => taken.contains(n)), 'A (3)');
  });

  test('PNG sheets count as one export, in sheet order', () {
    SavedFile file(String folder, String name, int minute) => SavedFile(
      folder: folder,
      name: name,
      id: name,
      saved: DateTime(2026, 3, 7, 12, minute),
    );
    final all = SavedExport.from([
      file('Anna', 'a - A10.png', 1),
      file('Anna', 'a - A2.png', 1),
      file('Anna', 'notes.txt', 9),
      file('Bo', 'b.pdf', 5),
    ]);
    expect(all.map((e) => e.folder), ['Bo', 'Anna']);
    expect(all.last.title, '2 PNG images');
    expect(all.last.files.map((f) => f.name), ['a - A2.png', 'a - A10.png']);
  });
}
