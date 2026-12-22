import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'board.dart';
import 'board_painter.dart';
import 'glide.dart';

/// Shows the sheets and handles touch.
///
/// Two fingers or a mouse wheel change the printed size, one finger or a mouse
/// drag slides the art, which snaps to the middle. Twisting is ignored, so the
/// art always stays upright.
class BoardView extends StatefulWidget {
  const BoardView({super.key, required this.board, required this.padding});

  final Board board;

  /// Space kept free for the controls.
  final EdgeInsets padding;

  @override
  State<BoardView> createState() => BoardViewState();
}

class BoardViewState extends State<BoardView>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _repaint = _Repaint();
  Duration _last = Duration.zero;

  final _cols = Glide(1), _rows = Glide(1);
  final _artW = Glide(0), _artH = Glide(0);
  final _dx = Glide(0), _dy = Glide(0);
  Object? _shownArt;

  int _fingers = 0;
  bool _pinched = false;
  bool _moving = false;
  double _startW = 0;
  int _count = 1;
  bool _reduceMotion = false;

  Board get _board => widget.board;

  /// What is on screen right now. Tests use it to follow the animation.
  @visibleForTesting
  BoardFrame get frame => BoardFrame(
    sheet: _board.sheet,
    cols: _cols.value,
    rows: _rows.value,
    artW: _artW.value,
    artH: _artH.value,
    dx: _dx.value,
    dy: _dy.value,
  );

  @override
  void initState() {
    super.initState();
    _board.addListener(_retarget);
    _retarget();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
  }

  @override
  void dispose() {
    _board.removeListener(_retarget);
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  void _retarget() {
    _cols.target = _board.cols.toDouble();
    _rows.target = _board.rows.toDouble();
    _artW.target = _board.artW;
    _artH.target = _board.artH;
    _dx.target = _board.dx;
    _dy.target = _board.dy;

    final newArt = !identical(_shownArt, _board.art);
    if (newArt || _reduceMotion) {
      for (final g in [_cols, _rows, _artW, _artH, _dx, _dy]) {
        g.jump();
      }
    }
    if (newArt) {
      _shownArt = _board.art;
      if (mounted) setState(() {});
    }
    if (_board.count != _count) {
      _count = _board.count;
      HapticFeedback.selectionClick();
    }
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
    _repaint.ping();
  }

  void _tick(Duration now) {
    // Capped so a dropped frame slows the motion instead of skipping it.
    final dt = math.min((now - _last).inMicroseconds / 1e6, 1 / 30);
    _last = now;
    // Under the fingers the art follows almost directly; sheets always glide.
    final artStiffness = _fingers > 0 ? 45.0 : 14.0;
    _cols.tick(dt, 11);
    _rows.tick(dt, 11);
    for (final g in [_artW, _artH, _dx, _dy]) {
      g.tick(dt, artStiffness);
    }
    if (_cols.settled(0.0005) &&
        _rows.settled(0.0005) &&
        [_artW, _artH, _dx, _dy].every((g) => g.settled(0.02))) {
      for (final g in [_cols, _rows, _artW, _artH, _dx, _dy]) {
        g.jump();
      }
      _ticker.stop();
    }
    _repaint.ping();
  }

  void _fingersChanged(int change) {
    _fingers = math.max(0, _fingers + change);
    if (_fingers == 0) {
      _pinched = false;
      _moving = false;
      _repaint.ping();
    }
    if (_fingers > 1) _pinched = true;
  }

  // The size being scrolled to. Kept apart from the board's own size, which
  // sticks to full sheets and would swallow the small steps of a trackpad.
  double _wheelW = 0;
  double _wheelResult = 0;

  /// Browsers report a wheel notch in page pixels, but outside macOS Flutter
  /// takes them for screen pixels, so display scaling would weaken the wheel.
  double get _wheelScale =>
      kIsWeb && defaultTargetPlatform != TargetPlatform.macOS
      ? MediaQuery.devicePixelRatioOf(context)
      : 1;

  void _onSignal(PointerSignalEvent event) {
    final zoom = switch (event) {
      PointerScrollEvent e => math.exp(
        -(e.scrollDelta.dy * _wheelScale).clamp(-400, 400) / 700,
      ),
      PointerScaleEvent e => e.scale,
      _ => null,
    };
    if (zoom == null || _board.plan == null) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final plan = _board.plan!;
      if (_wheelResult != _board.artW) _wheelW = _board.artW;
      _wheelW = plan.clampW(_wheelW * zoom);
      _board.resize(_wheelW);
      _wheelResult = _board.artW;
    });
  }

  /// How close to the middle the art snaps, in screen pixels.
  static const _snapPixels = 14.0;

  void _onScaleUpdate(ScaleUpdateDetails d, Size area) {
    if (d.pointerCount >= 2) {
      _board.resize(_startW * d.scale);
    } else if (!_pinched) {
      // Lifting one finger after a pinch must not nudge the art.
      final k = frame.scaleIn(area);
      final wasX = _board.dx == 0, wasY = _board.dy == 0;
      _moving = true;
      _board.moveBy(
        d.focalPointDelta.dx / k,
        d.focalPointDelta.dy / k,
        snap: _snapPixels / k,
      );
      if ((!wasX && _board.dx == 0) || (!wasY && _board.dy == 0)) {
        HapticFeedback.selectionClick();
      }
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final area = widget.padding.deflateRect(Offset.zero & box.biggest);
      return Listener(
        onPointerSignal: _onSignal,
        onPointerDown: (_) => _fingersChanged(1),
        onPointerUp: (_) => _fingersChanged(-1),
        onPointerCancel: (_) => _fingersChanged(-1),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onScaleStart: (_) {
            _startW = _board.artW;
            _board.startMove();
          },
          onScaleUpdate: (d) => _onScaleUpdate(d, area.size),
          child: ListenableBuilder(
            listenable: _board,
            builder: (context, child) => Semantics(
              image: true,
              label: _board.art == null
                  ? 'Empty ${_board.sheet.paper.name} sheet'
                  : 'Your art on ${_board.count} ${_board.sheet.paper.name} sheets, '
                        '${_board.cols} across and ${_board.rows} down',
              child: child,
            ),
            child: RepaintBoundary(
              child: CustomPaint(
                size: Size.infinite,
                painter: BoardPainter(
                  frame: () => frame,
                  guides: () => (
                    _moving && _board.centeredX,
                    _moving && _board.centeredY,
                  ),
                  area: area,
                  image: _board.art?.preview,
                  repaint: _repaint,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _Repaint extends ChangeNotifier {
  void ping() => notifyListeners();
}
