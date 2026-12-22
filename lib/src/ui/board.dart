import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../engine/layout.dart';
import '../engine/paper.dart';
import '../engine/sharpen.dart';
import '../engine/stencil.dart' show StencilStyle;
import 'artwork.dart';

/// What the user is arranging: the paper, the artwork and its printed size.
class Board extends ChangeNotifier {
  Board(this._sheet);

  Sheet _sheet;
  Artwork? _original;

  // Kept, so that switching back and forth takes no time.
  final _versions = <(bool, StencilStyle?), Artwork>{};
  bool _cutout = false;
  StencilStyle? _stencil;
  GridPlan? _plan;
  double _artW = 0;

  // Clockwise degrees. It keeps counting past 360, so that the screen never
  // spins back.
  double _angle = 0;

  double _sharpen = 0;

  // Offset of the drawing's centre from the centre of the sheets.
  double _dx = 0;
  double _dy = 0;

  // Where the finger has pulled it, before snapping to the middle.
  double _pullX = 0;
  double _pullY = 0;

  Sheet get sheet => _sheet;

  /// What is on the sheets: the opened picture, or a version made from it.
  Artwork? get art => _art;
  Artwork? get _art =>
      !_cutout && _stencil == null ? _original : _versions[(_cutout, _stencil)];

  /// Whether the background has been taken away.
  bool get cutout => _cutout;

  /// Null while there is no stencil.
  StencilStyle? get stencil => _stencil;
  GridPlan? get plan => _plan;
  double get artW => _artW;
  double get artH => _art == null ? 0 : _artW / _art!.aspect;
  double get angle => _angle;

  /// The turned drawing takes up this much room. Which sheets it needs depends
  /// on this. Blank paper around it may hang off them.
  (double, double) get box {
    final b = _drawing(_artW);
    return (b.right - b.left, b.bottom - b.top);
  }

  double get boxW => box.$1;

  ({double left, double top, double right, double bottom}) _drawing(
    double artW,
  ) => _art == null
      ? (left: 0, top: 0, right: 0, bottom: 0)
      : drawingBox(_art!.outline, artW, artW / _art!.aspect, _angle);

  /// Box width for each millimetre of the art's own width.
  double get _boxPerW {
    final b = _drawing(1);
    return b.right - b.left;
  }

