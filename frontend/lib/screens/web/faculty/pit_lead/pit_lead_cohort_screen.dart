import 'package:defensys/widgets/pickers/people_picker.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:defensys/widgets/shadcn/defensys_shadcn_scope.dart';
import 'package:defensys/widgets/academic/section_name_field.dart';
import 'package:defensys/theme/defensys_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:defensys/navigation/panelist_routes.dart';
import '../../admin/user_management/access_control/panelist_eligibility_view.dart';

import '../../../../services/academic/student_academic_records_provider.dart';
import '../../../../services/academic_period_provider.dart';
import '../../../../services/pit_instructor_provider.dart';
import '../../../../services/pit_lead_cohort_provider.dart';
import '../../../../services/user_management_provider.dart';
import '../../../../services/academic/student_batch_draft_provider.dart';
import '../../../../toasts/feedback_toast.dart';
import '../../../../widgets/defensys_skeleton.dart';
import '../../../../widgets/feedback/empty_state.dart';
import '../../../../widgets/table/defensys_segmented_control.dart';
import '../../../../widgets/pit/instructor_assignment_actions.dart';
import '../../admin/user_management/bulk_import/student_batch_enrollment_hub_view.dart';
import '../../admin/user_management/dialogs/add_student_dialog.dart';
import '../../admin/user_management/dialogs/download_sample_csv_dialog.dart';
import '../../admin/user_management/dialogs/student_profile_details_dialog.dart';
import '../../admin/widgets/defensys_admin_shell.dart';

enum _PitUserManagementTab { students, instructors, panelists }

enum _SubView { none, studentBatchHub }

class PitLeadCohortScreen extends ConsumerStatefulWidget {
  final VoidCallback? onCreateTeam;
  final bool initialInstructors;
  final ValueChanged<bool>? onInstructorTabChanged;
  final String? initialTab;
  final String initialPanelistSection;
  final int? initialPanelistRequestId;
  final Set<int> initialFacultyIds;
  final String? returnTo;
  final ValueChanged<String>? onTabChanged, onPanelistSectionChanged;
  final ValueChanged<int?>? onPanelistRequestChanged;

  const PitLeadCohortScreen({
    super.key,
    this.onCreateTeam,
    this.initialInstructors = false,
    this.onInstructorTabChanged,
    this.initialTab,
    this.initialPanelistSection = 'faculty',
    this.initialPanelistRequestId,
    this.initialFacultyIds = const {},
    this.returnTo,
    this.onTabChanged,
    this.onPanelistSectionChanged,
    this.onPanelistRequestChanged,
  });

  @override
  ConsumerState<PitLeadCohortScreen> createState() =>
      _PitLeadCohortScreenState();
}

class _PitLeadCohortScreenState extends ConsumerState<PitLeadCohortScreen> {
  static const _brandAccent = DefensysTokens.maroon;
  static const _blue = DefensysUi.techBlue;
  static const _ink = DefensysUi.textDark;
  static const _muted = DefensysUi.steelGrey;
  static const _line = Color(0xFFE5E7EB);
  static const _gold = Color(0xFFF59E0B);

  _PitUserManagementTab _currentTab = _PitUserManagementTab.students;
  _SubView _subView = _SubView.none;
  StudentHubMode _studentHubInitialMode = StudentHubMode.freshIntake;

  // Student Tab Controllers & Filters
  final _studentSearchCtrl = TextEditingController();
  String _selectedSection = 'ALL';
  String _teamStatusFilter = 'all';
  String _cohortScope = 'active';
  int _studentPage = 0;
  int _studentRowsPerPage = 10;

  // Instructor Tab Controllers & Filters
  final _instructorSearchCtrl = TextEditingController();
  String _instructorStatusFilter = 'ALL';
  int _instructorPage = 0;
  int _instructorRowsPerPage = 10;

  final List<int> _rowsPerPageOptions = const [10, 25, 50, 100];

  _PitUserManagementTab get _initialTab => switch (widget.initialTab) {
    'panelists' => _PitUserManagementTab.panelists,
    'instructors' => _PitUserManagementTab.instructors,
    'students' => _PitUserManagementTab.students,
    _ =>
      widget.initialInstructors
          ? _PitUserManagementTab.instructors
          : _PitUserManagementTab.students,
  };

  void _changeTab(_PitUserManagementTab tab) {
    if (tab == _currentTab) return;
    setState(() => _currentTab = tab);
    if (widget.onTabChanged != null) {
      widget.onTabChanged!(tab.name);
    } else {
      widget.onInstructorTabChanged?.call(
        tab == _PitUserManagementTab.instructors,
      );
    }
    _refreshAllData();
  }

