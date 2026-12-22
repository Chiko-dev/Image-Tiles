import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/layout.dart';
import 'package:image_tiles/src/engine/paper.dart';

void main() {
  const a4 = Sheet();

  test('art shaped like the paper reaches 4 and 9 sheets', () {
    for (final aspect in [0.68, 0.7, 0.75, 1 / 1.4142, 0.8, 1.0]) {
      final counts = GridPlan(a4, aspect).stops.map((s) => (s.cols, s.rows));
      expect(counts, containsAll([(1, 1), (2, 2), (3, 3)]), reason: '$aspect');
    }
  });

  test(
    'every stop fits its grid, uses every sheet and stays within the limit',
    () {
      for (final paper in PaperSize.all) {
        for (final landscape in [false, true]) {
          for (final margin in [0.0, 5.0, 10.0]) {
            for (var aspect = 0.05; aspect < 20; aspect *= 1.17) {
              final sheet = Sheet(
                paper: paper,
                landscape: landscape,
                marginMm: margin,
              );
              final plan = GridPlan(sheet, aspect);
              expect(plan.stops.first.count, 1);
              var lastCount = 0;
              for (final s in plan.stops) {
                final w = s.artW, h = s.artW / aspect;
                expect(s.count, greaterThan(lastCount));
                expect(s.count, lessThanOrEqualTo(maxSheets));
                expect(w, lessThanOrEqualTo(s.cols * sheet.cellW * 1.00001));
                expect(h, lessThanOrEqualTo(s.rows * sheet.cellH * 1.00001));
                expect(w, greaterThan((s.cols - 1) * sheet.cellW));
                expect(h, greaterThan((s.rows - 1) * sheet.cellH));
                lastCount = s.count;
              }
            }
          }
        }
      }
    },
  );

  test('growing barely past a full grid does not cost extra paper', () {
    final plan = GridPlan(a4, 0.7);
    final two = plan.stops[1];
    expect(two.count, 4, reason: '2 sheets would be 0.5% bigger than 1');
    expect(plan.snapW(two.artW * 1.02), two.artW);
    expect(plan.snapW(two.artW * 1.04), greaterThan(two.artW));
    expect(plan.snapW(1e9), plan.maxW);
    expect(plan.snapW(0), plan.minW);
  });

  test('neighbouring sheets continue exactly where the last one stopped', () {
    const layout = TileLayout(
      sheet: a4,
      cols: 3,
      rows: 3,
      artW: 500,
      artH: 700,
      artLeft: 50,
      artTop: 80.5,
    );
    // The poster x that lands on the right edge of one printable area must be
    // the x on the left edge of the next.
    for (var c = 0; c < 2; c++) {
      final rightEdge = 210 - 5 - layout.artOnPage(c, 0).$1;
      final nextLeftEdge = 5 - layout.artOnPage(c + 1, 0).$1;
      expect(rightEdge, closeTo(nextLeftEdge, 1e-9));
    }
    for (var r = 0; r < 2; r++) {
      final bottomEdge = 297 - 5 - layout.artOnPage(0, r).$2;
      final nextTopEdge = 5 - layout.artOnPage(0, r + 1).$2;
      expect(bottomEdge, closeTo(nextTopEdge, 1e-9));
    }
  });
}
