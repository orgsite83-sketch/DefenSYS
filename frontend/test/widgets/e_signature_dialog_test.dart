import 'dart:convert';
import 'dart:ui' as ui;

import 'package:defensys/screens/web/faculty/e_signature_upload_dialog.dart';
import 'package:defensys/services/auth_provider.dart';
import 'package:defensys/services/authenticated_client.dart';
import 'package:defensys/services/e_signature_provider.dart';
import 'package:defensys/widgets/signature_draw_dialog.dart';
import 'package:defensys/widgets/signature_crop_dialog.dart';
import 'package:defensys/widgets/signature_crop_box.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/pump_app.dart';
import '../helpers/capture_preview.dart';

final _image = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
Uint8List _savedImage = _image;

Future<Uint8List> _signatureFixture({bool document = false}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  if (document) {
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 600, 800),
      Paint()..color = Colors.white,
    );
    canvas.drawRect(
      const Rect.fromLTWH(80, 50, 270, 12),
      Paint()..color = const Color(0xFF343434),
    );
    for (var i = 0; i < 15; i++) {
      canvas.drawRect(
        Rect.fromLTWH(80, 100 + i * 28, i.isEven ? 440 : 320, 3),
        Paint()..color = const Color(0xFFB0B0B0),
      );
    }
  }
  canvas.save();
  canvas.translate(80, document ? 600 : 40);
  final path = Path()
    ..moveTo(40, 80)
    ..cubicTo(110, -30, 120, 5, 73, 90)
    ..cubicTo(47, 135, 150, 35, 170, 54)
    ..cubicTo(190, 80, 150, 100, 177, 58)
    ..cubicTo(204, 12, 216, 52, 192, 78)
    ..cubicTo(255, 20, 230, 100, 281, 52)
    ..cubicTo(310, 15, 315, 91, 350, 52)
    ..cubicTo(365, 37, 378, 52, 420, 40)
    ..moveTo(70, 104)
    ..quadraticBezierTo(250, 73, 405, 82);
  canvas.drawPath(
    path,
    Paint()
      ..color = const Color(0xFF192234)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round,
  );
  canvas.restore();
  final picture = recorder.endRecording();
  final image = await picture.toImage(600, document ? 800 : 200);
  final bytes = (await image.toByteData(
    format: ui.ImageByteFormat.png,
  ))!.buffer.asUint8List();
  image.dispose();
  picture.dispose();
  return bytes;
}

class _Auth extends AuthNotifier {
  _Auth(this.hasSignature);
  final bool hasSignature;

  @override
  AuthState build() => AuthState(
    isRestoring: false,
    user: {
      'id': 1,
      'name': 'Test Faculty',
      'role': 'faculty',
      'e_signature': hasSignature ? '/signature.png' : null,
    },
  );
}

class _Files implements AuthenticatedHttpClient {
  Uint8List bytes = _savedImage;
  final requests = <String>[];

