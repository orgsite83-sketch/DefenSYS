import 'package:flutter/material.dart';
import 'package:defensys/navigation/panelist_routes.dart';
import 'package:defensys/services/admin/panelist_pool_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../navigation/admin_route_paths.dart';
import '../../../navigation/web_section_navigation.dart';
import '../../../navigation/workspace_access.dart';
import '../../../navigation/staff_workspaces.dart';
import '../../../widgets/minutes/staff_workspace_switcher.dart';
import '../../../services/dashboard_provider.dart';
import '../../../services/academic_period_provider.dart';
import '../../../services/documenter_provider.dart';
import '../../../services/app/data_refresh_provider.dart';
import '../../../services/capstone_deliverables_provider.dart';
import '../../../services/adviser_grading_provider.dart';
import '../../../services/defense/adviser_defense_provider.dart';
import '../../../services/defense/team_defense_provider.dart';
import '../../../services/repository_provider.dart';
import '../../../services/project_archive_provider.dart';
import '../../../services/weekly_progress_provider.dart';
import '../../../services/academic/student_teams_provider.dart';
import '../../../services/academic/curriculum_explorer_provider.dart';
import '../../../services/academic/student_academic_records_provider.dart';
import '../../../services/admin/user_management_provider.dart';
import '../../../services/grading/grade_center_provider.dart';
import '../../../services/grading/rubric_engine_provider.dart';
import '../../../services/defense/defense_scheduler_provider.dart';
import '../../../services/defense/defense_board_provider.dart';
import '../../../services/pit/pit_lead_cohort_provider.dart';
import '../../../services/pit/pit_instructor_provider.dart';
import '../../../services/admin/system_audit_provider.dart';
import '../../../services/auth_provider.dart';
import '../../../theme/defensys_tokens.dart';
import '../../../widgets/offline_banner.dart';
import '../../../widgets/defensys_logo_mark.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../services/unsaved_changes_provider.dart';
import '../../../utils/unsaved_changes.dart';
import '../../../notifications/notifications_bell.dart';
import '../../../widgets/buttons/defensys_theme_toggle.dart';
import '../shared/team_deliverables/team_deliverables_screen.dart';
import '../shared/project_archive/project_archive_screen.dart';
import '../../app/student/repository_tab.dart';
import '../../app/student/profile_edit_screen.dart';
import '../admin/audit_compliance_screen.dart';
import '../admin/defense_scheduler/defense_scheduler_screen.dart';
import '../admin/defense_board_screen.dart';
import '../admin/grade_center_screen.dart';
import '../admin/curriculum_analytics/curriculum_analytics_screen.dart';
import '../admin/rubric_engine_screen.dart';
import '../admin/student_teams_screen.dart';
import '../admin/student_teams/team_creation_page.dart';
import '../uploader/uploader_dashboard.dart';
import 'pit_lead_dashboard_content.dart';
import 'pit_lead_cohort_screen.dart';
import 'pit_student_import_screen.dart';
import 'pit_instructor_assignment_screen.dart';
import 'adviser_dashboard_content.dart';
import 'pit_events_management_screen.dart';
import 'pit_instructor_dashboard_content.dart';
import 'e_signature_upload_dialog.dart';
import 'documenter_dashboard_content.dart';
import 'faculty_workspace_tasks.dart';
import 'minutes_form_screen.dart';
import 'capstone_instructor_info_section.dart';
import '../admin/widgets/defensys_admin_shell.dart'
    show DefensysSemesterPill, DefensysUniversityHeaderBrand;
import '../../../config/api_config.dart';

enum FacultyWorkspace { faculty, pitLead, adviser, pitInstructor, documenter }

class WorkspaceOption {
  final FacultyWorkspace type;
  final String? yearLevel;
  final String? section;

  const WorkspaceOption({required this.type, this.yearLevel, this.section});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceOption &&
          runtimeType == other.runtimeType &&
          type == other.type &&
          yearLevel == other.yearLevel &&
          section == other.section;

  @override
  int get hashCode => type.hashCode ^ yearLevel.hashCode ^ section.hashCode;
}

class FacultyDashboard extends ConsumerStatefulWidget {
  final Map<String, dynamic>? userData;
  final Widget? routeChild;
  final StatefulNavigationShell? navigationShell;

  const FacultyDashboard({
    super.key,
    this.userData,
    this.routeChild,
    this.navigationShell,
  });

  @override
  ConsumerState<FacultyDashboard> createState() => _FacultyDashboardState();
}

class _FacultyDashboardState extends ConsumerState<FacultyDashboard> {
  String _activeSection = 'dashboard';
  WorkspaceOption? _activeWorkspaceOption;
  int? _selectedMinutesScheduleId;
  bool _selectedMinutesIsReDemo = false;
  String? _selectedMinutesSection;
  int _navigationEpoch = 0;
  int _minutesRevision = 0;
  final Set<String> _workspaceSections = {};
  final _sectionState = WebSectionState();
  final _refreshGate = WebSectionRefreshGate();
  String? _refreshSection;
  final Set<String> _queuedRefreshes = {};
  bool _isCollapsed = false;