  @override
  void initState() {
    super.initState();
    _currentTab = _initialTab;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshAllData();
    });
  }

  @override
  void didUpdateWidget(covariant PitLeadCohortScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialInstructors != oldWidget.initialInstructors ||
        widget.initialTab != oldWidget.initialTab) {
      _currentTab = _initialTab;
      _subView = _SubView.none;
    }
  }

  @override
  void dispose() {
    _studentSearchCtrl.dispose();
    _instructorSearchCtrl.dispose();
    super.dispose();
  }

  void _refreshAllData() {
    ref
        .read(pitLeadCohortProvider.notifier)
        .fetchCohort(
          search: _studentSearchCtrl.text,
          teamStatusFilter: _teamStatusFilter,
          scope: _cohortScope,
        );
    ref.read(pitInstructorProvider.notifier).fetchAssignments();
    ref.read(academicPeriodProvider.notifier).fetchPeriods();
    ref.read(pitLeadStudentAcademicRecordsProvider.notifier).fetchRecords();
  }

  void _applyStudentFilters() {
    ref
        .read(pitLeadCohortProvider.notifier)
        .fetchCohort(
          search: _studentSearchCtrl.text,
          teamStatusFilter: _teamStatusFilter,
          scope: _cohortScope,
        );
    setState(() => _studentPage = 0);
  }

  void _openStudentBatchHub([
    StudentHubMode mode = StudentHubMode.freshIntake,
  ]) {
    if (ref.read(pitLeadCohortProvider).pitLeadYear == null) return;
    setState(() {
      _studentHubInitialMode = mode;
      _subView = _SubView.studentBatchHub;
    });
  }

  void _closeSubView() {
    setState(() {
      _subView = _SubView.none;
    });
  }

  Future<void> _showAddStudentDialog() async {
    final studentState = ref.read(pitLeadStudentAcademicRecordsProvider);
    final pitYear = ref.read(pitLeadCohortProvider).pitLeadYear;
    if (pitYear == null || studentState.activeSemester == null) {
      showErrorToast(
        context,
        studentState.error ?? 'Refresh the active PIT enrollment term first.',
      );
      return;
    }

    final payload = await AddStudentDialog.show(
      context,
      pitYearLevel: pitYear,
      students: studentState.students,
      schoolYears: studentState.schoolYears,
      activeSemester: studentState.activeSemester,
    );

    if (payload != null && mounted) {
      final success = await ref
          .read(pitLeadStudentAcademicRecordsProvider.notifier)
          .addRecord(payload);
      if (success && mounted) {
        showSuccessToast(context, 'Student enrolled successfully.');
        _refreshAllData();
      } else if (mounted) {
        final err =
            ref.read(pitLeadStudentAcademicRecordsProvider).error ??
            'Failed to enroll student.';
        showErrorToast(context, err);
      }
    }
  }

  Future<void> _showStudentHistory(Map<String, dynamic> student) async {
    final studentState = ref.read(pitLeadStudentAcademicRecordsProvider);
    final academicState = ref.read(academicPeriodProvider);
    final cohortState = ref.read(pitLeadCohortProvider);

    final activeSem =
        academicState.activeSemester ??
        studentState.activeSemester ??
        {'label': cohortState.activeSemester ?? 'Active Semester'};

    // Build unified student record format for details dialog
    final record = <String, dynamic>{
      'id': student['id'],
      'student_id': student['id'],
      'student_username': student['username'] ?? student['id']?.toString(),
      'first_name': student['first_name'] ?? '',
      'last_name': student['last_name'] ?? '',
      'full_name':
          student['name'] ??
          '${student['first_name'] ?? ''} ${student['last_name'] ?? ''}'.trim(),
      'student_email': student['email'] ?? '',
      'email': student['email'] ?? '',
      'section': student['section'] ?? '',
      'year_level':
          student['year_level'] ?? cohortState.pitLeadYear ?? '1st Year',
      'academic_period':
          student['term_label'] ?? cohortState.activeSemester ?? 'Current Term',
      'team_status': student['team_status'] ?? 'unassigned',
      'team_name': student['team_name'],
      'team_id': student['team_id'],
    };

    await StudentProfileDetailsDialog.show(
      context,
      record: record,
      schoolYears: studentState.schoolYears,
      activeSemester: activeSem,
      readOnly: true,
      initialHistory: studentState.records
          .where((r) => r['student_id'] == student['id'])
          .toList(),
    );
  }

  Future<void> _openRolloverPreview() async {
    final notifier = ref.read(pitLeadCohortProvider.notifier);
    final preview = await notifier.fetchRolloverPreview();
    if (!mounted) return;
    if (preview == null) {
      showErrorToast(
        context,
        ref.read(pitLeadCohortProvider).error ??
            'Could not load rollover preview.',
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => PitCohortRolloverPreviewDialog(
        preview: preview,
        onCancel: () => Navigator.of(dialogContext).pop(false),
        onConfirm: () async {
          final result = await notifier.confirmRollover();
          if (!dialogContext.mounted) return;
          if (result == null) {
            showErrorToast(
              dialogContext,
              ref.read(pitLeadCohortProvider).error ??
                  'Could not confirm rollover.',
            );
            return;
          }
          Navigator.of(dialogContext).pop(true);
          final created = result['created_count'] ?? 0;
          final skipped = result['skipped_count'] ?? 0;
          final target = result['target_semester'] is Map
              ? Map<String, dynamic>.from(result['target_semester'] as Map)
              : <String, dynamic>{};
          final targetLabel =
              target['display_name']?.toString() ?? 'the target term';
          if (mounted) {
            showSuccessToast(
              context,
              'Rollover complete. $created created, $skipped skipped for $targetLabel.',
            );
          }
        },
      ),
    );

    if (!mounted || confirmed != true) return;
    _refreshAllData();
  }

  Future<void> _showAssignInstructorDialog({
    Map<String, dynamic>? assignment,
  }) async {
    final instructorState = ref.read(pitInstructorProvider);
    final cohortState = ref.read(pitLeadCohortProvider);

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _AssignSectionInstructorDialog(
        facultyList: instructorState.faculty,
        yearLevel: cohortState.pitLeadYear ?? '1st Year',
        defaultSection: assignment?['section']?.toString(),
        defaultFacultyId: int.tryParse(
          (assignment?['faculty_id'] ?? assignment?['faculty'])?.toString() ??
              '',
        ),
        replacing: assignment != null,
      ),
    );

    if (result != null && mounted) {
      final notifier = ref.read(pitInstructorProvider.notifier);
      final success = assignment != null
          ? await notifier.replaceInstructor(
              int.parse(assignment['id'].toString()),
              result['faculty_id'] as int,
            )
          : await notifier.assignInstructor(
              facultyId: result['faculty_id'] as int,
              section: result['section'] as String,
              yearLevel: cohortState.pitLeadYear ?? '1st Year',
            );
      if (success && mounted) {
        showSuccessToast(
          context,
          assignment != null
              ? 'Section instructor changed.'
              : 'Section instructor assigned successfully.',
        );
        _refreshAllData();
      } else if (mounted) {
        final err =
            ref.read(pitInstructorProvider).error ??
            'Failed to assign instructor.';
        showErrorToast(context, err);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cohortState = ref.watch(pitLeadCohortProvider);
    final instructorState = ref.watch(pitInstructorProvider);
    final userState = ref.watch(userManagementProvider);
    final enrollmentState = ref.watch(pitLeadStudentAcademicRecordsProvider);
    final academicState = ref.watch(academicPeriodProvider);

    if (_subView == _SubView.studentBatchHub) {
      return ProviderScope(
        overrides: [
          studentBatchDraftProvider.overrideWith(
            () => StudentBatchDraftNotifier(persist: false),
          ),
        ],
        child: StudentBatchEnrollmentHubView(
          initialMode: _studentHubInitialMode,
          pitYearLevel: cohortState.pitLeadYear ?? '',
          userState: userState.copyWith(
            users: [
              for (final student in enrollmentState.students)
                {...student, 'role': 'student'},
            ],
          ),
          academicState: academicState,
          onBack: _closeSubView,
          onDownloadSample: () => DownloadSampleCsvDialog.show(context),
          onConfirmFreshImport: (users, studentContext) async {
            final success = await ref
                .read(userManagementProvider.notifier)
                .pitLeadStudentImport(users, studentContext: studentContext);
            if (success && context.mounted) {
              showSuccessToast(
                context,
                '${users.length} students imported successfully!',
              );
              _refreshAllData();
              _closeSubView();
            }
            return success;
          },
        ),
      );
    }

    final pitYear = cohortState.pitLeadYear ?? '1st Year';
    final semester = cohortState.activeSemester ?? 'Current Semester';

    final studentCount = cohortState.counts['all'] is num
        ? (cohortState.counts['all'] as num).toInt()
        : cohortState.students.length;
    final activeInstructorsCount = instructorState.assignments
        .where((a) => a['is_active'] == true)
        .length;

    return SingleChildScrollView(
      padding: DefensysUi.contentPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Screen Header
          DefensysPageHeader(
            programScope: 'pit',
            icon: Icons.school_outlined,
            title: 'User Management',
            subtitle: '$pitYear · $semester',
            actions: _buildHeaderActions(cohortState, instructorState),
          ),
          const SizedBox(height: 20),

          // Primary Tab Bar Switcher
          LayoutBuilder(
            builder: (context, constraints) => constraints.maxWidth < 680
                ? DropdownButtonFormField<_PitUserManagementTab>(
                    initialValue: _currentTab,
                    key: ValueKey(_currentTab),
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'Manage',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: _PitUserManagementTab.students,
                        child: Text('Students & Enrollment'),
                      ),
                      DropdownMenuItem(
                        value: _PitUserManagementTab.instructors,
                        child: Text('Section Instructors'),
                      ),
                      DropdownMenuItem(
                        value: _PitUserManagementTab.panelists,
                        child: Text('Panelists & Requests'),
                      ),
                    ],
                    onChanged: (tab) {
                      if (tab != null) _changeTab(tab);
                    },
                  )
                : DefensysSegmentedControl<_PitUserManagementTab>(
                    value: _currentTab,
                    items: [
                      DefensysSegmentItem(
                        value: _PitUserManagementTab.students,
                        label: 'Students & Enrollment',
                        badgeLabel: '$studentCount',
                        icon: Icons.school_rounded,
                      ),
                      DefensysSegmentItem(
                        value: _PitUserManagementTab.instructors,
                        label: 'Section Instructors',
                        badgeLabel: '$activeInstructorsCount',
                        icon: Icons.assignment_ind_rounded,
                      ),
                      const DefensysSegmentItem(
                        value: _PitUserManagementTab.panelists,
                        label: 'Panelists & Requests',
                        icon: Icons.how_to_reg_outlined,
                      ),
                    ],
                    onChanged: _changeTab,
                  ),
          ),
          const SizedBox(height: 20),

          // Tab Content
          if (_currentTab == _PitUserManagementTab.students)
            _buildStudentsView(cohortState, instructorState)
          else if (_currentTab == _PitUserManagementTab.instructors)
            _buildInstructorsView(instructorState, cohortState),
          if (_currentTab == _PitUserManagementTab.panelists) ...[
            if (PanelistRoutes.importReturn(widget.returnTo)
                case final destination?)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: TextButton.icon(
                  onPressed: () => context.go(destination),
                  icon: const Icon(Icons.arrow_back, size: 18),
                  label: const Text('Back to schedule import'),
                ),
              ),
            SizedBox(
              height: (MediaQuery.sizeOf(context).height - 300).clamp(
                480.0,
                820.0,
              ),
              child: PanelistEligibilityDirectory(
                standalone: true,
                initialTab: widget.initialPanelistSection,
                initialRequestId: widget.initialPanelistRequestId,
                initialFacultyIds: widget.initialFacultyIds,
                onTabChanged: widget.onPanelistSectionChanged,
                onSelectRequest: widget.onPanelistRequestChanged,
                onRequestClosed: () =>
                    widget.onPanelistRequestChanged?.call(null),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHeaderActions(
    PitLeadCohortState cohortState,
    PitInstructorState instructorState,
  ) {
    if (_currentTab == _PitUserManagementTab.panelists) {
      return const SizedBox.shrink();
    }
    if (_currentTab == _PitUserManagementTab.students) {
      final busy =
          cohortState.isSaving ||
          ref.watch(pitLeadStudentAcademicRecordsProvider).isSaving;
      return DefensysShadcnScope(
        maroonActions: true,
        child: Wrap(
          spacing: 12,
          runSpacing: 8,
          alignment: WrapAlignment.end,
          children: [
            ShadButton.outline(
              onPressed: busy ? null : _showAddStudentDialog,
              leading: const Icon(Icons.person_add_rounded, size: 18),
              child: const Text('Add Single Student'),
            ),
            ShadButton.outline(
              onPressed: busy ? null : _openRolloverPreview,
              leading: const Icon(Icons.update_rounded, size: 18),
              child: const Text('Rollover Preview'),
            ),
            ShadButton(
              onPressed: busy ? null : () => _openStudentBatchHub(),
              leading: const Icon(Icons.dynamic_feed_rounded, size: 18),
              child: const Text('Batch Enrollment'),
            ),
          ],
        ),
      );
    }

    return ElevatedButton.icon(
      onPressed: instructorState.isSaving
          ? null
          : () => _showAssignInstructorDialog(),
      icon: const Icon(Icons.person_add_alt_1_rounded, size: 16),
      label: const Text('Assign Section Instructor'),
      style: ElevatedButton.styleFrom(
        backgroundColor: _brandAccent,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
    );
  }

  // ==========================================
  // TAB 1: STUDENTS & ENROLLMENT
  // ==========================================
  Widget _buildStudentsView(
    PitLeadCohortState state,
    PitInstructorState instructorState,
  ) {
    // Filter students
    var list = state.students;
    final query = _studentSearchCtrl.text.trim().toLowerCase();

    if (_selectedSection != 'ALL') {
      list = list
          .where((s) => s['section']?.toString().trim() == _selectedSection)
          .toList();
    }
    if (_teamStatusFilter != 'all') {
      list = list
          .where((s) => s['team_status']?.toString() == _teamStatusFilter)
          .toList();
    }
    if (query.isNotEmpty) {
      list = list.where((s) {
        final id = s['id']?.toString().toLowerCase() ?? '';
        final un = s['username']?.toString().toLowerCase() ?? '';
        final name = s['name']?.toString().toLowerCase() ?? '';
        final em = s['email']?.toString().toLowerCase() ?? '';
        final sec = s['section']?.toString().toLowerCase() ?? '';
        return id.contains(query) ||
            un.contains(query) ||
            name.contains(query) ||
            em.contains(query) ||
            sec.contains(query);
      }).toList();
    }

    // Extract distinct sections for filter dropdown
    final distinctSections = <String>{
      ...state.students
          .map((s) => s['section']?.toString().trim() ?? '')
          .where((s) => s.isNotEmpty),
    }.toList()..sort();

    // Map active instructor by section
    final instructorBySection = <String, String>{};
    for (final assignment in instructorState.assignments.where(
      (a) => a['is_active'] == true,
    )) {
      final sec = assignment['section']?.toString().trim() ?? '';
      if (sec.isNotEmpty) {
        instructorBySection[_slug(sec)] =
            assignment['faculty_name']?.toString() ?? 'Faculty';
      }
    }

    final totalCount = state.counts['all'] is num
        ? (state.counts['all'] as num).toInt()
        : state.students.length;
    final filteredCount = list.length;
    final distinctStudents = totalCount;
    final activeTerm = state.activeSemester ?? 'Active Term';

    final start = _studentPage * _studentRowsPerPage;
    final end = (start + _studentRowsPerPage).clamp(0, list.length);
    final visibleRows = (start < list.length)
        ? list.sublist(start, end)
        : <Map<String, dynamic>>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 4 Metric Cards
        Row(
          children: [
            Expanded(
              child: _buildMetricCard(
                title: 'All Records',
                value: '$totalCount',
                subtitle: 'Total academic records',
                icon: Icons.badge_outlined,
                iconColor: _brandAccent,
                iconBg: const Color(0xFFFDF2F2),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _buildMetricCard(
                title: 'Filtered',
                value: '$filteredCount',
                subtitle: 'Current table results',
                icon: Icons.filter_alt_outlined,
                iconColor: _blue,
                iconBg: const Color(0xFFEFF6FF),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _buildMetricCard(
                title: 'Students',
                value: '$distinctStudents',
                subtitle: 'Distinct student accounts',
                icon: Icons.school_outlined,
                iconColor: const Color(0xFF059669),
                iconBg: const Color(0xFFECFDF5),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _buildMetricCard(
                title: 'Active Term',
                value: activeTerm.contains(',')
                    ? activeTerm.split(',').first.trim()
                    : activeTerm,
                subtitle: activeTerm.contains(',')
                    ? activeTerm.split(',').last.trim()
                    : (state.pitLeadYear ?? 'PIT Year'),
                icon: Icons.calendar_today_rounded,
                iconColor: _gold,
                iconBg: const Color(0xFFFEF3C7),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),

        // Main Table Card
        DefensysCard(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Search & Filter Toolbar
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 42,
                      child: TextField(
                        controller: _studentSearchCtrl,
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            color: _muted,
                            size: 18,
                          ),
                          hintText: 'Search by student name, ID, or email...',
                          hintStyle: const TextStyle(
                            color: _muted,
                            fontSize: 13,
                          ),
                          filled: true,
                          fillColor: const Color(0xFFF9FAFB),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: _line),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: _line),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: _brandAccent),
                          ),
                        ),
                        onChanged: (_) => _applyStudentFilters(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // Section Filter
                  _buildDropdownFilter(
                    value: _selectedSection,
                    items: [
                      const DropdownMenuItem(
                        value: 'ALL',
                        child: Text('All Sections'),
                      ),
                      ...distinctSections.map(
                        (sec) => DropdownMenuItem(value: sec, child: Text(sec)),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        setState(() {
                          _selectedSection = val;
                          _studentPage = 0;
                        });
                      }
                    },
                  ),
                  const SizedBox(width: 12),
                  // Team Status Filter
                  _buildDropdownFilter(
                    value: _teamStatusFilter,
                    items: const [
                      DropdownMenuItem(
                        value: 'all',
                        child: Text('All Team Statuses'),
                      ),
                      DropdownMenuItem(
                        value: 'on_team',
                        child: Text('On Team'),
                      ),
                      DropdownMenuItem(
                        value: 'unassigned',
                        child: Text('Unassigned'),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        setState(() {
                          _teamStatusFilter = val;
                        });
                        _applyStudentFilters();
                      }
                    },
                  ),
                  const SizedBox(width: 12),
                  // Scope Filter
                  _buildDropdownFilter(
                    value: _cohortScope,
                    items: const [
                      DropdownMenuItem(
                        value: 'active',
                        child: Text('Current Term'),
                      ),
                      DropdownMenuItem(
                        value: 'history',
                        child: Text('Historical Roster'),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        setState(() {
                          _cohortScope = val;
                        });
                        _applyStudentFilters();
                      }
                    },
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: () {
                      _studentSearchCtrl.clear();
                      setState(() {
                        _selectedSection = 'ALL';
                        _teamStatusFilter = 'all';
                        _cohortScope = 'active';
                        _studentPage = 0;
                      });
                      _applyStudentFilters();
                    },
                    icon: const Icon(Icons.clear_rounded, size: 16),
                    label: const Text('Clear'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _muted,
                      side: const BorderSide(color: _line),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // Table / Skeleton / Empty
              if (state.isLoading && state.students.isEmpty)
                DefensysSkeleton.list(count: 6, rowHeight: 56)
              else if (list.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(
                    child: DefensysEmptyState(
                      icon: Icons.school_outlined,
                      title: 'No student records found',
                      description:
                          'No students match your search or filter criteria in this cohort.',
                      size: DefensysEmptyStateSize.compact,
                    ),
                  ),
                )
              else
                _buildStudentsTable(
                  visibleRows,
                  instructorBySection,
                  state.pitLeadYear ?? '1st Year',
                  state.activeSemester ?? 'Active Term',
                ),

              const SizedBox(height: 19),
              Container(height: 1, color: _line),
              const SizedBox(height: 15),
              _buildPagination(
                totalCount: list.length,
                page: _studentPage,
                rowsPerPage: _studentRowsPerPage,
                onPageChanged: (p) => setState(() => _studentPage = p),
                onRowsPerPageChanged: (r) => setState(() {
                  _studentRowsPerPage = r;
                  _studentPage = 0;
                }),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStudentsTable(
    List<Map<String, dynamic>> rows,
    Map<String, String> instructorBySection,
    String pitYear,
    String activeSem,
  ) {
    return Table(
      columnWidths: const {
        0: FlexColumnWidth(2.5), // Student
        1: FlexColumnWidth(1.2), // Year Level
        2: FlexColumnWidth(2.2), // Section
        3: FlexColumnWidth(1.8), // Team Status
        4: FlexColumnWidth(2.0), // Academic Period
        5: FlexColumnWidth(0.8), // Action
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        // Header
        TableRow(
          decoration: const BoxDecoration(
            color: Color(0xFFF9FAFB),
            border: Border(bottom: BorderSide(color: _line)),
          ),
          children: [
            _th('Student'),
            _th('Year Level'),
            _th('Section'),
            _th('Team Status'),
            _th('Academic Period'),
            _th('Action', align: TextAlign.center),
          ],
        ),
        // Rows
        for (final student in rows)
          TableRow(
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: _line)),
            ),
            children: [
              // Student Name & ID
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      student['name']?.toString() ??
                          '${student['first_name'] ?? ''} ${student['last_name'] ?? ''}'
                              .trim(),
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      student['username']?.toString() ??
                          student['id']?.toString() ??
                          '',
                      style: const TextStyle(
                        color: _muted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              // Year Level
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEFF6FF),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: const Color(0xFFBFDBFE)),
                    ),
                    child: Text(
                      student['year_level']?.toString() ?? pitYear,
                      style: const TextStyle(
                        color: Color(0xFF1D4ED8),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              // Section (with Instructor Name underneath)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Builder(
                  builder: (context) {
                    final section = student['section']?.toString().trim() ?? '';
                    final displaySec = section.isNotEmpty
                        ? section
                        : 'Unassigned';
                    final instructorName = instructorBySection[_slug(section)];

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          displaySec,
                          style: const TextStyle(
                            color: _ink,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.person_pin_circle_outlined,
                              size: 13,
                              color: instructorName != null
                                  ? const Color(0xFF059669)
                                  : _muted,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                instructorName ?? 'Instructor TBD',
                                style: TextStyle(
                                  color: instructorName != null
                                      ? const Color(0xFF059669)
                                      : _muted,
                                  fontSize: 11,
                                  fontWeight: instructorName != null
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  fontStyle: instructorName == null
                                      ? FontStyle.italic
                                      : FontStyle.normal,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
              // Team Status
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Builder(
                  builder: (context) {
                    final onTeam =
                        student['team_status'] == 'on_team' ||
                        student['team_name'] != null;
                    final teamName = student['team_name']?.toString() ?? '';

                    return Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: onTeam
                              ? const Color(0xFFECFDF5)
                              : const Color(0xFFFEF3C7),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: onTeam
                                ? const Color(0xFFA7F3D0)
                                : const Color(0xFFFDE68A),
                          ),
                        ),
                        child: Text(
                          onTeam
                              ? (teamName.isNotEmpty
                                    ? 'On Team: $teamName'
                                    : 'On Team')
                              : 'Unassigned',
                          style: TextStyle(
                            color: onTeam
                                ? const Color(0xFF047857)
                                : const Color(0xFFB45309),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    );
                  },
                ),
              ),
              // Academic Period
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Text(
                  student['term_label']?.toString() ?? activeSem,
                  style: const TextStyle(
                    color: Color(0xFF4B5565),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              // Action (i)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Center(
                  child: IconButton(
                    icon: const Icon(
                      Icons.info_outline_rounded,
                      color: _blue,
                      size: 20,
                    ),
                    tooltip: 'View Student Profile & History',
                    onPressed: () => _showStudentHistory(student),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }

  // ==========================================
  // TAB 2: SECTION INSTRUCTORS
  // ==========================================
  Widget _buildInstructorsView(
    PitInstructorState instructorState,
    PitLeadCohortState cohortState,
  ) {
    var assignments = instructorState.assignments;
    final query = _instructorSearchCtrl.text.trim().toLowerCase();

    if (_instructorStatusFilter != 'ALL') {
      final wantActive = _instructorStatusFilter == 'active';
      assignments = assignments
          .where((a) => (a['is_active'] == true) == wantActive)
          .toList();
    }
    if (query.isNotEmpty) {
      assignments = assignments.where((a) {
        final name = a['faculty_name']?.toString().toLowerCase() ?? '';
        final sec = a['section']?.toString().toLowerCase() ?? '';
        final sem = a['semester_label']?.toString().toLowerCase() ?? '';
        final id = a['faculty_username']?.toString().toLowerCase() ?? '';
        return name.contains(query) ||
            sec.contains(query) ||
            sem.contains(query) ||
            id.contains(query);
      }).toList();
    }

    // Metrics calculation
    final distinctInstructors = <int>{
      ...instructorState.assignments
          .where((a) => a['is_active'] == true)
          .map(
            (a) =>
                int.tryParse(
                  (a['faculty_id'] ?? a['faculty'])?.toString() ?? '',
                ) ??
                0,
          )
          .where((id) => id > 0),
    }.length;

    final distinctSectionsInCohort = <String>{
      ...cohortState.students
          .map((s) => s['section']?.toString().trim() ?? '')
          .where((s) => s.isNotEmpty),
    };

    final assignedSections = <String>{
      ...instructorState.assignments
          .where((a) => a['is_active'] == true)
          .map((a) => a['section']?.toString().trim() ?? '')
          .where((s) => s.isNotEmpty),
    };

    final sectionsCoveredCount = assignedSections.length;
    final totalSectionsCount = distinctSectionsInCohort.isNotEmpty
        ? distinctSectionsInCohort.length
        : assignedSections.length;
    final needsAssignmentCount = (totalSectionsCount - sectionsCoveredCount)
        .clamp(0, totalSectionsCount);

    final activeTerm =
        instructorState.activeSemester ??
        cohortState.activeSemester ??
        'Active Term';

    final lastPage = assignments.isEmpty
        ? 0
        : (assignments.length - 1) ~/ _instructorRowsPerPage;
    final currentPage = _instructorPage.clamp(0, lastPage);
    final start = currentPage * _instructorRowsPerPage;
    final end = (start + _instructorRowsPerPage).clamp(0, assignments.length);
    final visibleRows = (start < assignments.length)
        ? assignments.sublist(start, end)
        : <Map<String, dynamic>>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 4 Metric Cards
        Row(
          children: [
            Expanded(
              child: _buildMetricCard(
                title: 'Total Instructors',
                value: '$distinctInstructors',
                subtitle: 'Assigned section instructors',
                icon: Icons.assignment_ind_outlined,
                iconColor: _brandAccent,
                iconBg: const Color(0xFFFDF2F2),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _buildMetricCard(
                title: 'Sections Covered',
                value: '$sectionsCoveredCount of $totalSectionsCount',
                subtitle: 'Sections with instructor',
                icon: Icons.assignment_turned_in_rounded,
                iconColor: const Color(0xFF059669),
                iconBg: const Color(0xFFECFDF5),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _buildMetricCard(
                title: 'Needs Assignment',
                value: '$needsAssignmentCount',
                subtitle: 'Unassigned class sections',
                icon: Icons.assignment_late_rounded,
                iconColor: needsAssignmentCount > 0
                    ? const Color(0xFFEA580C)
                    : _muted,
                iconBg: needsAssignmentCount > 0
                    ? const Color(0xFFFFF7ED)
                    : const Color(0xFFF3F4F6),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _buildMetricCard(
                title: 'Active Term',
                value: activeTerm.contains(',')
                    ? activeTerm.split(',').first.trim()
                    : activeTerm,
                subtitle: activeTerm.contains(',')
                    ? activeTerm.split(',').last.trim()
                    : (cohortState.pitLeadYear ?? 'PIT Year'),
                icon: Icons.calendar_today_rounded,
                iconColor: _gold,
                iconBg: const Color(0xFFFEF3C7),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),

        // Main Instructors Card
        DefensysCard(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Toolbar
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 42,
                      child: TextField(
                        controller: _instructorSearchCtrl,
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            color: _muted,
                            size: 18,
                          ),
                          hintText:
                              'Search instructor by name, ID or section...',
                          hintStyle: const TextStyle(
                            color: _muted,
                            fontSize: 13,
                          ),
                          filled: true,
                          fillColor: const Color(0xFFF9FAFB),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: _line),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: _line),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: _brandAccent),
                          ),
                        ),
                        onChanged: (_) => setState(() => _instructorPage = 0),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  _buildDropdownFilter(
                    value: _instructorStatusFilter,
                    items: const [
                      DropdownMenuItem(
                        value: 'ALL',
                        child: Text('All Statuses'),
                      ),
                      DropdownMenuItem(
                        value: 'active',
                        child: Text('Active Only'),
                      ),
                      DropdownMenuItem(
                        value: 'inactive',
                        child: Text('Inactive Only'),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        setState(() {
                          _instructorStatusFilter = val;
                          _instructorPage = 0;
                        });
                      }
                    },
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: () {
                      _instructorSearchCtrl.clear();
                      setState(() {
                        _instructorStatusFilter = 'ALL';
                        _instructorPage = 0;
                      });
                    },
                    icon: const Icon(Icons.clear_rounded, size: 16),
                    label: const Text('Clear'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _muted,
                      side: const BorderSide(color: _line),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              if (instructorState.isLoading &&
                  instructorState.assignments.isEmpty)
                DefensysSkeleton.list(count: 4, rowHeight: 56)
              else if (assignments.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 40),
                  child: Center(
                    child: DefensysEmptyState(
                      icon: Icons.assignment_ind_outlined,
                      title: 'No Section Instructor Assignments',
                      description:
                          'Assign faculty members to teach sections in your PIT year level.',
                      size: DefensysEmptyStateSize.compact,
                      primaryAction: DefensysEmptyAction(
                        label: 'Assign First Instructor',
                        icon: Icons.person_add_alt_1_rounded,
                        onPressed: () => _showAssignInstructorDialog(),
                      ),
                    ),
                  ),
                )
              else
                _buildInstructorsTable(
                  visibleRows,
                  cohortState.pitLeadYear ?? '1st Year',
                ),

              const SizedBox(height: 19),
              Container(height: 1, color: _line),
              const SizedBox(height: 15),
              _buildPagination(
                totalCount: assignments.length,
                page: currentPage,
                rowsPerPage: _instructorRowsPerPage,
                onPageChanged: (p) => setState(() => _instructorPage = p),
                onRowsPerPageChanged: (r) => setState(() {
                  _instructorRowsPerPage = r;
                  _instructorPage = 0;
                }),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildInstructorsTable(
    List<Map<String, dynamic>> rows,
    String pitYear,
  ) {
    return Table(
      columnWidths: const {
        0: FlexColumnWidth(2.5), // Instructor
        1: FlexColumnWidth(1.8), // Assigned Section
        2: FlexColumnWidth(1.4), // Year Level
        3: FlexColumnWidth(2.0), // Academic Period
        4: FlexColumnWidth(1.2), // Status
        5: FlexColumnWidth(0.8), // Actions
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        TableRow(
          decoration: const BoxDecoration(
            color: Color(0xFFF9FAFB),
            border: Border(bottom: BorderSide(color: _line)),
          ),
          children: [
            _th('Instructor'),
            _th('Assigned Section'),
            _th('Year Level'),
            _th('Academic Period'),
            _th('Status'),
            _th('Action', align: TextAlign.center),
          ],
        ),
        for (final assignment in rows)
          TableRow(
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: _line)),
            ),
            children: [
              // Instructor Name & Email
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      assignment['faculty_name']?.toString() ?? 'Faculty',
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'ID: ${assignment['faculty_username'] ?? '-'}',
                      style: const TextStyle(
                        color: _muted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              // Assigned Section
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF3F4F6),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: const Color(0xFFE5E7EB)),
                    ),
                    child: Text(
                      assignment['section']?.toString() ?? '-',
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              // Year Level
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEFF6FF),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: const Color(0xFFBFDBFE)),
                    ),
                    child: Text(
                      assignment['year_level']?.toString() ?? pitYear,
                      style: const TextStyle(
                        color: Color(0xFF1D4ED8),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              // Semester
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Text(
                  assignment['semester_label']?.toString() ?? '-',
                  style: const TextStyle(
                    color: Color(0xFF4B5565),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              // Status
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Builder(
                  builder: (context) {
                    final active = assignment['is_active'] == true;
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: active
                              ? const Color(0xFFECFDF5)
                              : const Color(0xFFF3F4F6),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: active
                                ? const Color(0xFFA7F3D0)
                                : const Color(0xFFE5E7EB),
                          ),
                        ),
                        child: Text(
                          active ? 'Active' : 'Inactive',
                          style: TextStyle(
                            color: active ? const Color(0xFF047857) : _muted,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              // Action
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Center(
                  child: InstructorAssignmentActions(
                    assignment: assignment,
                    onChange: () =>
                        _showAssignInstructorDialog(assignment: assignment),
                    onUpdated: _refreshAllData,
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }

  // ==========================================
  // SHARED REUSABLE COMPONENTS
  // ==========================================
  Widget _buildMetricCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color iconColor,
    required Color iconBg,
  }) {
    return Container(
      height: 112,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      decoration: DefensysUi.cardDecoration(),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: iconBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: iconColor, size: 26),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 22,
                    height: 1.0,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.4,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 8),
                Text(
                  title,
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: _muted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDropdownFilter({
    required String value,
    required List<DropdownMenuItem<String>> items,
    required ValueChanged<String?> onChanged,
  }) {
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _line),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          style: const TextStyle(
            color: _ink,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
          icon: const Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: _muted,
          ),
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _th(String label, {TextAlign align = TextAlign.left}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Text(
        label.toUpperCase(),
        textAlign: align,
        style: const TextStyle(
          color: _muted,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Widget _buildPagination({
    required int totalCount,
    required int page,
    required int rowsPerPage,
    required ValueChanged<int> onPageChanged,
    required ValueChanged<int> onRowsPerPageChanged,
  }) {
    final maxPage = (totalCount / rowsPerPage).ceil();
    final startItem = totalCount == 0 ? 0 : page * rowsPerPage + 1;
    final endItem = ((page + 1) * rowsPerPage).clamp(0, totalCount);

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Row(
          children: [
            const Text(
              'Rows per page:',
              style: TextStyle(
                color: _muted,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 8),
            DropdownButton<int>(
              value: rowsPerPage,
              underline: const SizedBox(),
              style: const TextStyle(
                color: _ink,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
              items: _rowsPerPageOptions
                  .map((r) => DropdownMenuItem(value: r, child: Text('$r')))
                  .toList(),
              onChanged: (val) {
                if (val != null) onRowsPerPageChanged(val);
              },
            ),
            const SizedBox(width: 16),
            Text(
              'Showing $startItem–$endItem of $totalCount',
              style: const TextStyle(
                color: _muted,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left_rounded),
              onPressed: page > 0 ? () => onPageChanged(page - 1) : null,
            ),
            Text(
              '${totalCount == 0 ? 0 : page + 1} / ${maxPage == 0 ? 1 : maxPage}',
              style: const TextStyle(
                color: _ink,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right_rounded),
              onPressed: (page + 1) < maxPage
                  ? () => onPageChanged(page + 1)
                  : null,
            ),
          ],
        ),
      ],
    );
  }

  String _slug(String value) => value
      .toLowerCase()
      .replaceAll(' ', '')
      .replaceAll(RegExp(r'[^a-z0-9]'), '');
}

// ==========================================
// ASSIGN SECTION INSTRUCTOR MODAL DIALOG
// ==========================================
class _AssignSectionInstructorDialog extends StatefulWidget {
  const _AssignSectionInstructorDialog({
    required this.facultyList,
    required this.yearLevel,
    this.defaultSection,
    this.defaultFacultyId,
    this.replacing = false,
  });
  final List<Map<String, dynamic>> facultyList;
  final String yearLevel;
  final String? defaultSection;
  final int? defaultFacultyId;
  final bool replacing;
  @override
  State<_AssignSectionInstructorDialog> createState() =>
      _AssignSectionInstructorDialogState();
}

class _AssignSectionInstructorDialogState
    extends State<_AssignSectionInstructorDialog> {
  late final _section = TextEditingController(
    text: widget.defaultSection ?? '',
  );
  late int? _facultyId = widget.defaultFacultyId;
  String? _error;
  @override
  void dispose() {
    _section.dispose();
    super.dispose();
  }

  void _confirm() {
    if (_facultyId == null || _section.text.isEmpty) {
      setState(
        () => _error = _facultyId == null
            ? 'Select a faculty member.'
            : 'Select a section.',
      );
      return;
    }
    Navigator.pop(context, {
      'faculty_id': _facultyId,
      'section': _section.text,
    });
  }

  @override
  Widget build(BuildContext context) => DefensysShadcnScope(
    maroonActions: true,
    child: ShadDialog(
      constraints: const BoxConstraints(maxWidth: 480),
      title: Text(
        widget.replacing
            ? 'Change Section Instructor'
            : 'Assign Section Instructor',
      ),
      description: Text('Cohort: ${widget.yearLevel}'),
      actions: [
        ShadButton.outline(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ShadButton(
          onPressed: _confirm,
          child: Text(widget.replacing ? 'Save change' : 'Confirm Assignment'),
        ),
      ],
      child: SizedBox(
        width: double.infinity,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 16),
            const Text(
              'Faculty Member',
              style: TextStyle(
                fontFamily: DefensysTokens.fontFamilyInter,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            PeoplePicker(
              people: widget.facultyList,
              selected: {if (_facultyId != null) _facultyId!},
              showClearButton: false,
              placeholder: 'Select faculty member',
              onChanged: (ids) => setState(() => _facultyId = ids.firstOrNull),
            ),
            const SizedBox(height: 16),
            SectionNameField(
              controller: _section,
              yearLevel: widget.yearLevel,
              label: 'Class Section',
              fixed: widget.replacing,
              excludeAssigned: true,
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

// ==========================================
// PIT ROLLOVER PREVIEW DIALOG
// ==========================================
class PitCohortRolloverPreviewDialog extends StatefulWidget {
  final Map<String, dynamic> preview;
  final VoidCallback onCancel;
  final Future<void> Function() onConfirm;

  const PitCohortRolloverPreviewDialog({
    super.key,
    required this.preview,
    required this.onCancel,
    required this.onConfirm,
  });

  @override
  State<PitCohortRolloverPreviewDialog> createState() =>
      _PitCohortRolloverPreviewDialogState();
}

class _PitCohortRolloverPreviewDialogState
    extends State<PitCohortRolloverPreviewDialog> {
  var _isConfirming = false;

  @override
  Widget build(BuildContext context) {
    final rows = (widget.preview['rows'] as List? ?? [])
        .whereType<Map>()
        .toList();
    final target = widget.preview['target_semester'] as Map? ?? {};
    final year =
        '${widget.preview['target_year_level'] ?? widget.preview['pit_lead_year'] ?? 'PIT year'}';
    final term = '${target['display_name'] ?? 'Active semester required'}';
    final count =
        (widget.preview['counts'] as Map?)?['will_create'] as int? ?? 0;
    final primary = DefensysTokens.textPrimaryOf(context);
    final secondary = DefensysTokens.textSecondaryOf(context);
    TextStyle textStyle(
      Color color, {
      double size = 13,
      FontWeight weight = FontWeight.w400,
    }) => TextStyle(
      fontFamily: DefensysTokens.fontFamilyInter,
      fontSize: size,
      fontWeight: weight,
      color: color,
    );
    return DefensysShadcnScope(
      maroonActions: true,
      child: Dialog(
        backgroundColor: DefensysTokens.surfaceOf(context),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 760,
            maxHeight: (MediaQuery.sizeOf(context).height - 96).clamp(
              240.0,
              640.0,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'PIT Cohort Rollover Preview',
                        style: textStyle(
                          primary,
                          size: 18,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ),
                    ShadButton.ghost(
                      onPressed: _isConfirming ? null : widget.onCancel,
                      child: const Icon(Icons.close_rounded, size: 18),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text('$year · $term', style: textStyle(secondary)),
                const SizedBox(height: 16),
                Text(
                  '$count ${count == 1 ? 'student' : 'students'} ready to enroll',
                  style: textStyle(primary, weight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: rows.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: Text(
                            'No students are ready to roll over into this PIT year in the active term.',
                            style: textStyle(secondary),
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: rows.length,
                          separatorBuilder: (_, __) =>
                              Divider(color: DefensysTokens.borderOf(context)),
                          itemBuilder: (_, index) {
                            final record = rows[index]['record'] as Map? ?? {};
                            final section =
                                '${(rows[index]['promote_result'] as Map?)?['section'] ?? ''}';
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${record['student_name'] ?? record['student_username'] ?? 'Student'}',
                                    style: textStyle(
                                      primary,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${record['student_username'] ?? ''} · ${record['year_level'] ?? ''} · ${record['display_semester'] ?? ''}',
                                    style: textStyle(secondary, size: 12),
                                  ),
                                  Text(
                                    'Enrollment section: ${section.isEmpty ? 'Unassigned' : section}',
                                    style: textStyle(secondary, size: 12),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
                const SizedBox(height: 20),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    ShadButton.outline(
                      onPressed: _isConfirming ? null : widget.onCancel,
                      child: const Text('Cancel'),
                    ),
                    ShadButton(
                      onPressed:
                          count > 0 && target.isNotEmpty && !_isConfirming
                          ? () async {
                              setState(() => _isConfirming = true);
                              try {
                                await widget.onConfirm();
                              } finally {
                                if (mounted) {
                                  setState(() => _isConfirming = false);
                                }
                              }
                            }
                          : null,
                      child: Text(
                        _isConfirming ? 'Processing...' : 'Confirm Rollover',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