  @override
  Future<Uint8List> fetchAuthenticatedFile(String fileRef) async {
    requests.add(fileRef);
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Signatures extends ESignatureService {
  _Signatures(this.providerRef, this.files) : super(providerRef);
  final Ref providerRef;
  final _Files files;
  final uploads = <(Uint8List, String)>[];
  bool succeed = true;

  @override
  Future<bool> uploadSignature(Uint8List bytes, String filename) async {
    uploads.add((bytes, filename));
    if (!succeed) return false;
    files.bytes = bytes;
    providerRef.read(authProvider.notifier).updateCurrentUser({
      ...providerRef.read(authProvider).user!,
      'e_signature': '/signature.png',
    });
    return true;
  }
}

class _Picker extends FilePicker {
  FilePickerResult? result;
  bool requestedBytes = false;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    requestedBytes = withData;
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List documentImage;
  setUpAll(() async {
    _savedImage = await _signatureFixture();
    documentImage = await _signatureFixture(document: true);
  });
  late _Files files;
  late _Signatures signatures;
  setUp(() => FilePicker.platform = _Picker());

  Finder elevatedButton(String label) => find
      .ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate((widget) => widget is ElevatedButton),
      )
      .first;

  Future<void> pumpDialog(
    WidgetTester tester, {
    bool hasSignature = false,
    double width = 900,
    bool dark = false,
  }) async {
    await loadPreviewFonts(force: true);
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    files = _Files();
    await pumpDefensysWidget(
      tester,
      const ESignatureUploadDialog(),
      theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
      overrides: [
        authProvider.overrideWith(() => _Auth(hasSignature)),
        authenticatedHttpClientProvider.overrideWithValue(files),
        eSignatureProvider.overrideWith((ref) {
          signatures = _Signatures(ref, files);
          return signatures;
        }),
      ],
    );
    // Initialize the lazy service even when drawing is cancelled.
    ProviderScope.containerOf(
      tester.element(find.byType(ESignatureUploadDialog)),
    ).read(eSignatureProvider);
  }

  Future<void> drawAndSave(WidgetTester tester) async {
    await tester.tap(find.text('Draw signature'));
    await tester.pumpAndSettle();
    final pad = find.descendant(
      of: find.byType(SignatureDrawDialog),
      matching: find.byKey(const ValueKey('signature-drawing-pad')),
    );
    await tester.dragFrom(
      tester.getTopLeft(pad) + const Offset(30, 70),
      const Offset(110, 35),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.text('Save & Apply'));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('drawing saves a transparent PNG and refreshes the preview', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpDialog(tester);
    expect(find.text('Draw signature'), findsOneWidget);
    expect(find.text('Upload image'), findsOneWidget);
    await drawAndSave(tester);

    expect(signatures.uploads, hasLength(1));
    final (bytes, name) = signatures.uploads.single;
    expect(name, 'drawn_signature.png');
    expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(bytes);
      final image = (await codec.getNextFrame()).image;
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(pixels!.getUint8(3), 0);
      expect(
        List.generate(
          pixels.lengthInBytes ~/ 4,
          (i) => pixels.getUint8(i * 4 + 3),
        ).any((alpha) => alpha > 0),
        isTrue,
      );
      image.dispose();
      codec.dispose();
    });
    expect(files.requests, isEmpty);
    expect(
      find.bySemanticsLabel(RegExp('E-signature saved successfully')),
      findsOneWidget,
    );
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('Replace image'), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets(
    'clear and cancel preserve an existing signature on a narrow screen',
    (tester) async {
      await pumpDialog(tester, hasSignature: true, width: 360);
      await tester.tap(find.text('Draw signature'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final save = elevatedButton('Save & Apply');
      expect(tester.widget<ElevatedButton>(save).onPressed, isNull);
      final pad = find.descendant(
        of: find.byType(SignatureDrawDialog),
        matching: find.byKey(const ValueKey('signature-drawing-pad')),
      );
      await tester.dragFrom(
        tester.getTopLeft(pad) + const Offset(30, 70),
        const Offset(80, 35),
      );
      await tester.pump();
      expect(tester.widget<ElevatedButton>(save).onPressed, isNotNull);
      await tester.tap(find.text('Clear Pad'));
      await tester.pump();
      expect(tester.widget<ElevatedButton>(save).onPressed, isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(signatures.uploads, isEmpty);
      expect(find.text('Saved'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('failed drawing save leaves the old preview and permits retry', (
    tester,
  ) async {
    await pumpDialog(tester, hasSignature: true);
    signatures.succeed = false;
    await drawAndSave(tester);
    expect(signatures.uploads, hasLength(1));
    expect(
      find.textContaining('Could not save your signature.'),
      findsOneWidget,
    );
    expect(find.text('Saved'), findsOneWidget);
    expect(
      tester
          .widget<ShadButton>(
            find
                .ancestor(
                  of: find.text('Draw signature'),
                  matching: find.byType(ShadButton),
                )
                .first,
          )
          .enabled,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('upload requests bytes and cancellation re-enables the actions', (
    tester,
  ) async {
    final picker = _Picker();
    final oldPicker = FilePicker.platform;
    FilePicker.platform = picker;
    addTearDown(() => FilePicker.platform = oldPicker);
    await pumpDialog(tester);
    await tester.tap(find.text('Upload image'));
    await tester.pumpAndSettle();
    expect(picker.requestedBytes, isTrue);
    expect(signatures.uploads, isEmpty);
    picker.result = FilePickerResult([
      PlatformFile(name: 'signature.png', size: _image.length, bytes: _image),
    ]);
    await tester.tap(find.text('Upload image'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.text('Crop your signature'), findsOneWidget);
    expect(signatures.uploads, isEmpty);
    await tester.tap(find.text('Review signature'));
    await tester.pumpAndSettle();
    expect(find.text('Review your signature'), findsOneWidget);
    expect(signatures.uploads, isEmpty);
    await tester.runAsync(() async {
      await tester.tap(find.text('Save signature'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(signatures.uploads.single.$2, 'signature.png');
    expect(find.text('Saved'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<void> pick(
    WidgetTester tester,
    Uint8List bytes, {
    String name = 'signature.png',
  }) async {
    (FilePicker.platform as _Picker).result = FilePickerResult([
      PlatformFile(name: name, size: bytes.length, bytes: bytes),
    ]);
    await tester.tap(find.text('Replace image'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
  }

  testWidgets(
    'oversized and unsupported uploads preserve the saved signature',
    (tester) async {
      await pumpDialog(tester, hasSignature: true);
      await pick(tester, Uint8List(maxSignatureBytes + 1));
      expect(
        find.text('Signature image must be 2 MB or smaller.'),
        findsOneWidget,
      );
      expect(find.byType(SignatureCropDialog), findsNothing);
      await pick(tester, _image, name: 'document.gif');
      expect(
        find.text('Upload a valid PNG or JPG signature image.'),
        findsOneWidget,
      );
      expect(signatures.uploads, isEmpty);
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  testWidgets(
    'cancelling crop or a corrupt image preserves the saved signature',
    (tester) async {
      await pumpDialog(tester, hasSignature: true, width: 360);
      await pick(tester, _image);
      await tester.tap(find.byTooltip('Close crop'));
      await tester.pumpAndSettle();
      expect(signatures.uploads, isEmpty);
      expect(find.text('Saved'), findsOneWidget);
      await pick(
        tester,
        Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3]),
      );
      expect(find.textContaining('Could not read this image.'), findsOneWidget);
      expect(signatures.uploads, isEmpty);
      await tester.tap(find.byTooltip('Close crop'));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'crop removes surrounding content and keeps aspect ratio and transparency',
    (tester) async {
      late Uint8List source;
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawRect(
          const Rect.fromLTWH(0, 0, 100, 300),
          Paint()..color = Colors.red,
        );
        canvas.drawRect(
          const Rect.fromLTWH(200, 100, 200, 100),
          Paint()..color = Colors.black,
        );
        canvas.drawRect(
          const Rect.fromLTWH(500, 0, 100, 300),
          Paint()..color = Colors.blue,
        );
        final picture = recorder.endRecording();
        final image = await picture.toImage(600, 300);
        source = (await image.toByteData(
          format: ui.ImageByteFormat.png,
        ))!.buffer.asUint8List();
        image.dispose();
        picture.dispose();
      });
      await pumpDialog(tester, hasSignature: true);
      await pick(tester, source);
      final canvas = find.byKey(const ValueKey('signature-crop-canvas'));
      final size = tester.getSize(canvas);
      expect(size.width / size.height, closeTo(2, .01));
      await tester.drag(
        find.byKey(const ValueKey('signature-crop-handle-0')),
        Offset(size.width * .2, size.height * .2),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const ValueKey('signature-crop-handle-7')),
        Offset(-size.width * .2, -size.height * .2),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review signature'));
      await tester.pumpAndSettle();
      expect(signatures.uploads, isEmpty);
      await tester.runAsync(() async {
        await tester.tap(find.text('Save signature'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(signatures.uploads, hasLength(1));
      await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(
          signatures.uploads.single.$1,
        );
        final image = (await codec.getNextFrame()).image;
        expect(image.width, closeTo(360, 2));
        expect(image.height, closeTo(180, 2));
        final pixels = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        expect(pixels.getUint8(3), 0);
        final center =
            ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
        expect(pixels.getUint8(center + 3), 255);
        for (var i = 0; i < pixels.lengthInBytes; i += 4) {
          expect(
            pixels.getUint8(i),
            0,
            reason: 'red document content must be cropped out',
          );
          expect(
            pixels.getUint8(i + 2),
            0,
            reason: 'blue document content must be cropped out',
          );
        }
        image.dispose();
        codec.dispose();
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'selection can move, resize at an edge, stay in bounds, and reset',
    (tester) async {
      await pumpDialog(tester, hasSignature: true);
      await pick(tester, documentImage);
      final imageSize = tester.getSize(
        find.byKey(const ValueKey('signature-crop-canvas')),
      );
      await tester.drag(
        find.byKey(const ValueKey('signature-crop-handle-0')),
        Offset(imageSize.width * .2, imageSize.height * .2),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const ValueKey('signature-crop-handle-7')),
        Offset(-imageSize.width * .2, -imageSize.height * .2),
      );
      await tester.pumpAndSettle();
      Rect selection() => tester
          .widget<SignatureCropBox>(find.byType(SignatureCropBox))
          .selection;
      final before = selection();
      await tester.drag(
        find.byKey(const ValueKey('signature-crop-selection')),
        Offset(imageSize.width * .1, imageSize.height * .1),
      );
      await tester.pumpAndSettle();
      expect(selection().left, closeTo(before.left + .1, .001));
      expect(selection().width, closeTo(before.width, .001));
      expect(selection().height, closeTo(before.height, .001));
      await tester.drag(
        find.byKey(const ValueKey('signature-crop-handle-4')),
        Offset(imageSize.width, 0),
      );
      await tester.pumpAndSettle();
      expect(selection().right, 1);
      expect(selection().top, closeTo(before.top + .1, .001));
      await tester.drag(
        find.byKey(const ValueKey('signature-crop-selection')),
        Offset(-imageSize.width, -imageSize.height),
      );
      await tester.pumpAndSettle();
      expect(selection().left, 0);
      expect(selection().top, 0);
      await tester.tap(find.text('Reset crop'));
      await tester.pumpAndSettle();
      expect(selection(), const Rect.fromLTRB(0, 0, 1, 1));
      expect(signatures.uploads, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [360.0, 1000.0]) {
    for (final dark in [false, true]) {
      testWidgets('signature settings and crop fit width=$width dark=$dark', (
        tester,
      ) async {
        await pumpDialog(tester, hasSignature: true, width: width, dark: dark);
        final suffix = '${width.toInt()}-${dark ? 'dark' : 'light'}';
        await capturePreview(
          tester,
          find.byType(Scaffold),
          'signature-settings-$suffix',
          viewport: true,
        );
        await pick(tester, documentImage);
        expect(tester.takeException(), isNull);
        expect(find.byType(ShadSlider), findsNothing);
        final handle = find.byKey(const ValueKey('signature-crop-handle-0'));
        tester.widget<Focus>(handle).focusNode!.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(
          tester
              .widget<SignatureCropBox>(find.byType(SignatureCropBox))
              .selection
              .left,
          .005,
        );
        final size = tester.getSize(
          find.byKey(const ValueKey('signature-crop-canvas')),
        );
        await tester.drag(handle, Offset(size.width * .155, size.height * .72));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const ValueKey('signature-crop-handle-7')),
          Offset(-size.width * .12, -size.height * .08),
        );
        await tester.pumpAndSettle();
        await capturePreview(
          tester,
          find.byType(Scaffold).first,
          'signature-crop-$suffix',
          viewport: true,
        );
        await tester.tap(find.text('Review signature'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byType(Scaffold).first,
          'signature-review-$suffix',
          viewport: true,
        );
        await tester.tap(find.text('Adjust crop'));
        await tester.pumpAndSettle();
        expect(find.text('Crop your signature'), findsOneWidget);
      });
    }
  }
}
