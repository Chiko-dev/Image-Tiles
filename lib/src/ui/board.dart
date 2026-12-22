import 'package:flutter/foundation.dart';

import '../engine/layout.dart';
import '../engine/paper.dart';
import '../engine/sharpen.dart';
import 'artwork.dart';

/// What the user is arranging: the paper, the artwork and its printed size.
class Board extends ChangeNotifier {
  Board(this._sheet);

  Sheet _sheet;
  Artwork? _art;
  GridPlan? _plan;
  double _artW = 0;

  double _sharpen = 0;

  // Offset of the artwork's centre from the centre of the sheets.
  double _dx = 0;
  double _dy = 0;

  // Where the finger has pulled it, before snapping to the middle.
  double _pullX = 0;
  double _pullY = 0;

  Sheet get sheet => _sheet;
  Artwork? get art => _art;
  GridPlan? get plan => _plan;
  double get artW => _artW;
  double get artH => _plan == null ? 0 : _artW / _plan!.aspect;

  int get stopIndex => _plan?.stopIndexFor(_artW) ?? 0;
  int get cols => _plan?.stops[stopIndex].cols ?? 1;
  int get rows => _plan?.stops[stopIndex].rows ?? 1;
  int get count => cols * rows;

  /// Original pixels per printed inch.
  double get ppi => _art == null ? 0 : _art!.pixelW / (_artW / 25.4);

  /// How firmly edges are redrawn on export, from 0 (off) to 1.
  double get sharpen => _sharpen;

  void setSharpen(double value) {
    _sharpen = value;
    notifyListeners();
  }

  /// Null when the art already has enough pixels for its printed size.
  double? get sharpenFactorNow =>
      _art == null ? null : sharpenFactor(_art!.pixelW, _art!.pixelH, _artW);

  bool get canSharpen => sharpenFactorNow != null;

  TileLayout get layout => TileLayout(
    sheet: _sheet,
    cols: cols,
    rows: rows,
    artW: _artW,
    artH: artH,
    artLeft: (cols * _sheet.cellW - _artW) / 2 + _dx,
    artTop: (rows * _sheet.cellH - artH) / 2 + _dy,
  );

  void setArt(Artwork art) {
    final old = _art;
    _art = art;
    _sheet = _sheet.copyWith(landscape: art.aspect > 1);
    _plan = GridPlan(_sheet, art.aspect);
    _artW = _plan!.stops.first.artW;
    _dx = _dy = 0;
    notifyListeners();
    old?.dispose();
  }

  void setSheet(Sheet sheet) {
    final wasSingle = count == 1;
    _sheet = sheet;
    if (_art != null) {
      _plan = GridPlan(sheet, _art!.aspect);
      // On one sheet people expect the art to fit the new paper. On several,
      // the printed size is the decision they made, so that is what stays.
      _artW = wasSingle ? _plan!.stops.first.artW : _plan!.snapW(_artW);
      _clampOffset();
    }
    notifyListeners();
  }

  void resize(double width) {
    if (_plan == null) return;
    _artW = _plan!.snapW(width);
    _clampOffset();
    notifyListeners();
  }

  void fillStop(int index) {
    if (_plan == null) return;
    _artW = _plan!.stops[index].artW;
    _clampOffset();
    notifyListeners();
  }

  /// Slides the art within its sheets. It can never leave them, so no part of
  /// it can go missing from the print.
  ///
  /// Within [snap] of the middle it stays exactly centred, separately sideways
  /// and up and down.
  void moveBy(double dx, double dy, {double snap = 0}) {
    if (_plan == null) return;
    final (roomX, roomY) = _rooms;
    _pullX = (_pullX + dx).clamp(-roomX, roomX);
    _pullY = (_pullY + dy).clamp(-roomY, roomY);
    _dx = _pullX.abs() < snap ? 0 : _pullX;
    _dy = _pullY.abs() < snap ? 0 : _pullY;
    notifyListeners();
  }

  /// Starts a new move from where the art is now.
  void startMove() {
    _pullX = _dx;
    _pullY = _dy;
  }

  /// Whether the art is exactly in the middle, and could be elsewhere.
  bool get centeredX => _plan != null && _dx == 0 && _rooms.$1 > 0.5;
  bool get centeredY => _plan != null && _dy == 0 && _rooms.$2 > 0.5;

  void _clampOffset() {
    final (roomX, roomY) = _rooms;
    _dx = _dx.clamp(-roomX, roomX);
    _dy = _dy.clamp(-roomY, roomY);
  }

  (double, double) get _rooms =>
      (_room(cols * _sheet.cellW - _artW), _room(rows * _sheet.cellH - artH));

  static double _room(double slack) => slack > 0 ? slack / 2 : 0;

  double get dx => _dx;
  double get dy => _dy;

  @override
  void dispose() {
    _art?.dispose();
    super.dispose();
  }
}
