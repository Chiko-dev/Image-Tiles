import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'board.dart';
import 'board_painter.dart';
import 'glide.dart';

/// Shows the sheets and handles touch.
///
/// Two fingers or a mouse wheel change the printed size, one finger or a mouse
/// drag slides the art, which snaps to the middle. A mouse can also drag its
/// sides to change the size. Only its corners turn it:
/// twisting two fingers is ignored, so a pinch never tilts the art.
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
  final _dx = Glide(0), _dy = Glide(0), _angle = Glide(0);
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
    angle: _angle.value,
    outline: _board.art?.outline,
    ink: _board.art?.ink,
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
    _dx.target = _board.artDx;
    _dy.target = _board.artDy;
    _angle.target = _board.angle;

    final newArt = !identical(_shownArt, _board.art);
    if (newArt || _reduceMotion) {
      for (final g in [_cols, _rows, _artW, _artH, _dx, _dy, _angle]) {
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
    for (final g in [_artW, _artH, _dx, _dy, _angle]) {
      g.tick(dt, artStiffness);
    }
    if (_cols.settled(0.0005) &&
        _rows.settled(0.0005) &&
        [_artW, _artH, _dx, _dy, _angle].every((g) => g.settled(0.02))) {
      for (final g in [_cols, _rows, _artW, _artH, _dx, _dy, _angle]) {
        g.jump();
      }
      _ticker.stop();
    }
    _repaint.ping();
  }

  // Turning ---------------------------------------------------------------

  /// Where a corner was pressed, or null.
  Offset? _corner;
  bool _turning = false;
  bool _overCorner = false;

  /// Where the corner handles and the drawing's middle are, for tests.
  @visibleForTesting
  List<Offset> get handles => frame.handles(_area);
  @visibleForTesting
  Offset get pivot => _pivot(_area);
  @visibleForTesting
  List<({Offset facing, Offset grip, List<Offset> line})> get sides =>
      frame.sides(_area);
  @visibleForTesting
  Rect get area => _area;
  Rect _area = Rect.zero;

  /// The drawing turns around its own middle.
  Offset _pivot(Rect area) =>
      frame.onScreen(Offset(_board.dx, _board.dy), area);

  // Dragging a side ---------------------------------------------------------

  /// Whether a mouse is in use. Fingers have the pinch, and would grab a side
  /// by accident when they mean to move the art.
  late bool _mouse = switch (defaultTargetPlatform) {
    TargetPlatform.windows ||
    TargetPlatform.macOS ||
    TargetPlatform.linux => true,
    _ => false,
  };

  /// Where a side was pressed, which way it faces, and how far it is from the
  /// middle of the drawing.
  ({Offset at, Offset facing, double reach})? _side;
  Offset? _overSide;

  /// The way the side under the mouse faces, or null.
  Offset? _sideAt(Offset at, Rect area) {
    if (_board.art == null || _isCorner(at, area)) return null;
    final sides = frame.sides(area);
    for (final s in sides) {
      if ((s.grip - at).distance < 18) return s.facing;
    }
    for (final s in sides) {
      if (s.line.any((p) => (p - at).distance < 7)) return s.facing;
    }
    return null;
  }

  void _dragSide(Offset to) {
    final side = _side!;
    final moved = to - side.at;
    final out = moved.dx * side.facing.dx + moved.dy * side.facing.dy;
    _board.resize(_startW * math.max(0.05, 1 + out / side.reach));
  }

  MouseCursor get _cursor {
    if (_overCorner) return SystemMouseCursors.click;
    final facing = _side?.facing ?? _overSide;
    if (facing == null) return MouseCursor.defer;
    return switch ((facing.direction / (math.pi / 4)).round() % 4) {
      0 => SystemMouseCursors.resizeLeftRight,
      1 => SystemMouseCursors.resizeUpLeftDownRight,
      2 => SystemMouseCursors.resizeUpDown,
      _ => SystemMouseCursors.resizeUpRightDownLeft,
    };
  }

  bool _isCorner(Offset at, Rect area) =>
      _board.art != null &&
      frame.handles(area).any((c) => (c - at).distance < 24);

  double _directionOf(Offset at, Rect area) {
    final from = at - _pivot(area);
    return math.atan2(from.dy, from.dx) * 180 / math.pi;
  }

  void _down(PointerDownEvent e, Rect area) {
    _fingersChanged(1);
    _corner = _fingers == 1 && _isCorner(e.localPosition, area)
        ? e.localPosition
        : null;
    _side = null;
    if (_mouse != (e.kind == PointerDeviceKind.mouse)) {
      setState(() => _mouse = !_mouse);
    }
    if (_fingers != 1 || !_mouse) return;
    final facing = _sideAt(e.localPosition, area);
    if (facing == null) return;
    final from = e.localPosition - _pivot(area);
    _side = (
      at: e.localPosition,
      facing: facing,
      reach: math.max(30, from.dx * facing.dx + from.dy * facing.dy),
    );
  }

  void _up(PointerUpEvent e) {
    // A tap on a corner, rather than a drag, makes a quarter turn.
    if (_corner != null && !_turning) _board.quarterTurn();
    _corner = null;
    _fingersChanged(-1);
  }

  void _endTurn() {
    if (!_turning) return;
    _turning = false;
    _board.endTurn();
  }

  void _fingersChanged(int change) {
    _fingers = math.max(0, _fingers + change);
    if (_fingers == 0) {
      _pinched = false;
      _moving = false;
      if (_side != null) setState(() => _side = null);
      _endTurn();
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
      if (_wheelResult != _board.artW) _wheelW = _board.artW;
      _wheelW = _board.clampW(_wheelW * zoom);
      _board.resize(_wheelW);
      _wheelResult = _board.artW;
    });
  }

  /// How close to the middle the art snaps, in screen pixels.
  static const _snapPixels = 14.0;

  void _onScaleStart(ScaleStartDetails d) {
    _startW = _board.artW;
    _board.startMove();
    if (d.pointerCount > 1) {
      _corner = null;
      _endTurn();
    }
  }

  void _onScaleUpdate(ScaleUpdateDetails d, Rect area) {
    final corner = _corner;
    if (corner != null && !_turning) {
      if ((d.localFocalPoint - corner).distance < 8) return;
      _turning = true;
      _board.startTurn();
    }
    if (_turning) {
      final was = _board.angle;
      _board.turnBy(
        (_directionOf(d.localFocalPoint, area) -
                    _directionOf(corner!, area) +
                    180) %
                360 -
            180,
      );
      final now = _board.angle;
      if (now != was && now % 45 == 0) HapticFeedback.selectionClick();
    } else if (_side != null) {
      _dragSide(d.localFocalPoint);
    } else if (d.pointerCount >= 2) {
      _board.resize(_startW * d.scale);
    } else if (!_pinched) {
      // Lifting one finger after a pinch must not nudge the art.
      final k = frame.scaleIn(area.size);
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
      _area = area;
      return Listener(
        onPointerSignal: _onSignal,
        onPointerDown: (e) => _down(e, area),
        onPointerUp: _up,
        onPointerCancel: (_) {
          _corner = null;
          _fingersChanged(-1);
        },
        onPointerHover: (e) {
          final over = _isCorner(e.localPosition, area);
          final side = _sideAt(e.localPosition, area);
          final mouse = e.kind == PointerDeviceKind.mouse;
          if (over != _overCorner || side != _overSide || mouse != _mouse) {
            setState(() {
              _overCorner = over;
              _overSide = side;
              _mouse = mouse;
            });
          }
        },
        child: MouseRegion(
          cursor: _cursor,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _onScaleStart,
            onScaleUpdate: (d) => _onScaleUpdate(d, area),
            child: ListenableBuilder(
              listenable: _board,
              builder: (context, child) => Semantics(
                image: true,
                label: _board.art == null
                    ? 'Empty ${_board.sheet.paper.name} sheet'
                    : 'Your art on ${_board.count} ${_board.sheet.paper.name} sheets, '
                          '${_board.cols} across and ${_board.rows} down',
                customSemanticsActions: _board.art == null
                    ? null
                    : {
                        const CustomSemanticsAction(label: 'Turn a quarter'):
                            _board.quarterTurn,
                      },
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
                    turning: () => _turning,
                    grips: () => _mouse,
                    repaint: _repaint,
                  ),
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
