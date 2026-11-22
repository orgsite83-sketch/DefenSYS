import 'package:defensys/widgets/pickers/people_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../services/pit_instructor_provider.dart';
import '../../../../theme/defensys_tokens.dart';
import '../../../../widgets/widgets.dart';
import '../../../../widgets/pit/instructor_assignment_actions.dart';
import '../../../../widgets/academic/section_name_field.dart';
import '../../admin/widgets/defensys_admin_shell.dart';

class PitInstructorAssignmentScreen extends ConsumerStatefulWidget {
  final String? initialSection;

  const PitInstructorAssignmentScreen({super.key, this.initialSection});

  @override
  ConsumerState<PitInstructorAssignmentScreen> createState() =>
      _PitInstructorAssignmentScreenState();
}

class _PitInstructorAssignmentScreenState
    extends ConsumerState<PitInstructorAssignmentScreen> {
  final _sectionController = TextEditingController();
  int? _selectedFacultyId;
  int? _editingAssignmentId;

  @override
  void initState() {
    super.initState();
    final initialSection = widget.initialSection?.trim();
    if (initialSection != null && initialSection.isNotEmpty) {
      _sectionController.text = initialSection;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(pitInstructorProvider.notifier).fetchAssignments();
    });
  }

  @override
  void dispose() {
    _sectionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(pitInstructorProvider);

    return SingleChildScrollView(
      padding: DefensysUi.contentPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DefensysPageHeader(
            programScope: 'pit',
            icon: Icons.assignment_ind_outlined,
            title: 'PIT Instructors',
            subtitle:
                'Assign one active instructor per section. Use Change to replace an instructor.',
          ),
          const SizedBox(height: 20),
          if (state.error != null) ...[
            _notice(state.error!, warning: true),
            const SizedBox(height: 12),
          ],
          if (state.message != null) ...[
            _notice(state.message!),
            const SizedBox(height: 12),
          ],
          _assignmentPanel(state),
          const SizedBox(height: 20),
          _assignmentTable(state),
        ],
      ),
    );
  }

  Widget _assignmentPanel(PitInstructorState state) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.person_add_alt_1_outlined,
                color: DefensysTokens.maroon,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${_editingAssignmentId == null ? 'Assign' : 'Change'} Instructor${state.yearLevel == null ? '' : ' - ${state.yearLevel}'}',
                  style: DefensysUi.sectionTitle,
                ),
              ),
              if (_editingAssignmentId != null)
                TextButton(
                  onPressed: state.isSaving
                      ? null
                      : () => setState(() {
                          _editingAssignmentId = null;
                          _selectedFacultyId = null;
                          _sectionController.clear();
                        }),
                  child: const Text('Cancel change'),
                ),
            ],
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 760;
              final facultyField = PeoplePicker(
                label: 'Faculty',
                people: state.faculty,
                selected: {if (_selectedFacultyId != null) _selectedFacultyId!},
                enabled: !state.isSaving,
                showClearButton: false,
                onChanged: (ids) =>
                    setState(() => _selectedFacultyId = ids.firstOrNull),
              );
              final sectionField = SectionNameField(
                controller: _sectionController,
                optionsRevision: state.assignments,
                yearLevel: state.yearLevel ?? '1st Year',
                fixed: _editingAssignmentId != null,
                excludeAssigned: true,
                enabled: !state.isSaving,
              );
              final assignButton = DefensysSaveButton(
                height: 48,
                label: _editingAssignmentId == null
                    ? 'Assign Instructor'
                    : 'Save change',
                savingLabel: 'Assigning…',
                isSaving: state.isSaving,
                onPressed: _assignInstructor,
                isPill: false,
              );

              if (narrow) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    facultyField,
                    const SizedBox(height: 12),
                    sectionField,
                    const SizedBox(height: 12),
                    assignButton,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: facultyField),
                  const SizedBox(width: 12),
                  Expanded(child: sectionField),
                  const SizedBox(width: 12),
                  assignButton,
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _assignmentTable(PitInstructorState state) {
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Section Instructor Assignments',
            style: DefensysUi.sectionTitle,
          ),
          const SizedBox(height: 14),
          if (state.assignments.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Text('No PIT Instructor assignments yet.'),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columns: const [
                  DataColumn(label: Text('Faculty')),
                  DataColumn(label: Text('Section')),
                  DataColumn(label: Text('Semester')),
                  DataColumn(label: Text('Status')),
                  DataColumn(label: Text('Action')),
                ],
                rows: state.assignments.map((assignment) {
                  final active = assignment['is_active'] == true;
                  return DataRow(
                    cells: [
                      DataCell(
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              assignment['faculty_name']?.toString() ??
                                  'Faculty',
                            ),
                            Text(
                              'ID: ${assignment['faculty_username'] ?? '-'}',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      DataCell(Text(assignment['section']?.toString() ?? '-')),
                      DataCell(
                        Text(assignment['semester_label']?.toString() ?? '-'),
                      ),
                      DataCell(_statusBadge(active)),
                      DataCell(
                        InstructorAssignmentActions(
                          assignment: assignment,
                          onChange: () => setState(() {
                            _editingAssignmentId = _asInt(assignment['id']);
                            final facultyId = _asInt(
                              assignment['faculty_id'] ?? assignment['faculty'],
                            );
                            _selectedFacultyId =
                                state.faculty.any(
                                  (f) => _asInt(f['id']) == facultyId,
                                )
                                ? facultyId
                                : null;
                            _sectionController.text =
                                assignment['section']?.toString() ?? '';
                          }),
                        ),
                      ),
                    ],
                  );
                }).toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _statusBadge(bool active) {
    final color = active ? DefensysUi.successText : DefensysUi.steelGrey;
    final bg = active ? DefensysUi.successBg : const Color(0xFFF3F4F6);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        active ? 'Active' : 'Inactive',
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _notice(String message, {bool warning = false}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: warning ? DefensysUi.warningBg : DefensysUi.successBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: warning ? DefensysUi.warningBorder : DefensysUi.successBorder,
        ),
      ),
      child: Text(
        message,
        style: TextStyle(
          color: warning ? DefensysUi.warningText : DefensysUi.successText,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Future<void> _assignInstructor() async {
    final facultyId = _selectedFacultyId;
    final section = _sectionController.text.trim();
    if (facultyId == null || section.isEmpty) {
      return;
    }

    final notifier = ref.read(pitInstructorProvider.notifier);
    final saved = _editingAssignmentId == null
        ? await notifier.assignInstructor(
            facultyId: facultyId,
            section: section,
            yearLevel: ref.read(pitInstructorProvider).yearLevel ?? '1st Year',
          )
        : await notifier.replaceInstructor(_editingAssignmentId!, facultyId);
    if (!mounted || !saved) return;
    setState(() {
      _selectedFacultyId = null;
      _editingAssignmentId = null;
      _sectionController.clear();
    });
  }

  int? _asInt(dynamic value) {
    if (value is int) return value;
    return int.tryParse(value?.toString() ?? '');
  }
}
