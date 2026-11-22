import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../shadcn/defensys_shadcn_scope.dart';
import 'person_row.dart';

/// Shared assignment control. Eligibility stays with each workflow and the API.
class PeoplePicker extends StatefulWidget {
  const PeoplePicker({
    super.key,
    required this.people,
    required this.selected,
    required this.onChanged,
    this.placeholder = 'Choose person',
    this.searchPlaceholder = 'Search by name or ID',
    this.multiple = false,
    this.enabled = true,
    this.detailBuilder,
    this.emptyMessage = 'No people available.',
    this.showClearButton = true,
    this.showSelectedPeople = true,
    this.allowUnassigned = false,
    this.canSelect,
    this.maxSelected,
    this.label,
  });

  final List<Map<String, dynamic>> people;
  final Set<int> selected;
  final ValueChanged<Set<int>> onChanged;
  final String placeholder, searchPlaceholder, emptyMessage;
  final bool multiple,
      enabled,
      showClearButton,
      showSelectedPeople,
      allowUnassigned;
  final String? Function(Map<String, dynamic>)? detailBuilder;
  final bool Function(Map<String, dynamic>)? canSelect;
  final int? maxSelected;
  final String? label;

  @override
  State<PeoplePicker> createState() => _PeoplePickerState();
}

class _PeoplePickerState extends State<PeoplePicker> {
  late final ShadSelectController<int> _controller;
  String _query = '';

  Set<int> get _selection => widget.selected.isEmpty && widget.allowUnassigned
      ? {0}
      : {...widget.selected};

  @override
  void initState() {
    super.initState();
    _controller = ShadSelectController(initialValue: _selection);
  }

  @override
  void didUpdateWidget(covariant PeoplePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!setEquals(_controller.value, _selection)) {
      _controller.value = _selection;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Map<String, dynamic> _person(int id) =>
      widget.people.where((p) => personId(p) == id).firstOrNull ??
      {'id': id, 'name': 'Current assignment (unavailable)'};

  void _change(Set<int> ids) {
    final next = ids.where((id) => id != 0).toSet();
    if (widget.maxSelected != null && next.length > widget.maxSelected! ||
        next
            .difference(widget.selected)
            .any((id) => widget.canSelect?.call(_person(id)) == false)) {
      _controller.value = _selection;
      return;
    }
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) => DefensysShadcnScope(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : 280.0;
        final query = _query.trim().toLowerCase();
        final results = widget.people
            .where(
              (person) =>
                  personId(person) != null &&
                  '${personName(person)} ${person['username'] ?? ''} ${person['email'] ?? ''} ${person['section'] ?? ''} ${person['institution'] ?? ''}'
                      .toLowerCase()
                      .contains(query),
            )
            .toList();
        final rowWidth = (width - 64).clamp(40, double.infinity).toDouble();
        final options = <Widget>[
          if (widget.allowUnassigned)
            ShadOption<int>(
              value: 0,
              child: SizedBox(
                width: rowWidth,
                child: const Row(
                  children: [
                    Icon(LucideIcons.userRoundX, size: 24),
                    SizedBox(width: 10),
                    Text('Unassigned'),
                  ],
                ),
              ),
            ),
          for (final person in results)
            if (widget.canSelect?.call(person) != false ||
                widget.selected.contains(personId(person)))
              ShadOption<int>(
                value: personId(person)!,
                child: SizedBox(
                  width: rowWidth,
                  child: PersonRow(
                    person: person,
                    detail: widget.detailBuilder?.call(person),
                  ),
                ),
              )
            else
              Semantics(
                enabled: false,
                child: Opacity(
                  opacity: .55,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    child: SizedBox(
                      width: rowWidth + 24,
                      child: PersonRow(
                        person: person,
                        detail: widget.detailBuilder?.call(person),
                      ),
                    ),
                  ),
                ),
              ),
          if (results.isEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                query.isEmpty ? widget.emptyMessage : 'No matching people.',
              ),
            ),
        ];
        final enabled =
            widget.enabled &&
            (widget.people.isNotEmpty ||
                widget.allowUnassigned ||
                widget.selected.isNotEmpty);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.label != null) ...[
              Text(widget.label!),
              const SizedBox(height: 6),
            ],
            if (widget.multiple)
              ShadSelect<int>.multipleWithSearch(
                controller: _controller,
                enabled: enabled,
                minWidth: width,
                maxWidth: width,
                maxHeight: 300,
                closeOnSelect: false,
                clearSearchOnClose: true,
                placeholder: Text(widget.placeholder),
                searchPlaceholder: Text(widget.searchPlaceholder),
                onSearchChanged: (value) => setState(() => _query = value),
                optionsBuilder: (_, index) => options[index],
                itemCount: options.length,
                shrinkWrap: true,
                selectedOptionsBuilder: (_, ids) =>
                    Text('${ids.length} selected'),
                onChanged: _change,
              )
            else
              ShadSelect<int>.withSearch(
                controller: _controller,
                enabled: enabled,
                minWidth: width,
                maxWidth: width,
                maxHeight: 300,
                clearSearchOnClose: true,
                placeholder: Text(widget.placeholder),
                searchPlaceholder: Text(widget.searchPlaceholder),
                onSearchChanged: (value) => setState(() => _query = value),
                optionsBuilder: (_, index) => options[index],
                itemCount: options.length,
                shrinkWrap: true,
                selectedOptionBuilder: (_, id) => id == 0
                    ? const Text('Unassigned')
                    : SizedBox(
                        width: rowWidth,
                        child: PersonRow(person: _person(id), compact: true),
                      ),
                onChanged: (id) => _change({if (id != null) id}),
              ),
            if (widget.multiple &&
                widget.showSelectedPeople &&
                widget.selected.isNotEmpty) ...[
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 184),
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final id in widget.selected)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Expanded(
                                child: PersonRow(
                                  person: _person(id),
                                  detail: widget.detailBuilder?.call(
                                    _person(id),
                                  ),
                                ),
                              ),
                              Tooltip(
                                message: 'Remove ${personName(_person(id))}',
                                child: ShadButton.ghost(
                                  width: 32,
                                  height: 32,
                                  padding: EdgeInsets.zero,
                                  enabled: widget.enabled,
                                  onPressed: () => widget.onChanged(
                                    {...widget.selected}..remove(id),
                                  ),
                                  child: const Icon(LucideIcons.x, size: 14),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            if (!widget.multiple &&
                widget.selected.isNotEmpty &&
                widget.showClearButton &&
                !widget.allowUnassigned)
              Align(
                alignment: Alignment.centerRight,
                child: Tooltip(
                  message:
                      'Remove ${personName(_person(widget.selected.first))}',
                  child: ShadButton.ghost(
                    width: 32,
                    height: 32,
                    padding: EdgeInsets.zero,
                    enabled: widget.enabled,
                    onPressed: () => widget.onChanged({}),
                    child: const Icon(LucideIcons.x, size: 14),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}
