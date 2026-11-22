import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../theme/defensys_tokens.dart';
import 'shadcn/defensys_shadcn_scope.dart';
import 'signature_crop_box.dart';

const maxSignatureBytes = 2 * 1024 * 1024;

/// Checks both the picker name and file header before opening the decoder.
String? signatureUploadError(Uint8List bytes, String filename) {
  if (bytes.length > maxSignatureBytes) {
    return 'Signature image must be 2 MB or smaller.';
  }
  final extension = filename.split('.').last.toLowerCase();
  final png =
      bytes.length >= 8 &&
      bytes[0] == 137 &&
      bytes[1] == 80 &&
      bytes[2] == 78 &&
      bytes[3] == 71 &&
      bytes[4] == 13 &&
      bytes[5] == 10 &&
      bytes[6] == 26 &&
      bytes[7] == 10;
  final jpeg =
      bytes.length >= 3 &&
      bytes[0] == 255 &&
      bytes[1] == 216 &&
      bytes[2] == 255;
  if (!((extension == 'png' && png) ||
      ((extension == 'jpg' || extension == 'jpeg') && jpeg))) {
    return 'Upload a valid PNG or JPG signature image.';
  }
  return null;
}

/// Crop in image coordinates; the preview and export use the same source rect.
class SignatureCropDialog extends StatefulWidget {
  const SignatureCropDialog({super.key, required this.bytes});
  final Uint8List bytes;

  @override
  State<SignatureCropDialog> createState() => _SignatureCropDialogState();
}

class _SignatureCropDialogState extends State<SignatureCropDialog> {
  ui.Image? _image;
  Rect _selection = const Rect.fromLTRB(0, 0, 1, 1);
  bool _reviewing = false, _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    try {
      // Bound the working bitmap while retaining ample resolution for PDFs.
      final buffer = await ui.ImmutableBuffer.fromUint8List(widget.bytes);
      final codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (width, height) {
          final scale = math.min(1.0, 2048 / math.max(width, height));
          return ui.TargetImageSize(
            width: math.max(1, (width * scale).round()),
            height: math.max(1, (height * scale).round()),
          );
        },
      );
      try {
        final image = (await codec.getNextFrame()).image;
        if (!mounted) {
          image.dispose();
          return;
        }
        setState(() => _image = image);
      } finally {
        codec.dispose();
      }
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = 'Could not read this image. Choose another PNG or JPG.',
        );
      }
    }
  }

  void _select(Rect selection) => setState(() => _selection = selection);

  Rect get _source {
    final image = _image!;
    final left = (_selection.left * image.width).floor();
    final top = (_selection.top * image.height).floor();
    final right = (_selection.right * image.width).ceil().clamp(
      left + 1,
      image.width,
    );
    final bottom = (_selection.bottom * image.height).ceil().clamp(
      top + 1,
      image.height,
    );
    return Rect.fromLTRB(
      left.toDouble(),
      top.toDouble(),
      right.toDouble(),
      bottom.toDouble(),
    );
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final source = _source;
      final scale = math.min(
        1.0,
        math.min(1200 / source.width, 600 / source.height),
      );
      final width = math.max(1, (source.width * scale).round());
      final height = math.max(1, (source.height * scale).round());
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        _image!,
        source,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      try {
        final cropped = await picture.toImage(width, height);
        try {
          final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
          if (!mounted) return;
          if (data == null || data.lengthInBytes > maxSignatureBytes) {
            setState(
              () => _error =
                  'This crop is too large. Crop closer around your signature.',
            );
          } else {
            Navigator.pop(context, data.buffer.asUint8List());
          }
        } finally {
          cropped.dispose();
        }
      } finally {
        picture.dispose();
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not prepare this crop. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DefensysShadcnScope(
    maroonActions: true,
    neutralActionText: true,
    child: PopScope(
      canPop: !_busy,
      child: ShadDialog(
        closeIcon: Tooltip(
          message: 'Close crop',
          child: ShadButton.ghost(
            enabled: !_busy,
            width: 28,
            height: 28,
            padding: EdgeInsets.zero,
            foregroundColor: DefensysTokens.textSecondaryOf(context),
            onPressed: () => Navigator.pop(context),
            child: const Icon(Icons.close, size: 18),
          ),
        ),
        constraints: const BoxConstraints(maxWidth: 680),
        gap: 16,
        titleTextAlign: TextAlign.start,
        descriptionTextAlign: TextAlign.start,
        titleStyle: TextStyle(
          fontFamily: DefensysTokens.fontFamilyInter,
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: DefensysTokens.textPrimaryOf(context),
        ),
        descriptionStyle: TextStyle(
          fontFamily: DefensysTokens.fontFamilyInter,
          fontSize: 13,
          color: DefensysTokens.textSecondaryOf(context),
        ),
        title: Text(
          _reviewing ? 'Review your signature' : 'Crop your signature',
        ),
        description: Text(
          _reviewing
              ? 'Make sure only your signature is visible.'
              : 'Drag the corners to crop. Drag inside to move.',
        ),
        actions: [
          if (_image != null) ...[
            ShadButton.ghost(
              enabled: !_busy,
              onPressed: () {
                if (_reviewing) {
                  setState(() {
                    _reviewing = false;
                    _error = null;
                  });
                } else {
                  _select(const Rect.fromLTRB(0, 0, 1, 1));
                }
              },
              child: Text(_reviewing ? 'Adjust crop' : 'Reset crop'),
            ),
            ShadButton(
              enabled: !_busy,
              onPressed: _reviewing
                  ? _save
                  : () => setState(() => _reviewing = true),
              child: Text(
                _busy
                    ? 'Preparing…'
                    : _reviewing
                    ? 'Save signature'
                    : 'Review signature',
              ),
            ),
          ],
        ],
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_image == null && _error == null)
                const SizedBox(
                  height: 180,
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_image != null && _reviewing)
                Container(
                  key: const ValueKey('signature-crop-preview'),
                  height: 180,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(
                      DefensysTokens.radiusMd,
                    ),
                    border: Border.all(color: DefensysTokens.borderOf(context)),
                  ),
                  padding: const EdgeInsets.all(24),
                  child: CustomPaint(
                    painter: _SignaturePreviewPainter(_image!, _source),
                  ),
                )
              else if (_image != null) ...[
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: DefensysTokens.backgroundOf(context),
                    border: Border.all(color: DefensysTokens.borderOf(context)),
                    borderRadius: BorderRadius.circular(
                      DefensysTokens.radiusMd,
                    ),
                  ),
                  child: SignatureCropBox(
                    image: _image!,
                    selection: _selection,
                    onChanged: _select,
                    maxHeight: (MediaQuery.sizeOf(context).height * .52).clamp(
                      180,
                      440,
                    ),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

class _SignaturePreviewPainter extends CustomPainter {
  _SignaturePreviewPainter(this.image, this.source);
  final ui.Image image;
  final Rect source;
  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(
      size.width / source.width,
      size.height / source.height,
    );
    final target = Size(source.width * scale, source.height * scale);
    final destination = Rect.fromLTWH(
      (size.width - target.width) / 2,
      (size.height - target.height) / 2,
      target.width,
      target.height,
    );
    canvas.drawImageRect(
      image,
      source,
      destination,
      Paint()..filterQuality = FilterQuality.high,
    );
  }

  @override
  bool shouldRepaint(_SignaturePreviewPainter oldDelegate) =>
      oldDelegate.image != image || oldDelegate.source != source;
}