  void _queueSectionRefresh(String section, String sectionKey) {
    if (!_queuedRefreshes.add(sectionKey)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queuedRefreshes.remove(sectionKey);
      if (mounted && _refreshSection == sectionKey) {
        _refreshSectionData(section);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _toggleCollapse() {
    setState(() {
      _isCollapsed = !_isCollapsed;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(dashboardProvider('faculty').notifier).fetchDashboardData();
    });
  }

  @override
  void dispose() {
    _sectionState.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dashState = ref.watch(dashboardProvider('faculty'));
    final roles = (dashState.data?['roles'] as Map?)?.cast<String, dynamic>() ??
        (ref.watch(authProvider).user?['staff_workspaces'] as Map?)?.cast<String, dynamic>() ?? {};

    final routerState = GoRouterState.of(context);
    final sectionFromRoute = FacultyRoutes.sectionForLocation(
      routerState.uri.path,
    );
    _activeSection = sectionFromRoute ?? _activeSection;
    _workspaceSections.add(_activeSection);
    final area = _dataAreaForSection(_activeSection);
    final sectionKey = '$_navigationEpoch:$_activeSection';
    if (sectionKey != _refreshSection) {
      _refreshSection = sectionKey;
      if (area != null &&
          _refreshGate.activate(
            sectionKey,
            revision: ref.read(dataRefreshProvider)[area] ?? 0,
            alwaysRefresh: true,
          )) {
        _queueSectionRefresh(_activeSection, sectionKey);
      }
    }
    final visibleSection = _activeSection;
    ref.listen(dataRefreshProvider, (previous, next) {
      if (area == null) return;
      final revision = next[area] ?? 0;
      if ((previous?[area] ?? 0) == revision) return;
      if (_refreshGate.activate(sectionKey, revision: revision)) {
        _queueSectionRefresh(visibleSection, sectionKey);
      }
    });
    // Check if user is ONLY an uploader (no other roles)
    final isOnlyUploader =
        roles['uploader'] == true &&
        roles['adviser'] != true &&
        roles['pit_lead'] != true &&
        roles['documenter'] != true &&
        roles['pit_instructor'] != true;

    // Show sidebar for all faculty roles (unless uploader-only)
    final showSidebar = !isOnlyUploader;

    // If user is only uploader, show uploader dashboard directly
    if (isOnlyUploader && _activeSection != 'profile') {
      return Scaffold(
        backgroundColor: DefensysTokens.backgroundOf(context),
        body: const UploaderDashboard(showNotificationBell: true),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= DefensysTokens.minDesktopWidth;
        final sidebar = showSidebar
            ? _buildPermanentSidebar(
                roles,
                isWide: isWide,
                isCollapsed: isWide && _isCollapsed,
                onToggleCollapse: isWide ? _toggleCollapse : null,
              )
            : null;

        final mainColumn = Column(
          children: [
            _buildTopBar(
              showMenuButton: showSidebar && !isWide,
              showWorkspaceBack: isOnlyUploader && _activeSection == 'profile',
            ),
            Expanded(
              child: OfflineBanner(
                child: _FacultyContentScope(
                  dashboard: this,
                  workspace: _resolvedWorkspace(roles),
                  revision: _navigationEpoch,
                  minutesRevision: _minutesRevision,
                  child: WebSectionStateScope(
                    notifier: _sectionState,
                    child:
                        widget.navigationShell ??
                        widget.routeChild ??
                        _buildSectionContent(
                          dashState,
                          roles,
                          _activeSection,
                          routerState,
                        ),
                  ),
                ),
              ),
            ),
          ],
        );

        if (isWide) {
          return Scaffold(
            backgroundColor: DefensysTokens.backgroundOf(context),
            body: Row(
              children: [
                if (sidebar != null) RepaintBoundary(child: sidebar),
                Expanded(child: RepaintBoundary(child: mainColumn)),
              ],
            ),
          );
        }

        return Scaffold(
          backgroundColor: DefensysTokens.backgroundOf(context),
          drawer: sidebar != null
              ? Drawer(
                  width: DefensysTokens.sidebarWidth,
                  backgroundColor: DefensysTokens.panelOf(context),
                  surfaceTintColor: Colors.transparent,
                  child: sidebar,
                )
              : null,
          body: mainColumn,
        );
      },
    );
  }

  DataArea? _dataAreaForSection(String section) => switch (section) {
    'dashboard' || 'cohort' => DataArea.dashboard,
    'student_teams' => DataArea.teams,
    'rubrics' => DataArea.rubrics,
    'grade_center' => DataArea.grades,
    'curriculum_analytics' => DataArea.analytics,
    'defense_scheduler' || 'pit_events' => DataArea.scheduler,
    'defense_board' => DataArea.defenseBoard,
    'pit_student_import' => DataArea.academicRecords,
    'pit_instructors' => DataArea.users,
    'audit_compliance' => DataArea.audit,
    'deliverables' => DataArea.deliverables,
    'adviser_grading' => DataArea.adviserGrades,
    'weekly_reports' => DataArea.weeklyReports,
    'documenter_records' => DataArea.documenter,
    'project_archive' || 'repository_audit' => DataArea.repository,
    _ => null,
  };

  void _refreshSectionData(String section) {
    switch (section) {
      case 'dashboard':
        ref
            .read(dashboardProvider('faculty').notifier)
            .fetchDashboardData(silent: true);
        final roles =
            (ref.read(dashboardProvider('faculty')).data?['roles'] as Map?)
                ?.cast<String, dynamic>() ??
            {};
        final workspace = _resolvedWorkspace(roles);
        switch (workspace.type) {
          case FacultyWorkspace.adviser:
            ref
                .read(capstoneDeliverablesProvider.notifier)
                .fetchDeliverables(
                  workspace: 'adviser',
                  scope: 'capstone',
                  yearLevel: '',
                  section: '',
                );
            ref
                .read(adviserDefenseProvider.notifier)
                .fetch(workspace: 'adviser');
            ref.read(adviserGradingProvider.notifier).fetchAll();
          case FacultyWorkspace.pitInstructor:
            ref
                .read(capstoneDeliverablesProvider.notifier)
                .fetchDeliverables(
                  workspace: 'instructor',
                  scope: 'pit',
                  yearLevel: workspace.yearLevel ?? '',
                  section: workspace.section ?? '',
                );
            ref.read(pitInstructorDefenseProvider.notifier).fetch();
          case FacultyWorkspace.documenter:
            ref.read(documenterProvider.notifier).fetchAssignments();
          case FacultyWorkspace.faculty:
            ref.read(repositoryProvider.notifier).fetchForStudent();
          case FacultyWorkspace.pitLead:
            break;
        }
      case 'cohort':
        if (GoRouterState.of(context).uri.queryParameters['tab'] ==
            'panelists') {
          ref.read(panelistPoolProvider.notifier).fetch();
        }
        ref.read(pitLeadCohortProvider.notifier).fetchCohort();
        ref.read(pitInstructorProvider.notifier).fetchAssignments();
        ref.read(academicPeriodProvider.notifier).fetchPeriods();
        ref.read(studentAcademicRecordsProvider.notifier).fetchRecords();
        ref.read(userManagementProvider.notifier).fetchUsers();
      case 'student_teams':
        final roles = (ref.read(dashboardProvider('faculty')).data?['roles'] as Map?)?.cast<String, dynamic>() ?? {};
        final workspace = _resolvedWorkspace(roles);
        ref.read(studentTeamsProvider.notifier).fetchTeams(
          workspace: workspace.type == FacultyWorkspace.pitInstructor ? 'instructor' : 'operations',
          yearLevel: workspace.yearLevel ?? '', section: workspace.section ?? '',
        );
      case 'rubrics':
        ref.read(rubricEngineProvider.notifier).fetchRubrics();
      case 'grade_center':
        ref.read(gradeCenterProvider.notifier).fetchGrades();
      case 'curriculum_analytics':
        final query = ref.read(curriculumExplorerProvider).query;
        final roles =
            (ref.read(dashboardProvider('faculty')).data?['roles'] as Map?)
                ?.cast<String, dynamic>() ?? {};
        final workspace = _resolvedWorkspace(roles);
        final year = const {
          '1st Year': '1', '2nd Year': '2', '3rd Year': '3',
        }[workspace.yearLevel];
        if (workspace.type == FacultyWorkspace.pitLead &&
            year != null && query.scope == 'pit' && query.yearLevel == year) {
          ref.read(curriculumExplorerProvider.notifier).fetch(query);
        }
      case 'defense_scheduler':
      case 'pit_events':
        ref.read(defenseSchedulerProvider.notifier).fetchSchedules();
      case 'defense_board':
        ref.read(defenseBoardProvider.notifier).fetchBoard();
        ref.read(defenseSchedulerProvider.notifier).fetchSchedules();
      case 'pit_student_import':
      case 'pit_instructors':
        ref.read(userManagementProvider.notifier).fetchUsers();
        ref.read(studentAcademicRecordsProvider.notifier).fetchRecords();
      case 'audit_compliance':
        ref.read(systemAuditProvider.notifier).fetch();
      case 'deliverables':
        ref.read(capstoneDeliverablesProvider.notifier).fetchDeliverables();
        ref.read(adviserGradingProvider.notifier).fetchAll();
        if (ref.read(capstoneDeliverablesProvider).scope == 'capstone') {
          ref.read(adviserDefenseProvider.notifier).fetch(workspace: 'adviser');
        } else {
          ref.read(pitInstructorDefenseProvider.notifier).fetch();
        }
      case 'adviser_grading':
        ref.read(adviserGradingProvider.notifier).fetchAll();
      case 'weekly_reports':
        ref.read(capstoneDeliverablesProvider.notifier).fetchDeliverables();
      case 'documenter_records':
        ref.read(documenterProvider.notifier).fetchAssignments();
      case 'project_archive':
      case 'repository_audit':
        ref.read(projectArchiveProvider.notifier).fetchEntries();
    }
  }

  List<WorkspaceOption> _availableWorkspaces(Map<String, dynamic> roles) {
    final workspaces = <WorkspaceOption>[];
    if (roles['pit_lead'] == true && const {'1st Year', '2nd Year', '3rd Year'}.contains(roles['pit_lead_year'])) {
      workspaces.add(
        WorkspaceOption(
          type: FacultyWorkspace.pitLead,
          yearLevel: roles['pit_lead_year']?.toString(),
        ),
      );
    }
    if (roles['adviser'] == true) {
      workspaces.add(const WorkspaceOption(type: FacultyWorkspace.adviser));
    }
    if (roles['pit_instructor'] == true) {
      final sections = roles['pit_instructor_sections'] as List<dynamic>?;
      if (sections != null && sections.isNotEmpty) {
        for (final item in sections) {
          if (item is Map) {
            workspaces.add(
              WorkspaceOption(
                type: FacultyWorkspace.pitInstructor,
                yearLevel: item['year_level']?.toString(),
                section: item['section']?.toString(),
              ),
            );
          }
        }
      } else {
        final years = List<String>.from(roles['pit_instructor_years'] ?? []);
        if (years.isEmpty) {
          workspaces.add(
            const WorkspaceOption(
              type: FacultyWorkspace.pitInstructor,
              yearLevel: '1st Year',
            ),
          );
        } else {
          for (final yr in years) {
            workspaces.add(
              WorkspaceOption(
                type: FacultyWorkspace.pitInstructor,
                yearLevel: yr,
              ),
            );
          }
        }
      }
    }
    if (roles['documenter'] == true) {
      workspaces.add(const WorkspaceOption(type: FacultyWorkspace.documenter));
    }
    if (workspaces.isEmpty) {
      workspaces.add(const WorkspaceOption(type: FacultyWorkspace.faculty));
    }
    return workspaces;
  }

  bool _isSectionSupportedByWorkspace(
    String section,
    FacultyWorkspace workspace,
  ) {
    if (section == 'profile') return true;
    switch (workspace) {
      case FacultyWorkspace.faculty:
        return const {
          'dashboard',
          'project_archive',
          'repository_audit',
          'uploader',
        }.contains(section);
      case FacultyWorkspace.pitLead:
        return const {
          'dashboard',
          'pit_events',
          'rubrics',
          'cohort',
          'pit_student_import',
          'pit_instructors',
          'student_teams',
          'defense_scheduler',
          'defense_board',
          'grade_center',
          'curriculum_analytics',
          'project_archive',
          'repository_audit',
          'audit_compliance',
          'uploader',
        }.contains(section);
      case FacultyWorkspace.adviser:
        return const {
          'dashboard',
          'deliverables',
          'weekly_reports',
          'adviser_grading',
          'defense_board',
          'audit_compliance',
          'uploader',
        }.contains(section);
      case FacultyWorkspace.pitInstructor:
        return const {
          'dashboard',
          'deliverables',
          'student_teams',
          'uploader',
        }.contains(section);
      case FacultyWorkspace.documenter:
        return const {
          'dashboard',
          'documenter_records',
          'uploader',
        }.contains(section);
    }
  }

  WorkspaceOption _resolvedWorkspace(Map<String, dynamic> roles) {
    final available = _availableWorkspaces(roles);
    if (available.isEmpty) {
      return const WorkspaceOption(type: FacultyWorkspace.faculty);
    }

    final routerState = GoRouterState.of(context);
    final sectionFromRoute = FacultyRoutes.sectionForLocation(
      routerState.uri.path,
    );
    final currentSection = sectionFromRoute ?? _activeSection;
    final requested = routerState.uri.queryParameters;
    final key = requested['workspace'];
    if (key != null) {
      for (final option in available) {
        final optionKey = _workspaceKey(option.type);
        if (optionKey == key &&
            (option.yearLevel == null || option.yearLevel == requested['workspaceYear']) &&
            (option.section == null || option.section == requested['workspaceSection'])) {
          return option;
        }
      }
    }


    if (_activeWorkspaceOption != null &&
        available.contains(_activeWorkspaceOption) &&
        _isSectionSupportedByWorkspace(
          currentSection,
          _activeWorkspaceOption!.type,
        )) {
      return _activeWorkspaceOption!;
    }

    for (final option in available) {
      if (_isSectionSupportedByWorkspace(currentSection, option.type)) {
        return option;
      }
    }

    return available.first;
  }

  String _workspaceKey(FacultyWorkspace type) => switch (type) {
    FacultyWorkspace.adviser => 'adviser',
    FacultyWorkspace.pitLead => 'pit_lead',
    FacultyWorkspace.pitInstructor => 'instructor',
    FacultyWorkspace.documenter => 'documenter',
    FacultyWorkspace.faculty => 'faculty',
  };

  String _workspaceLocation(String path, WorkspaceOption option,
      {Map<String, String> parameters = const {}}) =>
    StaffWorkspace(_workspaceKey(option.type), '',
      year: option.yearLevel, section: option.section).at(path, parameters: parameters);

  String _workspaceLabel(WorkspaceOption ws) {
    switch (ws.type) {
      case FacultyWorkspace.faculty:
        return 'Faculty Portal';
      case FacultyWorkspace.pitLead:
        final year = ws.yearLevel ?? 'Unscoped';
        return 'PIT Lead · $year';
      case FacultyWorkspace.adviser:
        return 'Project Adviser';
      case FacultyWorkspace.pitInstructor:
        final year = ws.yearLevel ?? 'Unscoped';
        final sec = ws.section;
        if (sec != null && sec.isNotEmpty) {
          return 'PIT Instructor · $year ($sec)';
        }
        return 'PIT Instructor · $year';
      case FacultyWorkspace.documenter:
        return 'Minutes Documenter';
    }
  }

  void _clearWorkspaceData() {
    // Shared providers must not carry rows, filters or late responses into
    // another role's workspace. Server policies still authorize every request.
    ref.invalidate(studentTeamsProvider);
    ref.invalidate(capstoneDeliverablesProvider);
    ref.invalidate(defenseBoardProvider);
    ref.invalidate(defenseSchedulerProvider);
    ref.invalidate(gradeCenterProvider);
    ref.invalidate(curriculumExplorerProvider);
    ref.invalidate(adviserDefenseProvider);
    ref.invalidate(pitInstructorDefenseProvider);
    ref.invalidate(adviserGradingProvider);
    ref.invalidate(weeklyProgressProvider);
    ref.invalidate(documenterProvider);
    ref.invalidate(reDemoDocumenterProvider);
  }

  void _goToSection(
    String section, {
    Map<String, String>? queryParameters,
    WorkspaceOption? workspace,
  }) async {
    final hasUnsaved = ref.read(unsavedChangesProvider);
    if (hasUnsaved) {
      final saveDraftCallback = ref.read(unsavedChangesSaveDraftProvider);
      final action = await showDiscardUnsavedChangesDialog(
        context,
        onSaveDraft: saveDraftCallback,
      );
      if (action == UnsavedChangesAction.cancel || !mounted) return;
      if (action == UnsavedChangesAction.saveDraft &&
          saveDraftCallback != null) {
        final ok = await saveDraftCallback();
        if (!ok || !mounted) return;
      }
    }
    ref.read(unsavedChangesSaveDraftProvider.notifier).setCallback(null);
    ref.read(unsavedChangesProvider.notifier).setDirty(false);
    if (hasUnsaved) {
      final sourcePath = FacultyRoutes.pathForSection(_activeSection);
      _sectionState.reset(sourcePath);
      context.go(sourcePath);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final currentRoles =
        (ref.read(dashboardProvider('faculty')).data?['roles'] as Map?)
            ?.cast<String, dynamic>() ??
        {};
    final option = workspace ?? _resolvedWorkspace(currentRoles);
    final switchingWorkspace =
        _activeWorkspaceOption != null && option != _activeWorkspaceOption;
    if (workspace != null) {
      if (switchingWorkspace) {
        _clearWorkspaceData();
        _navigationEpoch++;
        _workspaceSections.clear();
      }
      setState(() => _activeWorkspaceOption = workspace);
    }
    final path = FacultyRoutes.pathForSection(section);
    final reselectingGrades =
        section == 'grade_center' && _activeSection == section;
    if ((queryParameters == null || queryParameters.isEmpty) &&
        !switchingWorkspace &&
        resumeWebSection(
          widget.navigationShell,
          path,
          initialLocation:
              !_workspaceSections.contains(section) || reselectingGrades,
        )) {
      return;
    }
    context.go(
      _workspaceLocation(path, option, parameters: queryParameters ?? {}),
    );
  }

  void _afterSidebarAction(bool isWide, VoidCallback action) {
    if (!isWide && mounted) {
      Navigator.of(context).pop();
    }
    action();
  }

  String? _topSemesterLabel(
    Map<String, dynamic>? activePeriod,
    dynamic dashboardLabel,
  ) {
    if (activePeriod != null) {
      return 'Active Sem: ${activePeriod['school_year'] ?? 'Configured'}';
    }

    final label = dashboardLabel?.toString().trim() ?? '';
    if (label.isEmpty || label == 'Not configured' || label == 'Loading...') {
      return null;
    }

    final schoolYear = RegExp(r'\d{4}-\d{4}').firstMatch(label)?.group(0);
    return 'Active Sem: ${schoolYear ?? label}';
  }

  Widget _buildTopBar({
    required bool showMenuButton,
    bool showWorkspaceBack = false,
  }) {
    final activeSemester = ref.watch(
      academicPeriodProvider.select((s) => s.activeSemester),
    );
    final dashboardActiveSemester = ref.watch(
      dashboardProvider('faculty').select((s) => s.data?['active_semester']),
    );
    final semesterLabel = _topSemesterLabel(
      activeSemester,
      dashboardActiveSemester,
    );
    final roles =
        (ref.watch(dashboardProvider('faculty')).data?['roles'] as Map?)
            ?.cast<String, dynamic>() ??
        {};
    final workspace = _resolvedWorkspace(roles);
    final inbox = _activeSection == 'uploader'
        ? 'uploader'
        : switch (workspace.type) {
            FacultyWorkspace.faculty => 'faculty',
            FacultyWorkspace.pitLead => 'pit_lead',
            FacultyWorkspace.adviser => 'adviser',
            FacultyWorkspace.pitInstructor => 'pit_instructor',
            FacultyWorkspace.documenter => 'documenter',
          };
    return Container(
      height: DefensysTokens.topNavHeight,
      padding: EdgeInsets.only(left: showMenuButton ? 8 : 32, right: 40),
      decoration: BoxDecoration(
        color: DefensysTokens.panelOf(context),
        border: Border(
          bottom: BorderSide(color: DefensysTokens.borderOf(context), width: 1),
        ),
      ),
      child: Row(
        children: [
          if (showWorkspaceBack)
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              tooltip: 'Back to uploader workspace',
              onPressed: () => _goToSection('uploader'),
            ),
          if (showMenuButton) ...[
            Builder(
              builder: (scaffoldContext) => IconButton(
                icon: const Icon(Icons.menu),
                tooltip: 'Open menu',
                onPressed: () => Scaffold.of(scaffoldContext).openDrawer(),
              ),
            ),
            const SizedBox(width: 8),
          ],
          const Expanded(child: DefensysUniversityHeaderBrand()),
          if (WorkspaceAccess.canDocument(
            ref.watch(authProvider).user ?? widget.userData ?? {},
          ))
            IconButton(
              icon: const Icon(Icons.edit_note_rounded),
              tooltip: 'Open documenter app workspace',
              onPressed: () =>
                  switchStaffWorkspace(context, ref, AppRoutes.documenter),
            ),
          if (WorkspaceAccess.canEvaluate(
            ref.watch(authProvider).user ?? widget.userData ?? {},
          ))
            IconButton(
              icon: const Icon(Icons.rate_review_outlined),
              tooltip: 'Panelist evaluations',
              onPressed: () => context.push(AppRoutes.panelist),
            ),
          if (semesterLabel != null) ...[
            DefensysSemesterPill(label: semesterLabel),
            const SizedBox(width: 16),
          ],
          NotificationsBell(
            workspace: inbox,
            workspaceLabel: inbox == 'uploader'
                ? 'Uploader'
                : _workspaceLabel(workspace),
          ),
          const SizedBox(width: 10),
          const DefensysThemeToggle(),
        ],
      ),
    );
  }

  String _roleBadgeText(FacultyWorkspace workspace) {
    switch (workspace) {
      case FacultyWorkspace.pitLead:
        return 'PIT Lead';
      case FacultyWorkspace.adviser:
        return 'Adviser';
      case FacultyWorkspace.pitInstructor:
        return 'Instructor';
      case FacultyWorkspace.documenter:
        return 'Documenter';
      case FacultyWorkspace.faculty:
        return 'Faculty';
    }
  }

  Widget _buildPermanentSidebar(
    Map<String, dynamic> roles, {
    required bool isWide,
    required bool isCollapsed,
    VoidCallback? onToggleCollapse,
  }) {
    final workspaceOption = _resolvedWorkspace(roles);
    if (_activeWorkspaceOption != workspaceOption) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _activeWorkspaceOption != workspaceOption) {
          final wasInitialized = _activeWorkspaceOption != null;
          if (wasInitialized) _clearWorkspaceData();
          setState(() {
            _activeWorkspaceOption = workspaceOption;
            if (wasInitialized) {
              _navigationEpoch++;
              _workspaceSections.clear();
              _selectedMinutesScheduleId = null;
              _selectedMinutesSection = null;
            }
          });
        }
      });
    }

