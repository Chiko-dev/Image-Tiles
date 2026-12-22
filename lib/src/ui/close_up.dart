import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../engine/sharpen.dart';
import 'artwork.dart';
import 'board.dart';
import 'theme.dart';

/// A magnified piece of the art as it will print, before and after sharpening.
/// On the whole picture the difference is too small to see on a screen.
class CloseUp extends StatefulWidget {
  const CloseUp({super.key, required this.board});

  final Board board;

  @override
  State<CloseUp> createState() => _CloseUpState();
}

class _CloseUpState extends State<CloseUp> {
  Artwork? _art;
  Detail? _detail;
  ui.Image? _before;
  ui.Image? _after;
  (double, double)? _shown;
  bool _working = false;

  @override
  void initState() {
    super.initState();
    widget.board.addListener(_update);
    unawaited(_update());
  }

  @override
  void dispose() {
    widget.board.removeListener(_update);
    _before?.dispose();
    _after?.dispose();
    super.dispose();
  }

  /// Draws the latest setting, skipping any that went by in the meantime.
  Future<void> _update() async {
    if (_working) return;
    _working = true;
    try {
      while (mounted) {
        final board = widget.board;
        final art = board.art;
        final factor = board.sharpenFactorNow;
        if (art == null || factor == null) return;
        final wanted = (factor, board.sharpen);
        if (art == _art && wanted == _shown) return;
        if (art != _art) {
          _detail = await art.detail();
          _art = art;
        }
        final before = await _render(_detail!, factor, null);
        final after = await _render(_detail!, factor, wanted.$2);
        if (!mounted) {
          before.dispose();
          after.dispose();
          return;
        }
        setState(() {
          _before?.dispose();
          _after?.dispose();
          _before = before;
          _after = after;
          _shown = wanted;
        });
      }
    } on Object {
      // Without a close-up the slider still works.
    } finally {
      _working = false;
    }
  }

  /// A null [strength] shows the art as a printer enlarges it by itself.
  static Future<ui.Image> _render(Detail d, double factor, double? strength) {
    final s = Sharpener(
      d.rgba,
      d.side,
      d.side,
      factor: factor,
      strength: strength ?? 0,
    );
    final n = s.channels;
    final row = Uint8List(s.width * n);
    final rgba = Uint8List(s.width * s.height * 4);
    for (var y = 0, o = 0; y < s.height; y++) {
      s.writeRow(y, row, 0);
      for (var x = 0; x < s.width; x++) {
        rgba[o++] = row[x * n];
        rgba[o++] = row[x * n + (n == 3 ? 1 : 0)];
        rgba[o++] = row[x * n + (n == 3 ? 2 : 0)];
        rgba[o++] = 255;
      }
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      s.width,
      s.height,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final side = math.min(200.0, (box.maxWidth - 36) / 2);
      return DecoratedBox(
        decoration: BoxDecoration(
          color: Tint.panel,
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 24)],
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _side('Original', _before, side),
              const SizedBox(width: 12),
              _side('Sharpened', _after, side),
            ],
          ),
        ),
      );
    },
  );

  Widget _side(String label, ui.Image? image, double side) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox.square(
          dimension: side,
          child: image == null
              ? const ColoredBox(color: Tint.line)
              : RawImage(
                  image: image,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.medium,
                ),
        ),
      ),
      const SizedBox(height: 6),
      Text(label, style: const TextStyle(color: Tint.muted, fontSize: 13)),
    ],
  );
}