  int get stopIndex => _plan?.stopIndexFor(boxW) ?? 0;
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
    artLeft: (cols * _sheet.cellW - _artW) / 2 + artDx,
    artTop: (rows * _sheet.cellH - artH) / 2 + artDy,
    angle: _angle % 360,
    outline: _art?.outline,
    ink: _art?.ink,
  );

  /// Whether neighbouring sheets repeat a strip of art, with marks on it.
  bool get overlaps => _sheet.overlapMm > 0;

  /// Keeps the number of sheets, so the art may get slightly smaller. Art that
  /// filled its sheets still does afterwards.
  void setOverlaps(bool on) {
    final before = _plan == null ? null : _plan!.stops[stopIndex];
    final full = before != null && fills(stopIndex);
    _sheet = _sheet.copyWith(overlapMm: on ? Sheet.joinOverlapMm : 0);
    if (before != null) {
      _plan = _newPlan();
      final stops = _plan!.stops;
      final same = stops.indexWhere(
        (s) => s.cols == before.cols && s.rows == before.rows,
      );
      final most =
          stops[same < 0 ? _plan!.stopIndexForCount(before.count) : same].artW;
      _artW = (full ? most : math.min(boxW, most)) / _boxPerW;
      _clampOffset();
    }
    notifyListeners();
  }

  void setArt(Artwork art) {
    final old = [_original, ..._versions.values];
    _versions.clear();
    _original = art;
    _stencil = null;
    _cutout = false;
    _angle = 0;
    final b = _drawing(1);
    _sheet = _sheet.copyWith(landscape: b.right - b.left > b.bottom - b.top);
    _plan = _newPlan();
    _artW = _plan!.stops.first.artW / _boxPerW;
    _dx = _dy = 0;
    notifyListeners();
    for (final o in old) {
      o?.dispose();
    }
  }

  /// Switches to a stencil of the picture, or with null back to it. The printed
  /// size and the angle stay as they are.
  Future<void> setStencil(StencilStyle? style) => _show(_cutout, style);

  /// Takes the background away or brings it back. Art that filled one sheet
  /// still does afterwards. Otherwise the printed size stays as it is.
  Future<void> setCutout(bool on, {void Function(double)? onProgress}) async {
    final full = _plan != null && count == 1 && fills(0);
    final before = _cutout;
    await _show(on, _stencil, onProgress);
    if (full && _cutout != before) fillStop(0);
  }

  Future<void> _show(
    bool cutout,
    StencilStyle? style, [
    void Function(double)? onProgress,
  ]) async {
    final original = _original;
    if (original == null || (cutout, style) == (_cutout, _stencil)) return;
    // Any stencil without the background is made from the cut out picture.
    for (final step in {(cutout, null), (cutout, style)}) {
      if (step == (false, null) || _versions.containsKey(step)) continue;
      final from = cutout ? _versions[(true, null)] ?? original : original;
      final made = step.$2 == null
          ? await original.withoutBackground(onProgress ?? (_) {})
          : await from.toStencil(step.$2!);
      if (original != _original) return made.dispose();
      _versions[step] = made;
    }
    final (x, y) = (artDx, artDy);
    final (middleX, middleY) = (_dx == 0, _dy == 0);
    _stencil = style;
    _cutout = cutout;
    _plan = _newPlan();
    _artW = _plan!.snapW(boxW) / _boxPerW;
    // The picture stays in place, unless its drawing was in the middle.
    final b = _drawing(_artW);
    _dx = middleX ? 0 : x + (b.left + b.right) / 2;
    _dy = middleY ? 0 : y + (b.top + b.bottom) / 2;
    _clampOffset();
    notifyListeners();
  }

  void setSheet(Sheet sheet) {
    final wasSingle = count == 1;
    _sheet = sheet;
    if (_art != null) {
      _plan = _newPlan();
      // On one sheet people expect the art to fit the new paper. On several,
      // the printed size is the decision they made, so that is what stays.
      _artW = wasSingle
          ? _plan!.stops.first.artW / _boxPerW
          : _plan!.snapW(boxW) / _boxPerW;
      _clampOffset();
    }
    notifyListeners();
  }

  void resize(double width) {
    if (_plan == null) return;
    _artW = _plan!.snapW(width * _boxPerW) / _boxPerW;
    _clampOffset();
    notifyListeners();
  }

  /// The nearest width to [width] that fits on the sheets.
  double clampW(double width) => _plan!.clampW(width * _boxPerW) / _boxPerW;

  GridPlan _newPlan() {
    final b = _drawing(1);
    return GridPlan(_sheet, (b.right - b.left) / (b.bottom - b.top));
  }

  bool fills(int index) =>
      (boxW - _plan!.stops[index].artW).abs() < 1e-6 * boxW;

  void fillStop(int index) {
    if (_plan == null) return;
    _artW = _plan!.stops[index].artW / _boxPerW;
    _clampOffset();
    notifyListeners();
  }

  double _turnFrom = 0, _turnW = 0;
  bool _turnSingle = false, _turnFull = false;

  void startTurn() {
    if (_plan == null) return;
    _turnFrom = _angle;
    _turnW = _artW;
    _turnSingle = count == 1;
    _turnFull = _turnSingle && fills(0);
  }

  /// Turns the art by [degrees] from where [startTurn] found it. It catches on
  /// every eighth of a turn.
  ///
  /// The art keeps its printed size and gets more sheets when it needs them.
  /// On a single sheet it stays on that sheet instead.
  void turnBy(double degrees) {
    if (_plan == null) return;
    final free = _turnFrom + degrees;
    final eighth = (free / 45).roundToDouble() * 45;
    _turnTo((free - eighth).abs() < 3 ? eighth : (free * 10).round() / 10);
  }

  void _turnTo(double angle) {
    _angle = angle;
    _plan = _newPlan();
    final most = _turnSingle ? _plan!.stops.first.artW : _plan!.maxW;
    _artW = math.min(_turnW, most / _boxPerW);
    _clampOffset();
    notifyListeners();
  }

  /// After a quarter turn on one sheet, the paper turns along with the art.
  void endTurn() {
    if (_plan == null || !_turnSingle || _angle % 90 != 0) return;
    final (w, h) = box;
    if ((w > h) != _sheet.landscape) {
      _sheet = _sheet.copyWith(landscape: w > h);
      _plan = _newPlan();
    }
    final most = _plan!.stops.first.artW / _boxPerW;
    _artW = _turnFull ? most : math.min(_turnW, most);
    _clampOffset();
    notifyListeners();
  }

  /// Goes on to the next upright or sideways position.
  void quarterTurn() {
    if (_plan == null) return;
    startTurn();
    _turnTo(((_angle + 0.01) / 90).floorToDouble() * 90 + 90);
    endTurn();
  }

  /// Slides the art within its sheets. The drawing can never leave them, so no
  /// part of it can go missing from the print.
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

  (double, double) get _rooms {
    final (w, h) = box;
    return (_room(cols * _sheet.cellW - w), _room(rows * _sheet.cellH - h));
  }

  static double _room(double slack) => slack > 0 ? slack / 2 : 0;

  /// Where the middle of the drawing is, from the middle of the sheets.
  double get dx => _dx;
  double get dy => _dy;

  /// The same for the middle of the whole picture. They differ when one side
  /// has more blank paper.
  double get artDx {
    final b = _drawing(_artW);
    return _dx - (b.left + b.right) / 2;
  }

  double get artDy {
    final b = _drawing(_artW);
    return _dy - (b.top + b.bottom) / 2;
  }

  @override
  void dispose() {
    _original?.dispose();
    for (final s in _versions.values) {
      s.dispose();
    }
    super.dispose();
  }
}