    final facultyName =
        widget.userData?['name']?.toString() ??
        ref
            .read(dashboardProvider('faculty'))
            .data?['faculty']?['name']
            ?.toString() ??
        'Faculty';

    final groups = _sidebarGroupsForWorkspace(
      workspaceOption,
      roles,
      isWide: isWide,
    );

    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      width: isCollapsed ? 68.0 : DefensysTokens.sidebarWidth,
      decoration: BoxDecoration(
        color: DefensysTokens.panelOf(context),
        border: Border(
          right: BorderSide(color: DefensysTokens.borderOf(context), width: 1),
        ),
      ),
      child: Column(
        children: [
          // Header / Brand area
          if (isCollapsed)
            SizedBox(
              height: 64,
              width: 68,
              child: Center(
                child: IconButton(
                  icon: const _SidebarPanelIcon(size: 20),
                  tooltip: 'Expand sidebar',
                  splashRadius: 18,
                  onPressed: onToggleCollapse,
                ),
              ),
            )
          else
            Container(
              height: 64,
              padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
              child: Row(
                children: [
                  const DefensysLogoMark(
                    size: 30,
                    colorMode: DefensysLogoColorMode.brand,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                'DefenSYS',
                                style: TextStyle(
                                  fontFamily: DefensysTokens.fontFamily,
                                  color: isDark
                                      ? const Color(0xFFF4F4F5)
                                      : const Color(0xFF0F172A),
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.3,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.clip,
                                softWrap: false,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? const Color(0xFF28272D)
                                    : const Color(0xFFF1F5F9),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: DefensysTokens.borderOf(context),
                                ),
                              ),
                              child: Text(
                                _roleBadgeText(workspaceOption.type),
                                style: TextStyle(
                                  fontFamily: DefensysTokens.fontFamily,
                                  color: isDark
                                      ? const Color(0xFFA1A1AA)
                                      : const Color(0xFF475569),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          workspaceOption.type == FacultyWorkspace.pitLead &&
                                  workspaceOption.yearLevel != null
                              ? 'PIT Sub-Admin · ${workspaceOption.yearLevel}'
                              : 'Academic Portal',
                          style: TextStyle(
                            fontFamily: DefensysTokens.fontFamily,
                            color: isDark
                                ? const Color(0xFF71717A)
                                : const Color(0xFF94A3B8),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          softWrap: false,
                        ),
                      ],
                    ),
                  ),
                  if (onToggleCollapse != null)
                    IconButton(
                      icon: const _SidebarPanelIcon(size: 18),
                      tooltip: 'Collapse sidebar',
                      constraints: const BoxConstraints(),
                      padding: const EdgeInsets.all(6),
                      splashRadius: 16,
                      onPressed: onToggleCollapse,
                    ),
                ],
              ),
            ),

          StaffWorkspaceSwitcher(
            // This is the web faculty dashboard; being explicit keeps VM widget tests faithful.
            isWeb: true,
            collapsed: isCollapsed,
            currentLocation: _workspaceLocation(
              FacultyRoutes.pathForSection(_activeSection), workspaceOption),
            userOverride: {
              ...?ref.watch(authProvider).user,
              'staff_workspaces': roles,
            },
          ),

          // Hairline divider below header
          Divider(
            height: 1,
            thickness: 1,
            color: DefensysTokens.borderOf(context),
          ),

          // Scrollable Navigation List (Clean direct groups)
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(top: 8, bottom: 8),
              children: [
                for (int i = 0; i < groups.length; i++) ...[
                  if (i > 0) SizedBox(height: isCollapsed ? 8 : 20),
                  if (groups[i].title.isNotEmpty || isCollapsed) ...[
                    _FacultySectionHeader(
                      title: groups[i].title,
                      isCollapsed: isCollapsed,
                      isFirst: i == 0,
                    ),
                    const SizedBox(height: 4),
                  ],
                  for (final e in groups[i].entries)
                    _FacultyNavItem(
                      icon: e.icon,
                      label: e.label,
                      isActive: e.isActive,
                      onTap: e.onTap,
                      isCollapsed: isCollapsed,
                      badgeCount: e.badgeCount,
                      taskScope: e.taskScope,
                    ),
                ],
              ],
            ),
          ),

          // Hairline divider above profile
          Divider(
            height: 1,
            thickness: 1,
            color: DefensysTokens.borderOf(context),
          ),

          // User Profile Card
          _buildUserProfileCard(
            facultyName: facultyName,
            roleLabel: _workspaceLabel(workspaceOption),
            isWide: isWide,
            isCollapsed: isCollapsed,
          ),
        ],
      ),
    );
  }

  Widget _buildUserProfileCard({
    required String facultyName,
    required String roleLabel,
    required bool isWide,
    required bool isCollapsed,
  }) {
    final user = ref.watch(authProvider).user ?? widget.userData;
    final avatarUrl = user?['avatar'] != null
        ? ApiConfig.publicMediaUrl(user!['avatar'] as String)
        : null;

    final isDark = Theme.of(context).brightness == Brightness.dark;

    final popupItems = <PopupMenuEntry<String>>[
      PopupMenuItem(
        value: 'profile',
        height: 38,
        child: Row(
          children: [
            Icon(
              Icons.person_outline_rounded,
              size: 16,
              color: isDark ? const Color(0xFFA1A1AA) : const Color(0xFF475569),
            ),
            const SizedBox(width: 10),
            Text(
              'Profile',
              style: TextStyle(
                fontFamily: DefensysTokens.fontFamily,
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: isDark
                    ? const Color(0xFFF4F4F5)
                    : const Color(0xFF0F172A),
              ),
            ),
          ],
        ),
      ),
      PopupMenuItem(
        value: 'signature',
        height: 38,
        child: Row(
          children: [
            Icon(
              Icons.draw_outlined,
              size: 16,
              color: isDark ? const Color(0xFFA1A1AA) : const Color(0xFF475569),
            ),
            const SizedBox(width: 10),
            Text(
              'E-Signature',
              style: TextStyle(
                fontFamily: DefensysTokens.fontFamily,
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: isDark
                    ? const Color(0xFFF4F4F5)
                    : const Color(0xFF0F172A),
              ),
            ),
          ],
        ),
      ),
      const PopupMenuDivider(height: 1),
      PopupMenuItem(
        value: 'logout',
        height: 38,
        child: Row(
          children: const [
            Icon(Icons.logout_rounded, size: 16, color: Color(0xFFDC2626)),
            SizedBox(width: 10),
            Text(
              'Log Out',
              style: TextStyle(
                fontFamily: DefensysTokens.fontFamily,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFFDC2626),
              ),
            ),
          ],
        ),
      ),
    ];

    void handleSelect(String value) async {
      if (value == 'profile') {
        _afterSidebarAction(isWide, () => _goToSection('profile'));
      } else if (value == 'signature') {
        if (!isWide && mounted) {
          Navigator.of(context).pop();
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          showDialog(
            context: context,
            builder: (context) => const ESignatureUploadDialog(),
          );
        });
      } else if (value == 'logout') {
        if (!isWide && mounted) {
          Navigator.of(context).pop();
        }
        final hasUnsaved = ref.read(unsavedChangesProvider);
        if (hasUnsaved) {
          final saveDraftCallback = ref.read(unsavedChangesSaveDraftProvider);
          final action = await showDiscardUnsavedChangesDialog(
            context,
            onSaveDraft: saveDraftCallback,
          );
          if (action == UnsavedChangesAction.cancel || !mounted) return;
          if (action == UnsavedChangesAction.saveDraft &&
              saveDraftCallback != null) {
            final ok = await saveDraftCallback();
            if (!ok || !mounted) return;
          }
        }
        if (await confirmLogout(context)) {
          ref.read(unsavedChangesProvider.notifier).setDirty(false);
          await ref.read(authProvider.notifier).logout();
        }
      }
    }

    if (isCollapsed) {
      return Container(
        margin: const EdgeInsets.fromLTRB(0, 8, 0, 12),
        height: 54,
        alignment: Alignment.center,
        child: PopupMenuButton<String>(
          tooltip: '$facultyName ($roleLabel)',
          offset: const Offset(50, 0),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: DefensysTokens.borderOf(context), width: 1),
          ),
          color: DefensysTokens.panelOf(context),
          elevation: 4,
          onSelected: handleSelect,
          itemBuilder: (context) => popupItems,
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: isDark
                    ? DefensysTokens.mistMaroon.withValues(alpha: 0.4)
                    : DefensysTokens.maroon.withValues(alpha: 0.25),
                width: 1.5,
              ),
              color: isDark ? DefensysTokens.mistMaroon : DefensysTokens.maroon,
              image: avatarUrl != null
                  ? DecorationImage(
                      image: NetworkImage(avatarUrl),
                      fit: BoxFit.cover,
                    )
                  : null,
            ),
            child: avatarUrl == null
                ? const Center(
                    child: Icon(
                      Icons.school_rounded,
                      color: Colors.white,
                      size: 16,
                    ),
                  )
                : null,
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF28272D) : const Color(0xFFFAFAFA),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: DefensysTokens.borderOf(context), width: 1),
      ),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: isDark
                            ? DefensysTokens.mistMaroon.withValues(alpha: 0.35)
                            : DefensysTokens.maroon.withValues(alpha: 0.25),
                        width: 1.5,
                      ),
                      color: isDark
                          ? DefensysTokens.mistMaroon
                          : DefensysTokens.maroon,
                      image: avatarUrl != null
                          ? DecorationImage(
                              image: NetworkImage(avatarUrl),
                              fit: BoxFit.cover,
                            )
                          : null,
                    ),
                    child: avatarUrl == null
                        ? const Center(
                            child: Icon(
                              Icons.school_rounded,
                              color: Colors.white,
                              size: 16,
                            ),
                          )
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          facultyName,
                          style: TextStyle(
                            fontFamily: DefensysTokens.fontFamily,
                            color: isDark
                                ? const Color(0xFFF4F4F5)
                                : const Color(0xFF0F172A),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          softWrap: false,
                        ),
                        const SizedBox(height: 1),
                        Text(
                          roleLabel,
                          style: TextStyle(
                            fontFamily: DefensysTokens.fontFamily,
                            color: isDark
                                ? const Color(0xFFA1A1AA)
                                : const Color(0xFF64748B),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          softWrap: false,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Account options',
            icon: Icon(
              Icons.more_horiz_rounded,
              color: isDark ? const Color(0xFFA1A1AA) : const Color(0xFF64748B),
              size: 18,
            ),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            splashRadius: 16,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(
                color: DefensysTokens.borderOf(context),
                width: 1,
              ),
            ),
            color: DefensysTokens.panelOf(context),
            elevation: 4,
            offset: const Offset(0, -100),
            onSelected: handleSelect,
            itemBuilder: (context) => popupItems,
          ),
        ],
      ),
    );
  }

  /// Open PIT Lead overview tasks per sidebar section, mirroring the admin
  /// sidebar badges (one per action item routed to that section).
  Map<String, int> _pitLeadSidebarCounts() {
    final overview = ref
        .read(dashboardProvider('faculty'))
        .data?['pit_lead_overview'];
    final items = overview is Map ? overview['action_items'] : null;
    final counts = <String, int>{};
    if (items is! List) return counts;
    for (final item in items.whereType<Map>()) {
      final section = switch (item['target_section']) {
        'pit_events' || 'defenseStages' => 'pit_events',
        'pit_instructors' || 'cohort' || 'userManagement' => 'cohort',
        'student_teams' || 'studentTeams' => 'student_teams',
        'defense_scheduler' || 'defenseBoardReadiness' => 'defense_board',
        'grade_center' || 'gradeCenter' => 'grade_center',
        _ => null,
      };
      if (section != null) counts[section] = (counts[section] ?? 0) + 1;
    }
    return counts;
  }

  List<_FacultyNavGroup> _sidebarGroupsForWorkspace(
    WorkspaceOption option,
    Map<String, dynamic> roles, {
    required bool isWide,
  }) {
    List<_FacultyNavGroup> groups;
    FacultyTaskScope taskScope(FacultyTaskWorkspace workspace) => (
      workspace: workspace,
      yearLevel: option.yearLevel ?? '',
      section: option.section ?? '',
    );
    switch (option.type) {
      case FacultyWorkspace.faculty:
        groups = [
          _FacultyNavGroup(
            title: 'Repository',
            entries: [
              _FacultyNavEntry(
                section: 'project_archive',
                icon: Icons.folder_rounded,
                label: 'Research Repository',
                isActive:
                    _activeSection == 'project_archive' ||
                    _activeSection == 'repository_audit' ||
                    _activeSection == 'dashboard',
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('project_archive'),
                ),
              ),
            ],
          ),
        ];
        break;

      case FacultyWorkspace.pitLead:
        final taskCounts = _pitLeadSidebarCounts();
        groups = [
          _FacultyNavGroup(
            title: '',
            entries: [
              _FacultyNavEntry(
                section: 'dashboard',
                icon: Icons.show_chart_rounded,
                label: 'Overview',
                isActive: _activeSection == 'dashboard',
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('dashboard'),
                ),
              ),
            ],
          ),
          _FacultyNavGroup(
            title: 'Semester Setup',
            entries: [
              _FacultyNavEntry(
                section: 'pit_events',
                icon: Icons.event_note_rounded,
                label: 'PIT Events',
                isActive: _activeSection == 'pit_events',
                badgeCount: taskCounts['pit_events'] ?? 0,
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('pit_events'),
                ),
              ),
              _FacultyNavEntry(
                section: 'rubrics',
                icon: Icons.checklist_rounded,
                label: 'Rubrics',
                isActive: _activeSection == 'rubrics',
                onTap: () =>
                    _afterSidebarAction(isWide, () => _goToSection('rubrics')),
              ),
            ],
          ),
          _FacultyNavGroup(
            title: 'Roster & Teams',
            entries: [
              _FacultyNavEntry(
                section: 'cohort',
                icon: Icons.manage_accounts_rounded,
                label: 'Cohort & Instructors',
                isActive:
                    _activeSection == 'cohort' ||
                    _activeSection == 'pit_student_import' ||
                    _activeSection == 'pit_instructors',
                badgeCount: taskCounts['cohort'] ?? 0,
                onTap: () =>
                    _afterSidebarAction(isWide, () => _goToSection('cohort')),
              ),
              _FacultyNavEntry(
                section: 'student_teams',
                icon: Icons.groups_rounded,
                label: 'PIT Teams',
                isActive: _activeSection == 'student_teams',
                badgeCount: taskCounts['student_teams'] ?? 0,
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('student_teams'),
                ),
              ),
            ],
          ),
          _FacultyNavGroup(
            title: 'Defense & Grading',
            entries: [
              _FacultyNavEntry(
                section: 'defense_board',
                icon: Icons.view_agenda_rounded,
                label: 'Defense Schedule',
                isActive:
                    _activeSection == 'defense_board' ||
                    _activeSection == 'defense_scheduler',
                badgeCount: taskCounts['defense_board'] ?? 0,
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('defense_board'),
                ),
              ),
              _FacultyNavEntry(
                section: 'grade_center',
                icon: Icons.grade_rounded,
                label: 'Evaluation & Grades',
                isActive: _activeSection == 'grade_center',
                badgeCount: taskCounts['grade_center'] ?? 0,
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('grade_center'),
                ),
              ),
            ],
          ),
          _FacultyNavGroup(
            title: 'Archive & Reports',
            entries: [
              _FacultyNavEntry(
                section: 'project_archive',
                icon: Icons.folder_rounded,
                label: 'Project Archive',
                isActive:
                    _activeSection == 'project_archive' ||
                    _activeSection == 'repository_audit',
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('project_archive'),
                ),
              ),
              _FacultyNavEntry(
                section: 'curriculum_analytics',
                icon: Icons.manage_search_rounded,
                label: 'Curriculum Analytics',
                isActive: _activeSection == 'curriculum_analytics',
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('curriculum_analytics'),
                ),
              ),
              _FacultyNavEntry(
                section: 'audit_compliance',
                icon: Icons.summarize_outlined,
                label: 'Reports & Logs',
                isActive: _activeSection == 'audit_compliance',
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('audit_compliance'),
                ),
              ),
            ],
          ),
        ];
        break;

      case FacultyWorkspace.adviser:
        groups = [
          _FacultyNavGroup(
            title: '',
            entries: [
              _FacultyNavEntry(
                section: 'dashboard',
                icon: Icons.show_chart_rounded,
                label: 'Overview',
                isActive: _activeSection == 'dashboard',
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('dashboard'),
                ),
              ),
            ],
          ),
          _FacultyNavGroup(
            title: 'Advising',
            entries: [
              _FacultyNavEntry(
                section: 'deliverables',
                icon: Icons.folder_open_rounded,
                label: 'Capstone Teams',
                taskScope: taskScope(FacultyTaskWorkspace.adviser),
                isActive: const {
                  'deliverables',
                  'weekly_reports',
                  'adviser_grading',
                  'defense_board',
                  'audit_compliance',
                }.contains(_activeSection),
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('deliverables'),
                ),
              ),
            ],
          ),
        ];
        break;

      case FacultyWorkspace.pitInstructor:
        groups = [
          _FacultyNavGroup(
            title: '',
            entries: [
              _FacultyNavEntry(
                section: 'dashboard',
                icon: Icons.show_chart_rounded,
                label: 'Overview',
                isActive: _activeSection == 'dashboard',
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('dashboard'),
                ),
              ),
            ],
          ),
          _FacultyNavGroup(
            title: 'Instruction',
            entries: [
              _FacultyNavEntry(
                section: 'deliverables',
                icon: Icons.folder_open_rounded,
                label: 'PIT Teams',
                isActive: _activeSection == 'deliverables',
                taskScope: taskScope(FacultyTaskWorkspace.pitInstructor),
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection('deliverables'),
                ),
              ),
            ],
          ),
        ];
        break;

      case FacultyWorkspace.documenter:
        groups = [
          _FacultyNavGroup(
            title: 'Documentation',
            entries: [
              _FacultyNavEntry(
                section: 'dashboard',
                icon: Icons.assignment_rounded,
                label: 'Assignments',
                isActive: _activeSection == 'dashboard',
                taskScope: taskScope(FacultyTaskWorkspace.documenter),
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection(
                    'dashboard',
                    workspace: const WorkspaceOption(
                      type: FacultyWorkspace.documenter,
                    ),
                  ),
                ),
              ),
              _FacultyNavEntry(
                section: 'documenter_records',
                icon: Icons.folder_rounded,
                label: 'Records',
                isActive: _activeSection == 'documenter_records',
                onTap: () => _afterSidebarAction(
                  isWide,
                  () => _goToSection(
                    'documenter_records',
                    workspace: const WorkspaceOption(
                      type: FacultyWorkspace.documenter,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ];
        break;
    }

    if (roles['uploader'] == true) {
      groups.add(
        _FacultyNavGroup(
          title: 'Tools',
          entries: [
            _FacultyNavEntry(
              section: 'uploader',
              icon: Icons.upload_file_rounded,
              label: 'Upload Documents',
              isActive: _activeSection == 'uploader',
              onTap: () =>
                  _afterSidebarAction(isWide, () => _goToSection('uploader')),
            ),
          ],
        ),
      );
    }

    return groups;
  }

  Widget _buildSectionContent(
    DashboardState dashState,
    Map<String, dynamic> roles,
    String activeSection,
    GoRouterState routerState,
  ) {
    if (activeSection == 'profile') {
      return const ProfileScreen(showAppBar: false);
    }
    if (dashState.data == null) {
      return dashState.error != null
          ? Center(child: Text(dashState.error!))
          : const Center(child: CircularProgressIndicator());
    }
    if (activeSection == _selectedMinutesSection &&
        _selectedMinutesScheduleId != null) {
      return MinutesFormScreen(
        scheduleId: _selectedMinutesScheduleId!,
        isReDemo: _selectedMinutesIsReDemo,
        onBack: () {
          setState(() {
            _selectedMinutesScheduleId = null;
            _selectedMinutesSection = null;
            _minutesRevision++;
          });
          ref.read(dashboardProvider('faculty').notifier).fetchDashboardData();
          ref.read(documenterProvider.notifier).fetchAssignments();
        },
      );
    }

    final workspaceOption = _resolvedWorkspace(roles);
    final facultyName =
        widget.userData?['name']?.toString() ??
        dashState.data?['faculty']?['name']?.toString() ??
        'Faculty';

    if (!_isSectionSupportedByWorkspace(activeSection, workspaceOption.type)) {
      return workspaceOption.type == FacultyWorkspace.faculty
          ? const RepositoryTab()
          : SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: _buildWorkspaceDashboard(
                workspace: workspaceOption.type,
                dashState: dashState,
                facultyName: facultyName,
                yearLevel: workspaceOption.yearLevel,
                section: workspaceOption.section,
              ),
            );
    }

    switch (activeSection) {
      case 'documenter_records':
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: DocumenterDashboardContent(
            data: dashState.data,
            facultyName: facultyName,
            recordsOnly: true,
            onOpenMinutes: (id) => _openDocumenterMinutes(id, activeSection),
            onOpenReDemoMinutes: (id) =>
                _openDocumenterMinutes(id, activeSection, isReDemo: true),
          ),
        );
      case 'deliverables':
        final ws = _resolvedWorkspace(roles);
        final initialScope =
            (ws.type == FacultyWorkspace.pitLead ||
                ws.type == FacultyWorkspace.pitInstructor)
            ? 'pit'
            : 'capstone';
        final queryParams = routerState.uri.queryParameters;
        final teamIdParam = queryParams['teamId'];
        final tabParam = queryParams['tab'];
        final initialTeamId = teamIdParam != null
            ? int.tryParse(teamIdParam)
            : null;
        final initialTab = tabParam != null ? int.tryParse(tabParam) : null;
        final initialStage = queryParams['stage'];
        return TeamDeliverablesScreen(
          key: ValueKey(
            'deliverables_${initialTeamId ?? 'all'}_${initialTab ?? 'default'}_${initialStage ?? 'default'}',
          ),
          initialScope: initialScope,
          isAdviser: ws.type == FacultyWorkspace.adviser,
          isPitInstructor: ws.type == FacultyWorkspace.pitInstructor,
          pitYearLevel:
              (ws.type == FacultyWorkspace.pitLead ||
                  ws.type == FacultyWorkspace.pitInstructor)
              ? ws.yearLevel
              : null,
          pitSection: ws.type == FacultyWorkspace.pitInstructor
              ? ws.section
              : null,
          initialTeamId: initialTeamId,
          initialTab: initialTab,
          initialStage: initialStage,
        );
      case 'weekly_reports':
        if (workspaceOption.type == FacultyWorkspace.adviser) {
          final teamId = int.tryParse(
            routerState.uri.queryParameters['teamId'] ?? '',
          );
          return TeamDeliverablesScreen(
            initialScope: 'capstone',
            isAdviser: true,
            initialTeamId: teamId,
            initialTab: 0,
          );
        }
        return const TeamDeliverablesScreen(initialScope: 'capstone');
      case 'adviser_grading':
        final queryParams = routerState.uri.queryParameters;
        final teamIdParam = queryParams['teamId'];
        final tabParam = queryParams['tab'];
        final initialTeamId = teamIdParam != null
            ? int.tryParse(teamIdParam)
            : null;
        final initialTab = tabParam != null ? int.tryParse(tabParam) : null;
        return TeamDeliverablesScreen(
          initialScope: 'capstone',
          isAdviser: true,
          initialTeamId: initialTeamId,
          initialTab: initialTab ?? 1,
        );
      case 'cohort':
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: PitLeadCohortScreen(
            onCreateTeam: () => _goToSection('student_teams'),
            initialInstructors:
                routerState.uri.queryParameters['tab'] == 'instructors',
            initialTab: routerState.uri.queryParameters['tab'],
            initialPanelistSection:
                const {
                  'requests',
                  'history',
                }.contains(routerState.uri.queryParameters['section'])
                ? routerState.uri.queryParameters['section']!
                : 'faculty',
            initialPanelistRequestId: int.tryParse(
              routerState.uri.queryParameters['request'] ?? '',
            ),
            initialFacultyIds: PanelistRoutes.facultyIds(
              routerState.uri.queryParameters['faculty'],
            ),
            returnTo: routerState.uri.queryParameters['returnTo'],
            onTabChanged: (tab) =>
                _goToSection('cohort', queryParameters: {'tab': tab}),
            onPanelistSectionChanged: (section) => _goToSection(
              'cohort',
              queryParameters: {
                ...routerState.uri.queryParameters,
                'tab': 'panelists',
                'section': section,
              }..remove('request'),
            ),
            onPanelistRequestChanged: (id) => _goToSection(
              'cohort',
              queryParameters: {
                ...routerState.uri.queryParameters,
                'tab': 'panelists',
                if (id != null)
                  'section':
                      routerState.uri.queryParameters['section'] == 'history'
                      ? 'history'
                      : 'requests',
                if (id != null) 'request': '$id',
              }..removeWhere((key, _) => key == 'request' && id == null),
            ),
          ),
        );
      case 'pit_student_import':
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: const PitStudentImportScreen(),
        );
      case 'student_teams':
        final ws = _resolvedWorkspace(roles);
        final mode = ws.type == FacultyWorkspace.pitInstructor
            ? TeamListMode.pitInstructor
            : TeamListMode.pitLead;
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: StudentTeamsScreen(
            mode: mode,
            pitYearLevel:
                (ws.type == FacultyWorkspace.pitLead ||
                    ws.type == FacultyWorkspace.pitInstructor)
                ? ws.yearLevel
                : null,
            pitSection: ws.type == FacultyWorkspace.pitInstructor
                ? ws.section
                : null,
          ),
        );
      case 'pit_events':
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: PitEventsManagementScreen(
            initialCreate:
                routerState.uri.queryParameters['action'] == 'create',
          ),
        );
      case 'curriculum_analytics':
        if (workspaceOption.type != FacultyWorkspace.pitLead) {
          return const Center(
            child: Text('Curriculum analytics requires a PIT Lead assignment.'),
          );
        }
        return CurriculumAnalyticsScreen(
          key: ValueKey('pit-curriculum-${workspaceOption.yearLevel}'),
          pitYearLevel: workspaceOption.yearLevel ?? '',
        );
      case 'pit_instructors':
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: PitInstructorAssignmentScreen(
            initialSection: routerState.uri.queryParameters['section'],
          ),
        );
      case 'project_archive':
      case 'repository_audit':
        final ws = _resolvedWorkspace(roles);
        if (ws.type == FacultyWorkspace.faculty) {
          return const RepositoryTab();
        }
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: const ProjectArchiveScreen(),
        );
      case 'audit_compliance':
        if (workspaceOption.type == FacultyWorkspace.adviser) {
          return const TeamDeliverablesScreen(
            initialScope: 'capstone',
            isAdviser: true,
            initialTab: 1,
          );
        }
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: const AuditComplianceScreen(),
        );
      case 'uploader':
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: const UploaderDashboard(),
        );
      case 'defense_scheduler':
        final user = ref.watch(authProvider).user;
        final isAdmin =
            user?['role'] == 'admin' || user?['is_superuser'] == true;
        final isPitLead =
            roles['pit_lead'] == true || user?['is_pit_lead'] == true;
        if (!isAdmin && !isPitLead) {
          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: SizedBox(
              width: double.infinity,
              child: _buildWorkspaceDashboard(
                workspace: workspaceOption.type,
                dashState: dashState,
                facultyName: facultyName,
                yearLevel: workspaceOption.yearLevel,
                section: workspaceOption.section,
              ),
            ),
          );
        }
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: DefenseSchedulerScreen(
            onBack: () => _goToSection('defense_board'),
          ),
        );
      case 'defense_board':
        if (workspaceOption.type == FacultyWorkspace.adviser) {
          return const TeamDeliverablesScreen(
            initialScope: 'capstone',
            isAdviser: true,
            initialTab: 3,
          );
        }
        final isImport =
            routerState.uri.path == FacultyRoutes.defenseScheduleBulkImport;
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: DefenseBoardScreen(initialBulkImport: isImport),
        );
      case 'grade_center':
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: const GradeCenterScreen(),
        );
      case 'rubrics':
        return Container(
          color: DefensysTokens.surfaceOf(context),
          child: const RubricEngineScreen(),
        );
      case 'dashboard':
      default:
        if (workspaceOption.type == FacultyWorkspace.faculty) {
          return const RepositoryTab();
        }
        final capstoneTeams =
            (dashState.data?['capstone_info_teams'] as List?) ?? [];
        final hasCapstoneInfo =
            capstoneTeams.isNotEmpty || roles['capstone_instructor'] == true;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildWorkspaceDashboard(
                  workspace: workspaceOption.type,
                  dashState: dashState,
                  facultyName: facultyName,
                  yearLevel: workspaceOption.yearLevel,
                  section: workspaceOption.section,
                ),
                if (hasCapstoneInfo)
                  CapstoneInstructorInfoSection(
                    capstoneTeams: capstoneTeams,
                    capstoneYears: (roles['capstone_instructor_years'] as List?)
                        ?.cast<String>(),
                  ),
              ],
            ),
          ),
        );
    }
  }

  Widget _buildWorkspaceDashboard({
    required FacultyWorkspace workspace,
    required DashboardState dashState,
    required String facultyName,
    String? yearLevel,
    String? section,
  }) {
    switch (workspace) {
      case FacultyWorkspace.faculty:
        return const RepositoryTab();
      case FacultyWorkspace.pitLead:
        return PitLeadDashboardContent(
          data: dashState.data,
          error: dashState.error,
          refreshing: dashState.isRefreshing,
          facultyName: facultyName,
          onOpenStudentTeams: () => _goToSection('student_teams'),
          onFormTeams: () async {
            await openTeamCreation(
              context, importTab: true, level: '$yearLevel PIT',
            );
            if (!mounted) return;
            ref
                .read(dashboardProvider('faculty').notifier)
                .fetchDashboardData(silent: true);
          },
          onAssignInstructors: () =>
              _goToSection('cohort', queryParameters: {'tab': 'instructors'}),
          onCreatePitEvent: () =>
              _goToSection('pit_events', queryParameters: {'action': 'create'}),
          onOpenScheduler: () => _goToSection('defense_scheduler'),
          onOpenDefenseBoard: () => _goToSection('defense_board'),
          onOpenGradeCenter: () => _goToSection('grade_center'),
          onOpenRubrics: () => _goToSection('rubrics'),
          onOpenCohort: () => _goToSection('cohort'),
          onOpenPitEvents: () => _goToSection('pit_events'),
          onOpenAuditCompliance: () => _goToSection('audit_compliance'),
        );
      case FacultyWorkspace.adviser:
        return AdviserDashboardContent(
          data: dashState.data,
          facultyName: facultyName,
          onOpenGrades: (teamId, stageLabel) => _goToSection(
            'deliverables',
            queryParameters: {
              'teamId': teamId.toString(),
              'tab': '1',
              'stage': stageLabel,
            },
          ),
          onOpenDeliverables: (teamId) => _goToSection(
            'deliverables',
            queryParameters: {
              if (teamId != null) 'teamId': teamId.toString(),
              'tab': '0',
            },
          ),
          onOpenDefense: (teamId, stageLabel) => _goToSection(
            'deliverables',
            queryParameters: {
              if (teamId != null) 'teamId': teamId.toString(),
              'tab': '3',
              if (stageLabel.isNotEmpty) 'stage': stageLabel,
            },
          ),
        );
      case FacultyWorkspace.pitInstructor:
        return PitInstructorDashboardContent(
          data: dashState.data,
          facultyName: facultyName,
          yearLevel: yearLevel,
          section: section,
          onOpenDeliverables: (teamId) => _goToSection(
            'deliverables',
            queryParameters: {
              if (teamId != null) 'teamId': teamId.toString(),
              'tab': '0',
            },
          ),
          onOpenGrading: (teamId) => _goToSection(
            'deliverables',
            queryParameters: {
              if (teamId != null) 'teamId': teamId.toString(),
              'tab': '1',
            },
          ),
        );
      case FacultyWorkspace.documenter:
        return DocumenterDashboardContent(
          data: dashState.data,
          facultyName: facultyName,
          onOpenMinutes: (id) => _openDocumenterMinutes(id, 'dashboard'),
          onOpenReDemoMinutes: (id) =>
              _openDocumenterMinutes(id, 'dashboard', isReDemo: true),
        );
    }
  }

  void _openDocumenterMinutes(
    int scheduleId,
    String section, {
    bool isReDemo = false,
  }) {
    setState(() {
      _selectedMinutesScheduleId = scheduleId;
      _selectedMinutesIsReDemo = isReDemo;
      _selectedMinutesSection = section;
      _minutesRevision++;
    });
  }
}

