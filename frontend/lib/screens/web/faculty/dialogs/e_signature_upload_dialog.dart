import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../services/auth_provider.dart';
import '../../../../services/authenticated_client.dart';
import '../../../../services/e_signature_provider.dart';
import '../../../../theme/defensys_tokens.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../../../widgets/shadcn/defensys_shadcn_scope.dart';
import '../../../../widgets/signature_crop_dialog.dart';
import '../../../../widgets/signature_draw_dialog.dart';

class ESignatureUploadDialog extends ConsumerStatefulWidget {
  const ESignatureUploadDialog({super.key});

  @override
  ConsumerState<ESignatureUploadDialog> createState() =>
      _ESignatureUploadDialogState();
}

class _ESignatureUploadDialogState
    extends ConsumerState<ESignatureUploadDialog> {
  bool _isLoading = false, _isFetchingSignature = false;
  bool _isUploading = false;
  Uint8List? _existingSignatureBytes;
  String? _errorMessage, _successMessage;

  @override
  void initState() {
    super.initState();
    _fetchExistingSignature();
  }

  Future<void> _fetchExistingSignature() async {
    final path = ref.read(authProvider).user?['e_signature']?.toString();
    if (path == null || path.isEmpty) return;
    setState(() => _isFetchingSignature = true);
    try {
      final bytes = await ref
          .read(authenticatedHttpClientProvider)
          .fetchAuthenticatedFile(path);
      if (mounted) setState(() => _existingSignatureBytes = bytes);
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorMessage =
              'Could not load your saved signature. Close and reopen to retry.',
        );
      }
    } finally {
      if (mounted) setState(() => _isFetchingSignature = false);
    }
  }

  void _begin() => setState(() {
    _isLoading = true;
    _errorMessage = null;
    _successMessage = null;
  });

  Future<void> _pickAndUpload() async {
    _begin();
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['png', 'jpg', 'jpeg'],
        withData: true,
        allowMultiple: false,
      );
      if (!mounted || result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      final error = file.size > maxSignatureBytes
          ? 'Signature image must be 2 MB or smaller.'
          : bytes == null
          ? 'Could not read this file. Please choose it again.'
          : signatureUploadError(bytes, file.name);
      if (error != null) {
        setState(() => _errorMessage = error);
        return;
      }
      final cropped = await showDialog<Uint8List>(
        context: context,
        barrierDismissible: false,
        builder: (_) => SignatureCropDialog(bytes: bytes!),
      );
      if (!mounted || cropped == null) return;
      await _uploadSignature(cropped, 'signature.png');
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorMessage =
              'Could not upload your signature. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _drawSignature() async {
    _begin();
    try {
      final bytes = await showDialog<Uint8List>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const SignatureDrawDialog(),
      );
      if (!mounted || bytes == null || bytes.isEmpty) return;
      await _uploadSignature(bytes, 'drawn_signature.png');
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorMessage =
              'Could not save your signature. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _uploadSignature(Uint8List bytes, String filename) async {
    final error = signatureUploadError(bytes, filename);
    if (error != null) {
      setState(() => _errorMessage = error);
      return;
    }
    final service = ref.read(eSignatureProvider);
    setState(() => _isUploading = true);
    late final bool success;
    try {
      success = await service.uploadSignature(bytes, filename);
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
    if (!mounted) return;
    if (success) {
      setState(() {
        _existingSignatureBytes = bytes;
        _successMessage = 'E-signature saved successfully.';
      });
    } else {
      setState(
        () => _errorMessage =
            service.uploadError ??
            'Could not save your signature. Please try again.',
      );
    }
  }

  Future<void> _deleteSignature() async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Remove E-Signature',
      message:
          'Remove your saved signature? You will need to draw or upload another before signing documents.',
      confirmLabel: 'Remove',
      cancelLabel: 'Cancel',
      destructive: true,
    );
    if (!mounted || confirmed != true) return;
    _begin();
    try {
      final success = await ref.read(eSignatureProvider).deleteSignature();
      if (!mounted) return;
      setState(() {
        if (success) {
          _existingSignatureBytes = null;
          _successMessage = 'E-signature removed successfully.';
        } else {
          _errorMessage = 'Could not remove your signature. Please try again.';
        }
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorMessage =
              'Could not remove your signature. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasSignature =
        ref.watch(authProvider).user?['e_signature']?.toString().isNotEmpty ==
        true;
    final enabled = !_isLoading && !_isFetchingSignature;
    final secondary = DefensysTokens.textSecondaryOf(context);
    return PopScope(
      canPop: !_isLoading,
      child: DefensysShadcnScope(
        maroonActions: true,
        neutralActionText: true,
        child: ShadDialog(
          constraints: const BoxConstraints(maxWidth: 440),
          gap: 16,
          title: const Text('Your signature'),
          titleTextAlign: TextAlign.start,
          descriptionTextAlign: TextAlign.start,
          titleStyle: TextStyle(
            fontFamily: DefensysTokens.fontFamilyInter,
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: DefensysTokens.textPrimaryOf(context),
          ),
          description: const Text('For reports and official minutes.'),
          descriptionStyle: TextStyle(
            fontFamily: DefensysTokens.fontFamilyInter,
            fontSize: 13,
            color: secondary,
          ),
          closeIcon: Tooltip(
            message: 'Close signature settings',
            child: ShadButton.ghost(
              width: 28,
              height: 28,
              padding: EdgeInsets.zero,
              foregroundColor: secondary,
              enabled: !_isLoading,
              onPressed: () => Navigator.pop(context),
              child: const Icon(Icons.close, size: 18),
            ),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  height: 160,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border.all(color: DefensysTokens.borderOf(context)),
                    borderRadius: BorderRadius.circular(
                      DefensysTokens.radiusMd,
                    ),
                  ),
                  child: _isFetchingSignature
                      ? const Center(child: CircularProgressIndicator())
                      : _existingSignatureBytes != null
                      ? Stack(
                          children: [
                            Positioned.fill(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Image.memory(
                                  _existingSignatureBytes!,
                                  fit: BoxFit.contain,
                                  semanticLabel: 'Saved signature',
                                  errorBuilder: (_, error, stack) =>
                                      const Center(
                                        child: Text(
                                          'Preview unavailable',
                                          style: TextStyle(
                                            color: DefensysTokens.textSecondary,
                                            fontFamily:
                                                DefensysTokens.fontFamilyInter,
                                          ),
                                        ),
                                      ),
                                ),
                              ),
                            ),
                            Positioned(
                              top: 10,
                              right: 12,
                              child: Semantics(
                                liveRegion: true,
                                label: _successMessage,
                                child: const Text(
                                  'Saved',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: DefensysTokens.textSecondary,
                                    fontFamily: DefensysTokens.fontFamilyInter,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        )
                      : Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.draw_outlined,
                                size: 24,
                                color: DefensysTokens.steelGrey,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                hasSignature
                                    ? 'Preview unavailable'
                                    : 'Add your signature',
                                style: const TextStyle(
                                  color: DefensysTokens.textSecondary,
                                  fontFamily: DefensysTokens.fontFamilyInter,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Signature only, on a white or transparent background.',
                  style: TextStyle(
                    fontFamily: DefensysTokens.fontFamilyInter,
                    fontSize: 12,
                    color: secondary,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'PNG or JPG · Up to 2 MB',
                  style: TextStyle(
                    fontFamily: DefensysTokens.fontFamilyInter,
                    fontSize: 12,
                    color: secondary,
                  ),
                ),
                if (_errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _errorMessage!,
                      style: TextStyle(
                        fontFamily: DefensysTokens.fontFamilyInter,
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ],
                if (_successMessage != null && !hasSignature) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      'Signature removed.',
                      style: TextStyle(
                        fontFamily: DefensysTokens.fontFamilyInter,
                        fontSize: 12,
                        color: secondary,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final draw = hasSignature
                        ? ShadButton.outline(
                            enabled: enabled,
                            onPressed: _drawSignature,
                            leading: const Icon(Icons.draw_outlined, size: 16),
                            child: const Text('Draw signature'),
                          )
                        : ShadButton(
                            enabled: enabled,
                            onPressed: _drawSignature,
                            leading: const Icon(Icons.draw_outlined, size: 16),
                            child: const Text('Draw signature'),
                          );
                    final upload = hasSignature
                        ? ShadButton(
                            enabled: enabled,
                            onPressed: _pickAndUpload,
                            leading: const Icon(
                              Icons.upload_file_outlined,
                              size: 16,
                            ),
                            child: const Text('Replace image'),
                          )
                        : ShadButton.outline(
                            enabled: enabled,
                            onPressed: _pickAndUpload,
                            leading: const Icon(
                              Icons.upload_file_outlined,
                              size: 16,
                            ),
                            child: const Text('Upload image'),
                          );
                    final primary = hasSignature ? upload : draw;
                    final other = hasSignature ? draw : upload;
                    if (constraints.maxWidth < 320) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [primary, const SizedBox(height: 10), other],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: other),
                        const SizedBox(width: 10),
                        Expanded(child: primary),
                      ],
                    );
                  },
                ),
                if (_isUploading) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(minHeight: 2),
                ],
                if (hasSignature) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.center,
                    child: ShadButton.ghost(
                      enabled: enabled,
                      onPressed: _deleteSignature,
                      height: 32,
                      foregroundColor: secondary,
                      leading: const Icon(Icons.delete_outline, size: 14),
                      child: const Text(
                        'Remove',
                        style: TextStyle(fontSize: 12),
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
}
