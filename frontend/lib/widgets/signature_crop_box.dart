import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/defensys_tokens.dart';

/// Direct image cropping with draggable edges, corners and a movable selection.
class SignatureCropBox extends StatefulWidget {
  const SignatureCropBox({
    super.key,
    required this.image,
    required this.selection,
    required this.onChanged,
    required this.maxHeight,
  });
  final ui.Image image;
  final Rect selection;
  final ValueChanged<Rect> onChanged;
  final double maxHeight;

  @override
  State<SignatureCropBox> createState() => _SignatureCropBoxState();
}

class _SignatureCropBoxState extends State<SignatureCropBox> {
  final _moveFocus = FocusNode();
  final _handleFocus = List.generate(8, (_) => FocusNode());
  Size _size = Size.zero;
  double get _minimumWidth => math.min(.08, 16 / _size.width);
  double get _minimumHeight => math.min(.08, 16 / _size.height);
  Offset? _origin;
  Rect? _original;

  static const _handles = [
    Alignment.topLeft,
    Alignment.topCenter,
    Alignment.topRight,
    Alignment.centerLeft,
    Alignment.centerRight,
    Alignment.bottomLeft,
    Alignment.bottomCenter,
    Alignment.bottomRight,
  ];
  static const _labels = [
    'top left corner',
    'top edge',
    'top right corner',
    'left edge',
    'right edge',
    'bottom left corner',
    'bottom edge',
    'bottom right corner',
  ];

  void _start(DragStartDetails details) {
    _origin = details.globalPosition;
    _original = widget.selection;
  }

  Offset _delta(Offset delta) =>
      Offset(delta.dx / _size.width, delta.dy / _size.height);

  void _move(Rect rect, Offset delta) {
    final dx = delta.dx.clamp(-rect.left, 1 - rect.right);
    final dy = delta.dy.clamp(-rect.top, 1 - rect.bottom);
    widget.onChanged(rect.shift(Offset(dx, dy)));
  }

  void _resize(Rect rect, Alignment edge, Offset delta) {
    final minWidth = _minimumWidth;
    final minHeight = _minimumHeight;
    widget.onChanged(
      Rect.fromLTRB(
        edge.x == -1
            ? (rect.left + delta.dx).clamp(0, rect.right - minWidth)
            : rect.left,
        edge.y == -1
            ? (rect.top + delta.dy).clamp(0, rect.bottom - minHeight)
            : rect.top,
        edge.x == 1
            ? (rect.right + delta.dx).clamp(rect.left + minWidth, 1)
            : rect.right,
        edge.y == 1
            ? (rect.bottom + delta.dy).clamp(rect.top + minHeight, 1)
            : rect.bottom,
      ),
    );
  }

