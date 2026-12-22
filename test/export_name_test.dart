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
}
