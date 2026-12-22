// Splits an image from the command line with the same engine as the app.
//
//   dart run tool/tile.dart art.png out.pdf <sheets> [paper] [marginMm]
import 'dart:io';

import 'package:image_tiles/src/engine/layout.dart';
import 'package:image_tiles/src/engine/paper.dart';
import 'package:image_tiles/src/engine/pdf_export.dart';
import 'package:image_tiles/src/engine/source_image.dart';

Future<void> main(List<String> args) async {
  final source = SourceImage.probe(File(args[0]).readAsBytesSync());
  if (source == null) {
    stderr.writeln('Only non-interlaced PNG and 8-bit JPEG work here.');
    exit(2);
  }
  final aspect = source.displayW / source.displayH;
  final sheet = Sheet(
    paper: PaperSize.byName(args.length > 3 ? args[3] : null),
    landscape: aspect > 1,
    marginMm: args.length > 4 ? double.parse(args[4]) : Sheet.defaultMarginMm,
  );
  final plan = GridPlan(sheet, aspect);
  final stop = plan.stops[plan.stopIndexForCount(int.parse(args[2]))];
  final artH = stop.artW / aspect;
  final pdf = await exportPdf(
    layout: TileLayout(
      sheet: sheet,
      cols: stop.cols,
      rows: stop.rows,
      artW: stop.artW,
      artH: artH,
      artLeft: (stop.cols * sheet.cellW - stop.artW) / 2,
      artTop: (stop.rows * sheet.cellH - artH) / 2,
    ),
    source: source,
  );
  File(args[1]).writeAsBytesSync(pdf);
  stdout.writeln('${stop.cols} ${stop.rows} ${stop.artW} $artH');
}