class _FacultyNavGroup {
  final String title;
  final List<_FacultyNavEntry> entries;

  const _FacultyNavGroup({required this.title, required this.entries});
}

class _FacultyNavEntry {
  final String section;
  final IconData icon;
  final String label;
  final bool isActive;
  final VoidCallback onTap;
  final int badgeCount;

  /// Counts tasks for adviser, instructor and documenter entries.
  final FacultyTaskScope? taskScope;

  const _FacultyNavEntry({
    required this.section,
    required this.icon,
    required this.label,
    required this.isActive,
    required this.onTap,
    this.badgeCount = 0,
    this.taskScope,
  });
}

class _FacultySectionHeader extends StatelessWidget {
  final String title;
  final bool isCollapsed;
  final bool isFirst;

  const _FacultySectionHeader({
    required this.title,
    this.isCollapsed = false,
    this.isFirst = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (isCollapsed) {
      if (isFirst) return const SizedBox(height: 4);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Divider(
          height: 1,
          thickness: 1,
          color: DefensysTokens.borderOf(context),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(16, isFirst ? 6 : 8, 16, 4),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontFamily: DefensysTokens.fontFamily,
          color: isDark ? const Color(0xFFA1A1AA) : const Color(0xFF71717A),
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class _FacultyNavItem extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool isActive;
  final VoidCallback onTap;
  final bool isCollapsed;
  final int badgeCount;
  final FacultyTaskScope? taskScope;

  const _FacultyNavItem({
    required this.icon,
    required this.label,
    required this.isActive,
    required this.onTap,
    this.isCollapsed = false,
    this.badgeCount = 0,
    this.taskScope,
  });

  @override
  State<_FacultyNavItem> createState() => _FacultyNavItemState();
}

class _FacultyNavItemState extends State<_FacultyNavItem> {
  bool _isPressed = false;
  bool _isHovered = false;

  @override
  void didUpdateWidget(covariant _FacultyNavItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive != oldWidget.isActive) {
      if (_isPressed && widget.isActive) {
        _isPressed = false;
      }
    }
  }

  void _handleTapDown(TapDownDetails _) {
    setState(() => _isPressed = true);
  }

  void _handleTapCancel() {
    if (mounted) setState(() => _isPressed = false);
  }

  void _handleTapUp(TapUpDetails _) {
    if (mounted) setState(() => _isPressed = false);
  }

  void _handleTap() {
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeBg = isDark ? DefensysTokens.mistMaroon : DefensysTokens.maroon;
    const activeColor = Colors.white;

    final isHighlighted = widget.isActive || _isPressed;
    final Color? bgColor;
    if (isHighlighted) {
      bgColor = activeBg;
    } else if (_isHovered) {
      bgColor = isDark ? const Color(0xFF28272D) : const Color(0xFFF4F4F5);
    } else {
      bgColor = null;
    }

    final textColor = isHighlighted
        ? activeColor
        : (isDark ? const Color(0xFFF4F4F5) : const Color(0xFF18181B));
    final iconColor = isHighlighted
        ? activeColor
        : (isDark ? const Color(0xFFA1A1AA) : const Color(0xFF52525B));

    if (widget.isCollapsed) {
      return Tooltip(
        message: widget.label,
        waitDuration: const Duration(milliseconds: 300),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _isHovered = true),
            onExit: (_) => setState(() => _isHovered = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: _handleTapDown,
              onTapUp: _handleTapUp,
              onTapCancel: _handleTapCancel,
              onTap: _handleTap,
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Center(
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Icon(widget.icon, size: 18, color: iconColor),
                      Positioned(
                        left: 12,
                        top: -9,
                        child: _FacultyTaskBadge(
                          count: widget.badgeCount,
                          scope: widget.taskScope,
                          color: iconColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1.5),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _isHovered = true),
        onExit: (_) => setState(() => _isHovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: _handleTapDown,
          onTapUp: _handleTapUp,
          onTapCancel: _handleTapCancel,
          onTap: _handleTap,
          child: Container(
            height: 38,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 48,
                  child: Center(
                    child: Icon(widget.icon, size: 18, color: iconColor),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.label,
                            style: TextStyle(
                              fontFamily: DefensysTokens.fontFamily,
                              color: textColor,
                              fontSize: 13,
                              fontWeight: isHighlighted
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        _FacultyTaskBadge(
                          count: widget.badgeCount,
                          scope: widget.taskScope,
                          color: textColor,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Uses [scope]'s live task count when given, otherwise the fixed [count].
/// Only this badge rebuilds when the underlying workspace data changes.
class _FacultyTaskBadge extends ConsumerWidget {
  const _FacultyTaskBadge({
    required this.count,
    required this.scope,
    required this.color,
  });

  final int count;
  final FacultyTaskScope? scope;
  final Color color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final taskScope = scope;
    final value = taskScope == null
        ? count
        : ref.watch(facultyTaskCountProvider(taskScope)).count;
    if (value <= 0) return const SizedBox.shrink();
    return _FacultyNavBadge(count: value, color: color);
  }
}

/// Matches the admin sidebar task badge (`_OverviewTaskBadge`).
class _FacultyNavBadge extends StatelessWidget {
  const _FacultyNavBadge({required this.count, required this.color});

  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final label = '$count ${count == 1 ? 'task needs' : 'tasks need'} attention';
    return Tooltip(
      message: label,
      child: Semantics(
        label: label,
        child: Container(
          constraints: const BoxConstraints(minWidth: 22),
          margin: const EdgeInsets.symmetric(horizontal: 4),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(DefensysTokens.radiusSm),
          ),
          child: Text(
            '$count',
            textAlign: TextAlign.center,
            style: TextStyle(
              inherit: false,
              color: color,
              fontFamily: DefensysTokens.fontFamilyInter,
              fontSize: 11,
              height: 1,
              fontWeight: FontWeight.w600,
              letterSpacing: 0,
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarPanelIcon extends StatelessWidget {
  final double size;

  const _SidebarPanelIcon({this.size = 18});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        size: Size(size, size),
        painter: _SidebarPanelPainter(color: const Color(0xFF64748B)),
      ),
    );
  }
}

class _SidebarPanelPainter extends CustomPainter {
  final Color color;

  _SidebarPanelPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final strokeWidth = size.width * 0.088;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        strokeWidth / 2,
        strokeWidth / 2,
        size.width - strokeWidth,
        size.height - strokeWidth,
      ),
      Radius.circular(size.width * 0.22),
    );

    // Outer rounded rectangle
    canvas.drawRRect(rect, paint);

    // Inner vertical divider (left pane separator)
    final lineX = size.width * 0.35;
    canvas.drawLine(
      Offset(lineX, strokeWidth / 2),
      Offset(lineX, size.height - strokeWidth / 2),
      paint,
    );
  }

  @override
  bool shouldRepaint(_SidebarPanelPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// The shell owns workspace controls; section screens own their retained state.
class FacultySectionContent extends ConsumerWidget {
  const FacultySectionContent({super.key, required this.section});

  final String section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_FacultyContentScope>()!;
    final dashboard = ref.watch(dashboardProvider('faculty'));
    final roles =
        (dashboard.data?['roles'] as Map?)?.cast<String, dynamic>() ?? {};
    return KeyedSubtree(
      // Workspace changes must not reuse filters/forms from a different role,
      // year or class section. Ordinary sidebar switches keep this key stable.
      key: ValueKey((
        scope.workspace,
        scope.revision,
        WebSectionStateScope.generationOf(
          context,
          FacultyRoutes.pathForSection(section),
        ),
      )),
      child: scope.dashboard._buildSectionContent(
        dashboard,
        roles,
        section,
        GoRouterState.of(context),
      ),
    );
  }
}

class _FacultyContentScope extends InheritedWidget {
  const _FacultyContentScope({
    required this.dashboard,
    required this.workspace,
    required this.revision,
    required this.minutesRevision,
    required super.child,
  });

  final _FacultyDashboardState dashboard;
  final WorkspaceOption workspace;
  final int revision;
  final int minutesRevision;

  @override
  bool updateShouldNotify(_FacultyContentScope oldWidget) =>
      workspace != oldWidget.workspace ||
      revision != oldWidget.revision ||
      minutesRevision != oldWidget.minutesRevision;
}
