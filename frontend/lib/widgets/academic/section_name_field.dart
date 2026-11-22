import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../../services/academic/section_naming_service.dart';
import '../../theme/defensys_tokens.dart';
import '../shadcn/defensys_shadcn_scope.dart';

/// Select an official label or a generated name. A selection alone writes nothing.
class SectionNameField extends ConsumerStatefulWidget {
  const SectionNameField({
    super.key,
    required this.controller,
    required this.yearLevel,
    this.semesterId,
    this.enabled = true,
    this.fixed = false,
    this.autoSelect = true,
    this.excludeAssigned = false,
    this.allowNew = true,
    this.selectionEnabled = true,
    this.onChanged,
    this.label = 'Section',
    this.allowBlank = false,
    this.optionsRevision,
  });
  final TextEditingController controller;
  final String yearLevel, label;
  final int? semesterId;
  final bool enabled,
      fixed,
      autoSelect,
      excludeAssigned,
      allowNew,
      selectionEnabled;
  final bool allowBlank;
  final Object? optionsRevision;
  final ValueChanged<String>? onChanged;

  @override
  ConsumerState<SectionNameField> createState() => _SectionNameFieldState();
}

class _SectionNameFieldState extends ConsumerState<SectionNameField> {
  Map<String, dynamic>? _data;
  String? _error;
  bool _loading = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_selectionChanged);
    if (!widget.fixed) _load();
  }

  @override
  void didUpdateWidget(covariant SectionNameField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_selectionChanged);
      widget.controller.addListener(_selectionChanged);
    }
    if (oldWidget.yearLevel != widget.yearLevel ||
        oldWidget.semesterId != widget.semesterId ||
        oldWidget.fixed != widget.fixed ||
        oldWidget.optionsRevision != widget.optionsRevision) {
      _revision++;
      _data = null;
      if (!widget.fixed) _load();
    }
  }

  @override
  void dispose() {
    _revision++;
    widget.controller.removeListener(_selectionChanged);
    super.dispose();
  }

  void _selectionChanged() {
    if (mounted) setState(() {});
  }

  void _select(String value) {
    widget.controller.text = value;
    widget.onChanged?.call(value);
  }

  List<String> _labels(String key) =>
      (_data?[key] as List? ?? []).map((v) => '$v').toList();
  List<String> get _options {
    final assigned = _labels('assigned_sections').toSet();
    return <String>{
      ..._labels(
        'existing_sections',
      ).where((s) => !widget.excludeAssigned || !assigned.contains(s)),
      if (widget.allowNew) ..._labels('generated_sections'),
      if (widget.controller.text.isNotEmpty) widget.controller.text,
    }.toList();
  }

  Future<void> _load() async {
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await ref
          .read(sectionNamingServiceProvider)
          .load(widget.yearLevel, semesterId: widget.semesterId);
      if (!mounted || revision != _revision) return;
      setState(() {
        _data = data;
        _loading = false;
      });
      if (widget.autoSelect &&
          widget.selectionEnabled &&
          widget.enabled &&
          data['semester_id'] != null &&
          widget.controller.text.isEmpty &&
          _options.isNotEmpty) {
        final preferred = '${data['default_section'] ?? ''}';
        _select(_options.contains(preferred) ? preferred : _options.first);
      }
    } catch (e) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _loading = false;
        _error = '$e'.replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _editNaming() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _SectionNamingDialog(year: widget.yearLevel, data: _data!),
    );
    if (mounted) {
      // Discard an unsaved generated suggestion if its pattern changed.
      if (saved == true &&
          _labels('generated_sections').contains(widget.controller.text)) {
        _select('');
      }
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) => DefensysShadcnScope(
    maroonActions: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                widget.label,
                style: TextStyle(
                  color: DefensysTokens.textPrimaryOf(context),
                  fontFamily: DefensysTokens.fontFamilyInter,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (_data?['can_edit'] == true)
              ShadButton.link(
                enabled: widget.enabled && !_loading,
                onPressed: _editNaming,
                child: Text(
                  'Section naming',
                  style: TextStyle(color: DefensysTokens.maroonTextOf(context)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (widget.fixed || !widget.selectionEnabled)
          Text(
            widget.controller.text,
            style: TextStyle(
              color: DefensysTokens.textPrimaryOf(context),
              fontFamily: DefensysTokens.fontFamilyInter,
            ),
          )
        else
          ShadSelect<String>(
            key: ValueKey(
              '${widget.yearLevel}-${widget.controller.text}-${_options.join('|')}',
            ),
            initialValue: widget.controller.text.isEmpty
                ? null
                : widget.controller.text,
            enabled:
                widget.enabled &&
                !_loading &&
                _data != null &&
                _data?['semester_id'] != null,
            placeholder: Text(
              _loading ? 'Loading sections…' : 'Select section',
            ),
            options: [
              if (widget.allowBlank)
                const ShadOption(
                  value: '',
                  child: Text('Use continuation default'),
                ),
              for (final label in _options)
                ShadOption(value: label, child: Text(label)),
            ],
            selectedOptionBuilder: (_, value) =>
                Text(value.isEmpty ? 'Use continuation default' : value),
            onChanged: (value) {
              if (value != null) _select(value);
            },
          ),
        if (_error != null) ...[
          const SizedBox(height: 6),
          Text(
            _error!,
            style: TextStyle(
              color: DefensysTokens.textSecondaryOf(context),
              fontSize: 12,
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: ShadButton.link(
              onPressed: _load,
              child: const Text('Retry'),
            ),
          ),
        ],
      ],
    ),
  );
}

class _SectionNamingDialog extends ConsumerStatefulWidget {
  const _SectionNamingDialog({required this.year, required this.data});
  final String year;
  final Map<String, dynamic> data;
  @override
  ConsumerState<_SectionNamingDialog> createState() =>
      _SectionNamingDialogState();
}

class _SectionNamingDialogState extends ConsumerState<_SectionNamingDialog> {
  static const _formats = <String, String>{
    'compact': '-{year}{section}',
    'spaced': ' {year}{section}',
    'plain': '{year}{section}',
    'separated': '-{year}-{section}',
  };
  final _program = TextEditingController();
  String _scope = 'year',
      _format = 'compact',
      _customPattern = '',
      _customProgram = '';
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _readPattern('${widget.data['pattern']}');
  }

  void _readPattern(String pattern) {
    for (final entry in _formats.entries) {
      if (pattern.endsWith(entry.value)) {
        _program.text = pattern.substring(
          0,
          pattern.length - entry.value.length,
        );
        _format = entry.key;
        return;
      }
    }
    _format = 'custom';
    _customPattern = pattern;
    final token = pattern.indexOf('{');
    _customProgram = token < 0
        ? pattern
        : pattern.substring(0, token).replaceAll(RegExp(r'[- ./_]+$'), '');
    _program.text = _customProgram;
  }

  String get _pattern {
    final program = _program.text.trim().toUpperCase();
    if (_format == 'custom') {
      return _customProgram.isEmpty
          ? _customPattern
          : program + _customPattern.substring(_customProgram.length);
    }
    return '$program${_formats[_format]}';
  }

  String _example(String pattern, [String letter = 'A']) => pattern
      .replaceAll('{year}', widget.year.substring(0, 1))
      .replaceAll('{section}', letter);

  @override
  void dispose() {
    _program.dispose();
    super.dispose();
  }

  Future<void> _save({bool reset = false}) async {
    if (!reset && _program.text.trim().isEmpty && _format != 'custom') {
      setState(() => _error = 'Enter the program code, such as BSIT.');
      return;
    }
    if (!reset &&
        _program.text.isNotEmpty &&
        !RegExp(
          r'^[A-Za-z0-9][A-Za-z0-9 ._/-]*$',
        ).hasMatch(_program.text.trim())) {
      setState(() => _error = 'Use a program code such as BSIT or BSCS.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(sectionNamingServiceProvider).save(widget.year, {
        'scope': _scope,
        'pattern': _pattern,
        'reset': reset,
        'semester_id': widget.data['semester_id'],
        'expected_pattern': widget
            .data[_scope == 'school' ? 'school_pattern' : 'override_pattern'],
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '$e'.replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final program = _program.text.trim().toUpperCase();
    return DefensysShadcnScope(
      maroonActions: true,
      child: ShadDialog(
        constraints: const BoxConstraints(maxWidth: 480),
        title: const Text('Section naming'),
        description: const Text(
          'Choose how new section names look. Existing names stay the same.',
        ),
        actions: [
          ShadButton.outline(
            enabled: !_saving,
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ShadButton(
            enabled: !_saving,
            onPressed: _save,
            child: Text(_saving ? 'Saving?' : 'Save naming'),
          ),
        ],
        child: SizedBox(
          width: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 16),
              if (widget.data['can_edit_school'] == true) ...[
                const Text('Apply to'),
                const SizedBox(height: 6),
                ShadSelect<String>(
                  initialValue: _scope,
                  enabled: !_saving,
                  options: [
                    ShadOption(
                      value: 'year',
                      child: Text('${widget.year} only'),
                    ),
                    const ShadOption(
                      value: 'school',
                      child: Text('School default'),
                    ),
                  ],
                  selectedOptionBuilder: (_, value) => Text(
                    value == 'school'
                        ? 'School default'
                        : '${widget.year} only',
                  ),
                  onChanged: (value) {
                    if (value != null) {
                      setState(() {
                        _scope = value;
                        _readPattern(
                          '${widget.data[value == 'school' ? 'school_pattern' : 'pattern']}',
                        );
                      });
                    }
                  },
                ),
                const SizedBox(height: 16),
              ],
              const Text('Program code'),
              const SizedBox(height: 6),
              ShadInput(
                key: const Key('section-program-code'),
                controller: _program,
                enabled: !_saving,
                maxLength: 30,
                textCapitalization: TextCapitalization.characters,
                placeholder: const Text('e.g. BSIT'),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 16),
              const Text('Format'),
              const SizedBox(height: 6),
              ShadSelect<String>(
                key: ValueKey('section-format-$_format-$program'),
                initialValue: _format,
                enabled: !_saving,
                options: [
                  for (final entry in _formats.entries)
                    ShadOption(
                      value: entry.key,
                      child: Text(_example('$program${entry.value}')),
                    ),
                  if (_format == 'custom')
                    ShadOption(
                      value: 'custom',
                      child: Text(_example(_pattern)),
                    ),
                ],
                selectedOptionBuilder: (_, value) => Text(
                  _example(
                    value == 'custom' ? _pattern : '$program${_formats[value]}',
                  ),
                ),
                onChanged: (value) {
                  if (value != null) setState(() => _format = value);
                },
              ),
              const SizedBox(height: 16),
              const Text('Preview'),
              const SizedBox(height: 6),
              Text(
                [
                  'A',
                  'B',
                  'C',
                ].map((letter) => _example(_pattern, letter)).join(', '),
                style: const TextStyle(
                  fontFamily: DefensysTokens.fontFamilyInter,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'The year level fills in automatically.',
                style: TextStyle(fontSize: 12),
              ),
              if (_scope == 'year' && widget.data['override_pattern'] != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: ShadButton.link(
                    enabled: !_saving,
                    onPressed: () => _save(reset: true),
                    child: const Text('Use school default'),
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