  KeyEventResult _key(KeyEvent event, {Alignment? edge}) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final step = HardwareKeyboard.instance.isShiftPressed ? .03 : .005;
    final delta = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => Offset(-step, 0),
      LogicalKeyboardKey.arrowRight => Offset(step, 0),
      LogicalKeyboardKey.arrowUp => Offset(0, -step),
      LogicalKeyboardKey.arrowDown => Offset(0, step),
      _ => null,
    };
    if (delta == null) return KeyEventResult.ignored;
    if (edge == null) {
      _move(widget.selection, delta);
    } else {
      _resize(widget.selection, edge, delta);
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _moveFocus.dispose();
    for (final focus in _handleFocus) {
      focus.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = math.min(
        (constraints.maxWidth - 32) / widget.image.width,
        widget.maxHeight / widget.image.height,
      );
      _size = Size(widget.image.width * scale, widget.image.height * scale);
      final crop = Rect.fromLTRB(
        widget.selection.left * _size.width,
        widget.selection.top * _size.height,
        widget.selection.right * _size.width,
        widget.selection.bottom * _size.height,
      );
      return Center(
        child: SizedBox.fromSize(
          size: Size(_size.width + 32, _size.height + 32),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 16,
                top: 16,
                width: _size.width,
                height: _size.height,
                child: GestureDetector(
                  key: const ValueKey('signature-crop-canvas'),
                  dragStartBehavior: DragStartBehavior.down,
                  onPanStart: (details) {
                    _moveFocus.requestFocus();
                    _origin = Offset(
                      (details.localPosition.dx / _size.width).clamp(0, 1),
                      (details.localPosition.dy / _size.height).clamp(0, 1),
                    );
                  },
                  onPanUpdate: (details) {
                    final start = _origin;
                    if (start == null) return;
                    final end = Offset(
                      (details.localPosition.dx / _size.width).clamp(0, 1),
                      (details.localPosition.dy / _size.height).clamp(0, 1),
                    );
                    final rect = Rect.fromPoints(start, end);
                    if (rect.width >= _minimumWidth &&
                        rect.height >= _minimumHeight) {
                      widget.onChanged(rect);
                    }
                  },
                  child: CustomPaint(
                    painter: _CropPainter(widget.image, widget.selection),
                  ),
                ),
              ),
              Positioned.fromRect(
                rect: crop.shift(const Offset(16, 16)),
                child: Semantics(
                  label: 'Move crop selection',
                  hint: 'Drag to move, or use arrow keys.',
                  child: Focus(
                    key: const ValueKey('signature-crop-selection'),
                    focusNode: _moveFocus,
                    onFocusChange: (_) => setState(() {}),
                    onKeyEvent: (_, event) => _key(event),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.move,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        dragStartBehavior: DragStartBehavior.down,
                        onTap: () => _moveFocus.requestFocus(),
                        onPanStart: (details) {
                          _moveFocus.requestFocus();
                          _start(details);
                        },
                        onPanUpdate: (details) {
                          if (_origin != null && _original != null) {
                            _move(
                              _original!,
                              _delta(details.globalPosition - _origin!),
                            );
                          }
                        },
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: _moveFocus.hasFocus
                                ? Border.all(
                                    color: DefensysTokens.maroon,
                                    width: 3,
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              for (var i = 0; i < _handles.length; i++)
                Positioned(
                  left: crop.left + (1 + _handles[i].x) * crop.width / 2,
                  top: crop.top + (1 + _handles[i].y) * crop.height / 2,
                  width: 32,
                  height: 32,
                  child: Semantics(
                    button: true,
                    label: 'Resize ${_labels[i]}',
                    hint: 'Drag or use arrow keys.',
                    child: Focus(
                      key: ValueKey('signature-crop-handle-$i'),
                      focusNode: _handleFocus[i],
                      onFocusChange: (_) => setState(() {}),
                      onKeyEvent: (_, event) => _key(event, edge: _handles[i]),
                      child: MouseRegion(
                        cursor: _handles[i].x == 0
                            ? SystemMouseCursors.resizeUpDown
                            : _handles[i].y == 0
                            ? SystemMouseCursors.resizeLeftRight
                            : _handles[i].x == _handles[i].y
                            ? SystemMouseCursors.resizeUpLeftDownRight
                            : SystemMouseCursors.resizeUpRightDownLeft,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          dragStartBehavior: DragStartBehavior.down,
                          onTap: () => _handleFocus[i].requestFocus(),
                          onPanStart: (details) {
                            _handleFocus[i].requestFocus();
                            _start(details);
                          },
                          onPanUpdate: (details) {
                            if (_origin != null && _original != null) {
                              _resize(
                                _original!,
                                _handles[i],
                                _delta(details.globalPosition - _origin!),
                              );
                            }
                          },
                          child: Center(
                            child: Container(
                              width: _handleFocus[i].hasFocus ? 14 : 10,
                              height: _handleFocus[i].hasFocus ? 14 : 10,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                border: Border.all(
                                  color: DefensysTokens.maroon,
                                  width: 2,
                                ),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.image, this.selection);
  final ui.Image image;
  final Rect selection;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
    final crop = Rect.fromLTRB(
      selection.left * size.width,
      selection.top * size.height,
      selection.right * size.width,
      selection.bottom * size.height,
    );
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(crop),
      Paint()..color = const Color(0x88000000),
    );
    canvas.drawRect(
      crop.deflate(.75),
      Paint()
        ..color = DefensysTokens.maroon
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    final guide = Paint()
      ..color = const Color(0x55FFFFFF)
      ..strokeWidth = 1;
    for (var i = 1; i <= 2; i++) {
      canvas.drawLine(
        Offset(crop.left + crop.width * i / 3, crop.top),
        Offset(crop.left + crop.width * i / 3, crop.bottom),
        guide,
      );
      canvas.drawLine(
        Offset(crop.left, crop.top + crop.height * i / 3),
        Offset(crop.right, crop.top + crop.height * i / 3),
        guide,
      );
    }
  }

  @override
  bool shouldRepaint(_CropPainter oldDelegate) =>
      oldDelegate.image != image || oldDelegate.selection != selection;
}
