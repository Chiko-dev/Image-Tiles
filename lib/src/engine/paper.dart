/// A paper format, stored in portrait millimetres.
class PaperSize {
  const PaperSize(this.name, this.shortMm, this.longMm);

  final String name;
  final double shortMm;
  final double longMm;

  static const a4 = PaperSize('A4', 210, 297);

  static const iso = [
    PaperSize('A0', 841, 1189),
    PaperSize('A1', 594, 841),
    PaperSize('A2', 420, 594),
    PaperSize('A3', 297, 420),
    a4,
    PaperSize('A5', 148, 210),
    PaperSize('A6', 105, 148),
    PaperSize('B4', 250, 353),
    PaperSize('B5', 176, 250),
  ];

  static const us = [
    PaperSize('Letter', 215.9, 279.4),
    PaperSize('Legal', 215.9, 355.6),
    PaperSize('Tabloid', 279.4, 431.8),
  ];

  static const all = [...iso, ...us];

  static PaperSize byName(String? name) =>
      all.firstWhere((p) => p.name == name, orElse: () => a4);
}

/// One sheet as it goes through the printer.
///
/// Most printers cannot print right up to the paper edge, so artwork only ever
/// occupies the area inside [marginMm]. Neighbouring sheets continue exactly
/// where that area ends, which means nothing is lost in the unprintable edge.
class Sheet {
  const Sheet({
    this.paper = PaperSize.a4,
    this.landscape = false,
    this.marginMm = defaultMarginMm,
    this.overlapMm = 0,
  });

  static const defaultMarginMm = 5.0;

  final PaperSize paper;
  final bool landscape;
  final double marginMm;

  /// How wide a strip of art two neighbouring sheets both print. Each of them
  /// gives half of it from the edge of its own room.
  final double overlapMm;
  static const joinOverlapMm = 10.0;

  /// From the edge of the paper to where the next sheet takes over.
  double get edgeMm => marginMm + overlapMm / 2;

  double get pageW => landscape ? paper.longMm : paper.shortMm;
  double get pageH => landscape ? paper.shortMm : paper.longMm;
  double get cellW => pageW - 2 * edgeMm;
  double get cellH => pageH - 2 * edgeMm;

  Sheet copyWith({
    PaperSize? paper,
    bool? landscape,
    double? marginMm,
    double? overlapMm,
  }) => Sheet(
    paper: paper ?? this.paper,
    landscape: landscape ?? this.landscape,
    marginMm: marginMm ?? this.marginMm,
    overlapMm: overlapMm ?? this.overlapMm,
  );
}
