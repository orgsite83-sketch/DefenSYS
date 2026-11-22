import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../services/academic/team_formation_service.dart';
import '../../../widgets/shadcn/defensys_workflow_widgets.dart';
import '../admin/student_teams/components/team_roster_import_panel.dart';

/// Reuses enrolled students; imports a class list only when needed.
class TeamRosterStudentsStep extends ConsumerStatefulWidget {
  const TeamRosterStudentsStep({
    super.key,
    required this.year,
    required this.section,
    required this.onConfirmed,
    required this.onCancel,
    required this.onBusyChanged,
  });

  final String year, section;
  final ValueChanged<List<int>> onConfirmed;
  final VoidCallback onCancel;
  final ValueChanged<bool> onBusyChanged;

  @override
  ConsumerState<TeamRosterStudentsStep> createState() =>
      _TeamRosterStudentsStepState();
}

class _TeamRosterStudentsStepState
    extends ConsumerState<TeamRosterStudentsStep> {
  Map<String, dynamic>? options;
  String? error;
  bool loading = true, importing = false, dirty = false, showImporter = false;
  bool get busy => loading || importing;
  List<Map<String, dynamic>> get students =>
      (options?['students'] as List? ?? [])
          .whereType<Map>()
          .where((student) => student['section'] == widget.section)
          .map((student) => Map<String, dynamic>.from(student))
          .toList();

  @override
  void initState() {
    super.initState();
    Future.microtask(load);
  }

  Future<void> load() async {
    if (!mounted) return;
    setState(() {
      loading = true;
      error = null;
    });
    widget.onBusyChanged(true);
    try {
      final result = await ref
          .read(teamFormationServiceProvider)
          .options('${widget.year} PIT', null);
      if (mounted) setState(() => options = result);
    } catch (e) {
      if (mounted) {
        setState(() {
          options = null;
          error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted) {
        setState(() => loading = false);
        widget.onBusyChanged(busy);
      }
    }
  }

  Future<void> refreshAfterImport() async {
    await load();
    if (mounted) {
      // A failed refresh removes the importer, so its final busy callback may
      // never run. Release it here to keep retry and navigation available.
      setState(() => importing = false);
      widget.onBusyChanged(busy);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (error != null) ...[
        WorkflowNotice(
          title: 'Unable to load the class list',
          message: error!,
          error: true,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: ShadButton.outline(
            enabled: !busy,
            onPressed: load,
            height: 0,
            child: const Flexible(child: Text('Retry class list')),
          ),
        ),
      ],
      if (options != null) ...[
        if (students.isNotEmpty) ...[
          Text(
            '${students.length} enrolled students · ${widget.section}',
            style: const TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          if (!showImporter)
            Align(
              alignment: Alignment.centerLeft,
              child: ShadButton.ghost(
                onPressed: busy
                    ? null
                    : () => setState(() => showImporter = true),
                child: const Text('Update class list'),
              ),
            ),
        ],
        if (students.isEmpty || showImporter)
          TeamRosterImportPanel(
            level: '${widget.year} PIT',
            section: widget.section,
            sections: [
              for (final item in options!['sections'] as List? ?? [])
                Map<String, dynamic>.from(item as Map),
            ],
            students: students,
            showGroupingHeader: false,
            canResolveConflicts: options!['can_manage_policy'] == true,
            onBusyChanged: (value) {
              setState(() => importing = value);
              widget.onBusyChanged(busy);
            },
            onDirtyChanged: (value) => setState(() {
              dirty = value;
            }),
            onImported: refreshAfterImport,
          ),
        const SizedBox(height: 20),
        if (students.isEmpty)
          WorkflowNotice(
            title: 'Import students first',
            message:
                'No students are confirmed in ${widget.section}. Import and apply the class list before choosing how to group teams.',
          ),
        if (dirty)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text(
              'Apply or remove the staged class list before continuing.',
              style: TextStyle(fontSize: 12),
            ),
          ),
      ],
      const SizedBox(height: 20),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 10,
        runSpacing: 10,
        children: [
          ShadButton.outline(
            enabled: !busy,
            onPressed: widget.onCancel,
            height: 0,
            child: const Flexible(child: Text('Cancel')),
          ),
          ShadButton(
            key: const ValueKey('continue-generation-grouping'),
            height: 0,
            enabled: !busy && !dirty && students.isNotEmpty && error == null,
            onPressed: () => widget.onConfirmed([
              for (final student in students) student['id'] as int,
            ]),
            child: const Flexible(
              child: Text('Continue to grouping', textAlign: TextAlign.center),
            ),
          ),
        ],
      ),
    ],
  );
}
