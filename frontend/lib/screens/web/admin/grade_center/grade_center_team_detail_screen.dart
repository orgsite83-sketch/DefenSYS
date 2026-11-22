import 'package:defensys/utils/rubric_scoring.dart';
import 'package:defensys/widgets/export/report_export_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../services/grade_center_provider.dart';
import '../../../../services/auth_provider.dart';
import '../../../../widgets/shadcn/defensys_shadcn_scope.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'grade_correction_dialog.dart';
import '../../../../theme/defensys_tokens.dart';
import '../../../../widgets/error_banner.dart';
import '../../../../widgets/table/defensys_segmented_control.dart';
import '../widgets/defensys_admin_shell.dart';
import 'grade_center_shared.dart';
import 'defense_workflow_panel.dart';
import 'grade_peer_evidence.dart';

class GradeCenterTeamDetailScreen extends ConsumerStatefulWidget {
  const GradeCenterTeamDetailScreen({
    super.key,
    required this.gradeId,
    required this.isLocked,
    required this.onBack,
    this.returnToTeam = false,
    this.returnToBoard = false,
    this.initialStudentId,
    this.initialFullBreakdown = false,
  });

  final int gradeId;
  final bool isLocked;
  final VoidCallback onBack;
  final bool returnToTeam;
  final bool returnToBoard;
  final int? initialStudentId;
  final bool initialFullBreakdown;

  @override
  ConsumerState<GradeCenterTeamDetailScreen> createState() =>
      _GradeCenterTeamDetailScreenState();
}

class _GradeCenterTeamDetailScreenState
    extends ConsumerState<GradeCenterTeamDetailScreen> {
  int _activeViewIndex =
      0; // 0: Master Grade Sheet, 1: Individual Rubric Breakdown
  int? _selectedStudentId;
  final ScrollController _detailMasterScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _selectedStudentId = widget.initialStudentId;
    if (widget.initialStudentId != null) _activeViewIndex = 1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(gradeCenterProvider.notifier).refreshGrade(widget.gradeId);
    });
  }

  @override
  void dispose() {
    _detailMasterScrollController.dispose();
    super.dispose();
  }

  Future<void> _reloadGrade() async {
    await ref.read(gradeCenterProvider.notifier).refreshGrade(widget.gradeId);
  }

  @override
  Widget build(BuildContext context) {
    final neutral = DefensysTokens.surfaceHigherOf(context);
    return Theme(
      data: Theme.of(context).copyWith(
        hoverColor: neutral,
        focusColor: neutral,
        highlightColor: Colors.transparent,
        splashColor: Colors.transparent,
        colorScheme: Theme.of(context).colorScheme.copyWith(
          primary: DefensysTokens.maroonOf(context),
          primaryContainer: neutral,
          secondaryContainer: neutral,
        ),
      ),
      child: DefensysShadcnScope(child: Builder(builder: _buildContent)),
    );
  }

  Widget _buildContent(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final state = ref.watch(gradeCenterProvider);
    final grade = gradeById(state, widget.gradeId);

    if (grade == null && state.isRefreshingGrade) {
      return SingleChildScrollView(
        padding: DefensysUi.contentPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailHeader(
              title: 'Team Evaluation Details',
              subtitle: 'Loading evaluation records…',
              onBack: widget.onBack,
            ),
            const SizedBox(height: 48),
            const Center(
              child: SizedBox(
                width: 32,
                height: 32,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
            ),
          ],
        ),
      );
    }

    if (state.error != null && grade == null) {
      return SingleChildScrollView(
        padding: DefensysUi.contentPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailHeader(
              title: 'Team Evaluation Details',
              subtitle: '',
              onBack: widget.onBack,
            ),
            const SizedBox(height: 24),
            ErrorBanner(
              title: 'Failed to load grade details',
              message: state.error!,
              onRetry: _reloadGrade,
            ),
          ],
        ),
      );
    }

    if (grade == null) {
      return SingleChildScrollView(
        padding: DefensysUi.contentPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailHeader(
              title: 'Team Evaluation Details',
              subtitle: '',
              onBack: widget.onBack,
            ),
            const SizedBox(height: 24),
            const Text('Grade record not found.'),
          ],
        ),
      );
    }

    final isPit = grade['scope'] == 'pit';
    final breakdowns = parseBreakdowns(grade);
    final peers = parsePeerPerStudent(grade);
    final gradeIdValue = asInt(grade['id']);
    final isReadOnly = widget.isLocked || grade['read_only'] == true;
    final canPublish =
        !isPit &&
        !isReadOnly &&
        gradeIdValue != null &&
        grade['status'] != 'published' &&
        grade['grading_ready'] == true &&
        (grade['workflow'] as Map?)?['passed_and_cleared'] == true;
    final user = ref.watch(authProvider).user;
    final canCorrect =
        gradeIdValue != null &&
        (user?['role'] == 'admin' || user?['is_superuser'] == true);
    final canEdit = !isReadOnly && gradeIdValue != null;
    final usesVerdict = !isPit;

    final panelWeight =
        asDouble(weightText(grade, 'panel')) ?? (isPit ? 70.0 : 50.0);
    final adviserWeight =
        asDouble(weightText(grade, 'adviser')) ?? (isPit ? 0.0 : 30.0);
    final peerWeight =
        asDouble(weightText(grade, 'peer')) ?? (isPit ? 30.0 : 20.0);

    final panelists = _extractPanelists(grade);
    final panelistMap = {
      for (final panelist in panelists) panelist.key: panelist.displayName,
    };

    // Build unified student list
    final members = grade['members'] is List ? (grade['members'] as List) : [];
    final peerMapByStudentId = <int, Map<String, dynamic>>{};
    for (final p in peers) {
      final sid = asInt(p['student_id'] ?? p['id']);
      if (sid != null) peerMapByStudentId[sid] = p;
    }

    final students = <_StudentDetailData>[];
    if (members.isNotEmpty) {
      for (final m in members) {
        if (m is! Map) continue;
        final sid = asInt(m['student_id'] ?? m['id']);
        final name = m['name']?.toString() ?? 'Student';
        final isLeader = m['is_leader'] == true;
        final peerRecord = sid != null ? peerMapByStudentId[sid] : null;

        // Extract individual panelist scores for this student
        final panelistScores = <String, double?>{};
        double panelSum = 0;
        int panelCount = 0;
        for (final pan in panelists) {
          final pScore = _getPanelistScoreForStudent(
            grade: grade,
            breakdowns: breakdowns,
            panelistKey: pan.key,
            studentId: sid,
          );
          panelistScores[pan.key] = pScore;
          if (pScore != null) {
            panelSum += pScore;
            panelCount++;
          }
        }

        final pAvg = panelCount > 0
            ? (panelSum / panelCount)
            : (asDouble(peerRecord?['panel_score']) ??
                  asDouble(grade['panel_score']));
        final aScore = isPit
            ? null
            : (asDouble(peerRecord?['adviser_score']) ??
                  asDouble(grade['adviser_score']));
        final prScore = asDouble(peerRecord?['peer_score']);
        final fGrade = asDouble(peerRecord?['final_grade']);

        students.add(
          _StudentDetailData(
            studentId: sid,
            name: name,
            isLeader: isLeader,
            panelistScores: panelistScores,
            panelScore: pAvg,
            panelContrib: pAvg != null ? (pAvg * panelWeight / 100.0) : null,
            adviserScore: aScore,
            adviserContrib: aScore != null
                ? (aScore * adviserWeight / 100.0)
                : null,
            peerScore: prScore,
            peerContrib: prScore != null
                ? (prScore * peerWeight / 100.0)
                : null,
            finalGrade: fGrade,
          ),
        );
      }
    } else if (peers.isNotEmpty) {
      for (final p in peers) {
        final sid = asInt(p['student_id'] ?? p['id']);
        final name = p['student_name']?.toString() ?? 'Student';

        final panelistScores = <String, double?>{};
        double panelSum = 0;
        int panelCount = 0;
        for (final pan in panelists) {
          final pScore = _getPanelistScoreForStudent(
            grade: grade,
            breakdowns: breakdowns,
            panelistKey: pan.key,
            studentId: sid,
          );
          panelistScores[pan.key] = pScore;
          if (pScore != null) {
            panelSum += pScore;
            panelCount++;
          }
        }

        final pAvg = panelCount > 0
            ? (panelSum / panelCount)
            : (asDouble(p['panel_score']) ?? asDouble(grade['panel_score']));
        final aScore = isPit
            ? null
            : (asDouble(p['adviser_score']) ??
                  asDouble(grade['adviser_score']));
        final prScore = asDouble(p['peer_score']);
        final fGrade = asDouble(p['final_grade']);

        students.add(
          _StudentDetailData(
            studentId: sid,
            name: name,
            isLeader: false,
            panelistScores: panelistScores,
            panelScore: pAvg,
            panelContrib: pAvg != null ? (pAvg * panelWeight / 100.0) : null,
            adviserScore: aScore,
            adviserContrib: aScore != null
                ? (aScore * adviserWeight / 100.0)
                : null,
            peerScore: prScore,
            peerContrib: prScore != null
                ? (prScore * peerWeight / 100.0)
                : null,
            finalGrade: fGrade,
          ),
        );
      }
    }

    if (widget.initialStudentId != null &&
        !students.any(
          (student) => student.studentId == widget.initialStudentId,
        )) {
      return Padding(
        padding: DefensysUi.contentPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'This student is not part of the selected assessment.',
              style: TextStyle(color: DefensysTokens.textPrimaryOf(context)),
            ),
            const SizedBox(height: 12),
            DefensysShadcnScope(
              child: ShadButton.outline(
                onPressed: widget.onBack,
                child: Text(
                  widget.returnToBoard
                      ? 'Back to Defense Operations'
                      : 'Back to grades',
                ),
              ),
            ),
          ],
        ),
      );
    }
    // Default selected student to leader or first student
    if (_selectedStudentId == null && students.isNotEmpty) {
      final leader = students.firstWhere(
        (s) => s.isLeader,
        orElse: () => students.first,
      );
      _selectedStudentId = leader.studentId;
    }

    final selectedStudent = students.firstWhere(
      (s) => s.studentId == _selectedStudentId,
      orElse: () => students.isNotEmpty
          ? students.first
          : const _StudentDetailData(name: 'Student'),
    );

    return SingleChildScrollView(
      padding: DefensysUi.contentPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.returnToTeam || widget.returnToBoard) ...[
            _teamReturnLink(grade),
            const SizedBox(height: 8),
          ],
          // Detail Header Bar
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (!widget.returnToTeam && !widget.returnToBoard) ...[
                IconButton(
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back_rounded),
                  tooltip: 'Back to Grade Center',
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          grade['stage_label']?.toString() ?? 'Defense Stage',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? DefensysTokens.mistTextSecondary
                                : const Color(0xFF64748B),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 14,
                          color: isDark
                              ? DefensysTokens.mistTextSecondary
                              : const Color(0xFF94A3B8),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          grade['team_name']?.toString() ?? 'Team Details',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? DefensysTokens.mistTextPrimary
                                : const Color(0xFF0F172A),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Evaluation Details',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: isDark
                            ? DefensysTokens.mistTextPrimary
                            : const Color(0xFF0F172A),
                        letterSpacing: -0.4,
                      ),
                    ),
                  ],
                ),
              ),
              ReportExportMenu(
                reportId: _activeViewIndex == 1 && _selectedStudentId != null
                    ? 'individual-grade'
                    : 'team-grade',
                params: {
                  'coverage': 'specific',
                  'grade_id': widget.gradeId.toString(),
                  'team_id': grade['team_id'].toString(),
                  'scope': grade['scope'].toString(),
                  'semester_id': grade['semester_id'].toString(),
                  if (_selectedStudentId != null)
                    'student_id': _selectedStudentId.toString(),
                },
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Refresh grades',
                onPressed: state.isRefreshingGrade ? null : _reloadGrade,
                icon: state.isRefreshingGrade
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
              ),
              if (canCorrect) ...[
                const SizedBox(width: 8),
                DefensysShadcnScope(
                  child: ShadButton.outline(
                    onPressed: () =>
                        showGradeCorrectionDialog(context, gradeIdValue),
                    child: const Text('Correct a score'),
                  ),
                ),
              ],
              if (usesVerdict &&
                  canEdit &&
                  ((grade['workflow'] as Map?)?['outcome_rule']
                          as Map?)?['automatic'] !=
                      true) ...[
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  onPressed: () => GradeCenterActions.showVerdictDialog(
                    context: context,
                    ref: ref,
                    grade: grade,
                  ),
                  icon: const Icon(Icons.gavel_rounded, size: 15),
                  label: Text(
                    (grade['verdict']?.toString() ?? '').isNotEmpty
                        ? 'Update Verdict'
                        : 'Issue Verdict',
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isDark
                        ? DefensysTokens.mistSurface
                        : const Color(0xFF0F172A),
                    foregroundColor: Colors.white,
                    side: isDark
                        ? BorderSide(color: DefensysTokens.mistBorder)
                        : null,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                  ),
                ),
              ],
              if (canPublish) ...[
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  onPressed: state.isSaving
                      ? null
                      : () => GradeCenterActions.confirmPublish(
                          context: context,
                          ref: ref,
                          gradeId: gradeIdValue,
                          teamName: grade['team_name']?.toString() ?? 'team',
                        ),
                  icon: const Icon(Icons.lock_outline, size: 15),
                  label: const Text('Publish Grade'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: DefensysTokens.maroon,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                  ),
                ),
              ],
            ],
          ),

          if (state.error != null) ...[
            const SizedBox(height: 14),
            ErrorBanner(
              title: state.isRefreshingGrade
                  ? 'Failed to load grade details'
                  : 'Action failed',
              message: state.error!,
              onRetry: _reloadGrade,
            ),
          ],

          const SizedBox(height: 16),

          // Locked event notification banner
          gradeCenterLockedBanner(isLocked: isReadOnly),

          // Executive Hero Summary Header
          gradeCenterHeroSummaryCard(grade: grade),
          if (!isPit) ...[
            const SizedBox(height: 16),
            if ((grade['workflow'] as Map?)?['deliberation'] != null)
              DefensysCard(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.gavel_outlined,
                          size: 18,
                          color: DefensysTokens.textSecondaryOf(context),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Panel decision & requirements',
                            style: DefensysTokens.sectionTitle.copyWith(
                              color: DefensysTokens.textPrimaryOf(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                    Divider(
                      height: 32,
                      color: DefensysTokens.borderOf(context),
                    ),
                    DefenseWorkflowPanel(grade: grade),
                  ],
                ),
              )
            else
              DefenseWorkflowPanel(grade: grade),
          ],

          if (grade['attempt_history'] is List &&
              (grade['attempt_history'] as List).isNotEmpty) ...[
            const SizedBox(height: 16),
            attemptHistoryCardWidget(
              attemptHistory: grade['attempt_history'] as List,
              currentAttemptCount: (grade['attempt_count'] is int)
                  ? grade['attempt_count'] as int
                  : int.tryParse(grade['attempt_count']?.toString() ?? '1') ??
                        1,
            ),
          ],

          const SizedBox(height: 20),

          // Segmented View Mode Tabs (Master Grade Sheet vs Individual Rubric Breakdown)
          _buildViewModeTabs(),

          const SizedBox(height: 16),

          // Main View Body according to selected Tab
          if (_activeViewIndex == 0)
            _buildOfficialUniversityMasterSheet(
              students: students,
              panelists: panelists,
              isPit: isPit,
              panelWeight: panelWeight,
              adviserWeight: adviserWeight,
              peerWeight: peerWeight,
              isDark: isDark,
            )
          else
            _buildDetailedInspectorView(
              grade: grade,
              students: students,
              selectedStudent: selectedStudent,
              breakdowns: breakdowns,
              peers: peers,
              panelistMap: panelistMap,
              panelWeight: panelWeight,
              adviserWeight: adviserWeight,
              peerWeight: peerWeight,
              isPit: isPit,
              isDark: isDark,
            ),

          if (grade['peer_rating_evidence'] is List &&
              (grade['peer_rating_evidence'] as List).isNotEmpty)
            GradePeerEvidence(
              evidence: (grade['peer_rating_evidence'] as List)
                  .whereType<Map>()
                  .map((row) => Map<String, dynamic>.from(row))
                  .toList(),
              studentId: _activeViewIndex == 1 ? _selectedStudentId : null,
            ),

          const SizedBox(height: 32),
        ],
      ),
    );
  }

  // ==========================================
  // VIEW MODE SEGMENTED TABS
  // ==========================================
  Widget _buildViewModeTabs() {
    return DefensysSegmentedControl<int>(
      value: _activeViewIndex,
      items: const [
        DefensysSegmentItem(
          value: 0,
          icon: Icons.table_chart_rounded,
          label: 'Master Grade Sheet',
          badgeLabel: 'Summary',
        ),
        DefensysSegmentItem(
          value: 1,
          icon: Icons.assignment_outlined,
          label: 'Individual Rubric Breakdown',
          badgeLabel: 'Student Evaluations',
        ),
      ],
      onChanged: (index) => setState(() => _activeViewIndex = index),
    );
  }

  // ==========================================
  // TAB 1: OFFICIAL UNIVERSITY MASTER GRADE SHEET
  // (Header: No. · Names · SCORES (Panelists) · Average · GRADE (50%) · Advisers Rating (30%) · Peer Rating (20%) · TOTAL · FINAL GRADE)
  // ==========================================
  Widget _buildOfficialUniversityMasterSheet({
    required List<_StudentDetailData> students,
    required List<_PanelistColumnDef> panelists,
    required bool isPit,
    required double panelWeight,
    required double adviserWeight,
    required double peerWeight,
    required bool isDark,
  }) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: isDark ? DefensysTokens.mistSurface : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? DefensysTokens.mistBorder : const Color(0xFFE2E8F0),
        ),
        boxShadow: isDark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x05000000),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            decoration: BoxDecoration(
              color: isDark
                  ? DefensysTokens.mistSurface
                  : const Color(0xFFF8FAFC),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(11),
              ),
              border: Border(
                bottom: BorderSide(
                  color: isDark
                      ? DefensysTokens.mistBorder
                      : const Color(0xFFE2E8F0),
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF1E3A8A)
                        : const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    Icons.table_chart_rounded,
                    size: 16,
                    color: isDark
                        ? const Color(0xFF60A5FA)
                        : const Color(0xFF2563EB),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Master Student Grade Sheet',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: isDark
                              ? DefensysTokens.textPrimaryDark
                              : const Color(0xFF0F172A),
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        peerWeight == 0 && adviserWeight == 0
                            ? 'Official Stage Grade Matrix · Panelist Scores (${panelWeight.toStringAsFixed(0)}%)'
                            : isPit
                            ? 'Official Stage Grade Matrix · Panelist Scores (${panelWeight.toStringAsFixed(0)}%) + Peer Rating (${peerWeight.toStringAsFixed(0)}%)'
                            : 'Official Stage Grade Matrix · Panelist Scores (${panelWeight.toStringAsFixed(0)}%) + Adviser Rating (${adviserWeight.toStringAsFixed(0)}%) + Peer Rating (${peerWeight.toStringAsFixed(0)}%)',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: isDark
                              ? DefensysTokens.textSecondaryDark
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // Master Spreadsheet DataTable with DefenSYS Design System Palette
          LayoutBuilder(
            builder: (context, constraints) {
              final totalCols =
                  4 +
                  panelists.length +
                  (!isPit && adviserWeight > 0 ? 2 : 0) +
                  (peerWeight > 0 ? 2 : 0);
              final dynamicSpacing = ((constraints.maxWidth - 550) / totalCols)
                  .clamp(16.0, 42.0);

              return Scrollbar(
                controller: _detailMasterScrollController,
                thumbVisibility: true,
                trackVisibility: true,
                child: SingleChildScrollView(
                  controller: _detailMasterScrollController,
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: constraints.maxWidth),
                    child: DataTable(
                      showCheckboxColumn: false,
                      headingRowColor: WidgetStateProperty.all(
                        isDark
                            ? DefensysTokens.mistInputFill
                            : const Color(0xFFF8FAFC),
                      ),
                      dataRowMinHeight: 56,
                      dataRowMaxHeight: 64,
                      columnSpacing: dynamicSpacing,
                      horizontalMargin: 20,
                      dividerThickness: 1,
                      columns: [
                        // 1. No.
                        DataColumn(
                          label: Text(
                            'No.',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                              color: isDark
                                  ? DefensysTokens.textSecondaryDark
                                  : const Color(0xFF475569),
                            ),
                          ),
                        ),
                        // 2. Names
                        DataColumn(
                          label: Text(
                            'Names',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                              color: isDark
                                  ? DefensysTokens.textSecondaryDark
                                  : const Color(0xFF475569),
                            ),
                          ),
                        ),
                        // 3. SCORES -> Panel 1, Panel 2, ...
                        ...panelists.asMap().entries.map((entry) {
                          final idx = entry.key + 1;
                          final pan = entry.value;
                          return DataColumn(
                            label: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  'Panel $idx',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    color: isDark
                                        ? const Color(0xFF60A5FA)
                                        : const Color(0xFF2563EB),
                                  ),
                                ),
                                Text(
                                  pan.displayName,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: isDark
                                        ? DefensysTokens.textPrimaryDark
                                        : const Color(0xFF1E293B),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                        // 4. Average
                        DataColumn(
                          label: Text(
                            'Average',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                              color: isDark
                                  ? DefensysTokens.textPrimaryDark
                                  : const Color(0xFF1E293B),
                            ),
                          ),
                        ),
                        // 5. GRADE 50% (DefenSYS Blue)
                        DataColumn(
                          label: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF1E3A8A)
                                  : const Color(0xFFEFF6FF),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: const Color(
                                  0xFF2563EB,
                                ).withValues(alpha: isDark ? 0.5 : 0.25),
                              ),
                            ),
                            child: Text(
                              'GRADE ${panelWeight.toStringAsFixed(0)}%',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: isDark
                                    ? const Color(0xFF93C5FD)
                                    : const Color(0xFF2563EB),
                              ),
                            ),
                          ),
                        ),
                        // 6. Advisers Rating & 30% (DefenSYS Emerald)
                        if (!isPit && adviserWeight > 0) ...[
                          DataColumn(
                            label: Text(
                              "Adviser's Rating",
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: isDark
                                    ? DefensysTokens.textPrimaryDark
                                    : const Color(0xFF1E293B),
                              ),
                            ),
                          ),
                          DataColumn(
                            label: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? const Color(0xFF064E3B)
                                    : const Color(0xFFECFDF5),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: const Color(
                                    0xFF059669,
                                  ).withValues(alpha: isDark ? 0.5 : 0.25),
                                ),
                              ),
                              child: Text(
                                '${adviserWeight.toStringAsFixed(0)}%',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: isDark
                                      ? const Color(0xFF6EE7B7)
                                      : const Color(0xFF059669),
                                ),
                              ),
                            ),
                          ),
                        ],
                        // 7. Peer Rating & 20% (Sky Blue)
                        if (peerWeight > 0) ...[
                          DataColumn(
                            label: Text(
                              'Peer Rating',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: isDark
                                    ? DefensysTokens.textPrimaryDark
                                    : const Color(0xFF1E293B),
                              ),
                            ),
                          ),
                          DataColumn(
                            label: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? const Color(0xFF075985)
                                    : const Color(0xFFF0F9FF),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: const Color(
                                    0xFF0284C7,
                                  ).withValues(alpha: isDark ? 0.5 : 0.25),
                                ),
                              ),
                              child: Text(
                                '${peerWeight.toStringAsFixed(0)}%',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: isDark
                                      ? const Color(0xFF7DD3FC)
                                      : const Color(0xFF0284C7),
                                ),
                              ),
                            ),
                          ),
                          // 8. TOTAL
                        ],
                        DataColumn(
                          label: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? DefensysTokens.mistInputFill
                                  : const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: isDark
                                    ? DefensysTokens.mistBorder
                                    : const Color(0xFFCBD5E1),
                              ),
                            ),
                            child: Text(
                              'TOTAL',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: isDark
                                    ? DefensysTokens.textPrimaryDark
                                    : const Color(0xFF0F172A),
                              ),
                            ),
                          ),
                        ),
                        // 9. FINAL GRADE
                        DataColumn(
                          label: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF3F3F46)
                                  : const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              'FINAL GRADE',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ],
                      rows: students.asMap().entries.map((studentEntry) {
                        final no = studentEntry.key + 1;
                        final s = studentEntry.value;
                        final isPassed =
                            s.finalGrade != null && s.finalGrade! >= 75.0;

                        return DataRow(
                          cells: [
                            // 1. No.
                            DataCell(
                              Text(
                                '$no',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: isDark
                                      ? DefensysTokens.textSecondaryDark
                                      : const Color(0xFF64748B),
                                ),
                              ),
                            ),
                            // 2. Names
                            DataCell(
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    s.name,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                      color: isDark
                                          ? DefensysTokens.textPrimaryDark
                                          : const Color(0xFF0F172A),
                                    ),
                                  ),
                                  if (s.isLeader) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? const Color(0xFF78350F)
                                            : const Color(0xFFFEF3C7),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: const Color(0xFFF59E0B)
                                              .withValues(
                                                alpha: isDark ? 0.5 : 0.3,
                                              ),
                                        ),
                                      ),
                                      child: Text(
                                        'LEADER',
                                        style: TextStyle(
                                          fontSize: 8.5,
                                          fontWeight: FontWeight.w800,
                                          color: isDark
                                              ? const Color(0xFFFDE68A)
                                              : const Color(0xFFB45309),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            // 3. Panelist Individual Scores
                            ...panelists.map((pan) {
                              final score = s.panelistScores[pan.key];
                              return DataCell(
                                score != null
                                    ? Text(
                                        '${score.toStringAsFixed(1)}%',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: isDark
                                              ? DefensysTokens.textPrimaryDark
                                              : const Color(0xFF334155),
                                        ),
                                      )
                                    : Text(
                                        '—',
                                        style: TextStyle(
                                          color: isDark
                                              ? DefensysTokens.textSecondaryDark
                                              : const Color(0xFF94A3B8),
                                        ),
                                      ),
                              );
                            }),
                            // 4. Panel Average
                            DataCell(
                              s.panelScore != null
                                  ? Text(
                                      '${s.panelScore!.toStringAsFixed(2)}%',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12.5,
                                        color: isDark
                                            ? DefensysTokens.textPrimaryDark
                                            : const Color(0xFF1E293B),
                                      ),
                                    )
                                  : Text(
                                      '—',
                                      style: TextStyle(
                                        color: isDark
                                            ? DefensysTokens.textSecondaryDark
                                            : const Color(0xFF94A3B8),
                                      ),
                                    ),
                            ),
                            // 5. GRADE 50% (DefenSYS Blue Pill)
                            DataCell(
                              s.panelContrib != null
                                  ? Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? const Color(0xFF1E3A8A)
                                            : const Color(0xFFEFF6FF),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: const Color(0xFF2563EB)
                                              .withValues(
                                                alpha: isDark ? 0.5 : 0.25,
                                              ),
                                        ),
                                      ),
                                      child: Text(
                                        s.panelContrib!.toStringAsFixed(2),
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                          color: isDark
                                              ? const Color(0xFF93C5FD)
                                              : const Color(0xFF2563EB),
                                        ),
                                      ),
                                    )
                                  : Text(
                                      '—',
                                      style: TextStyle(
                                        color: isDark
                                            ? DefensysTokens.textSecondaryDark
                                            : const Color(0xFF94A3B8),
                                      ),
                                    ),
                            ),
                            // 6. Advisers Rating & 30% (DefenSYS Emerald Pill)
                            if (!isPit && adviserWeight > 0) ...[
                              DataCell(
                                s.adviserScore != null
                                    ? Text(
                                        '${s.adviserScore!.toStringAsFixed(2)}%',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: isDark
                                              ? DefensysTokens.textPrimaryDark
                                              : const Color(0xFF334155),
                                        ),
                                      )
                                    : Text(
                                        '—',
                                        style: TextStyle(
                                          color: isDark
                                              ? DefensysTokens.textSecondaryDark
                                              : const Color(0xFF94A3B8),
                                        ),
                                      ),
                              ),
                              DataCell(
                                s.adviserContrib != null
                                    ? Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isDark
                                              ? const Color(0xFF064E3B)
                                              : const Color(0xFFECFDF5),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                          border: Border.all(
                                            color: const Color(0xFF059669)
                                                .withValues(
                                                  alpha: isDark ? 0.5 : 0.25,
                                                ),
                                          ),
                                        ),
                                        child: Text(
                                          s.adviserContrib!.toStringAsFixed(2),
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w800,
                                            color: isDark
                                                ? const Color(0xFF6EE7B7)
                                                : const Color(0xFF059669),
                                          ),
                                        ),
                                      )
                                    : Text(
                                        '—',
                                        style: TextStyle(
                                          color: isDark
                                              ? DefensysTokens.textSecondaryDark
                                              : const Color(0xFF94A3B8),
                                        ),
                                      ),
                              ),
                            ],
                            // 7. Peer Rating & 20% (Sky Blue Pill)
                            if (peerWeight > 0) ...[
                              DataCell(
                                s.peerScore != null
                                    ? Text(
                                        '${s.peerScore!.toStringAsFixed(2)}%',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: isDark
                                              ? DefensysTokens.textPrimaryDark
                                              : const Color(0xFF334155),
                                        ),
                                      )
                                    : Text(
                                        '—',
                                        style: TextStyle(
                                          color: isDark
                                              ? DefensysTokens.textSecondaryDark
                                              : const Color(0xFF94A3B8),
                                        ),
                                      ),
                              ),
                              DataCell(
                                s.peerContrib != null
                                    ? Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isDark
                                              ? const Color(0xFF075985)
                                              : const Color(0xFFF0F9FF),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                          border: Border.all(
                                            color: const Color(0xFF0284C7)
                                                .withValues(
                                                  alpha: isDark ? 0.5 : 0.25,
                                                ),
                                          ),
                                        ),
                                        child: Text(
                                          s.peerContrib!.toStringAsFixed(2),
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w800,
                                            color: isDark
                                                ? const Color(0xFF7DD3FC)
                                                : const Color(0xFF0284C7),
                                          ),
                                        ),
                                      )
                                    : Text(
                                        '—',
                                        style: TextStyle(
                                          color: isDark
                                              ? DefensysTokens.textSecondaryDark
                                              : const Color(0xFF94A3B8),
                                        ),
                                      ),
                              ),
                              // 8. TOTAL
                            ],
                            DataCell(
                              s.finalGrade != null
                                  ? Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? DefensysTokens.mistInputFill
                                            : const Color(0xFFF8FAFC),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: isDark
                                              ? DefensysTokens.mistBorder
                                              : const Color(0xFFE2E8F0),
                                        ),
                                      ),
                                      child: Text(
                                        s.finalGrade!.toStringAsFixed(2),
                                        style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 12.5,
                                          color: isDark
                                              ? DefensysTokens.textPrimaryDark
                                              : const Color(0xFF0F172A),
                                        ),
                                      ),
                                    )
                                  : Text(
                                      '—',
                                      style: TextStyle(
                                        color: isDark
                                            ? DefensysTokens.textSecondaryDark
                                            : const Color(0xFF94A3B8),
                                      ),
                                    ),
                            ),
                            // 9. FINAL GRADE & STATUS
                            DataCell(
                              s.finalGrade != null
                                  ? Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          '${s.finalGrade!.toStringAsFixed(2)}%',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w800,
                                            color: isDark
                                                ? DefensysTokens.textPrimaryDark
                                                : const Color(0xFF0F172A),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        _buildStatusBadgeCell(
                                          isPassed,
                                          s.finalGrade,
                                          isDark,
                                        ),
                                      ],
                                    )
                                  : Text(
                                      '—',
                                      style: TextStyle(
                                        color: isDark
                                            ? DefensysTokens.textSecondaryDark
                                            : const Color(0xFF94A3B8),
                                      ),
                                    ),
                            ),
                          ],
                        );
                      }).toList(),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  // ==========================================
  // TAB 2: INDIVIDUAL RUBRIC BREAKDOWN (SPLIT VIEW)
  // ==========================================
  Widget _buildDetailedInspectorView({
    required Map<String, dynamic> grade,
    required List<_StudentDetailData> students,
    required _StudentDetailData selectedStudent,
    required List<Map<String, dynamic>> breakdowns,
    required List<Map<String, dynamic>> peers,
    required Map<String, String> panelistMap,
    required double panelWeight,
    required double adviserWeight,
    required double peerWeight,
    required bool isPit,
    required bool isDark,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 1024;
        final leftPane = _buildStudentRosterPane(
          peerApplicable: peerWeight > 0,
          students: students,
          selectedStudentId: _selectedStudentId,
          onSelectStudent: (sid) => setState(() => _selectedStudentId = sid),
          isDark: isDark,
        );
        final rightPane = _buildCriteriaInspectorPane(
          grade: grade,
          selectedStudent: selectedStudent,
          students: students,
          breakdowns: breakdowns,
          peers: peers,
          panelistMap: panelistMap,
          panelWeight: panelWeight,
          adviserWeight: adviserWeight,
          peerWeight: peerWeight,
          isPit: isPit,
          isDark: isDark,
        );

        if (isDesktop) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 360, child: leftPane),
              const SizedBox(width: 18),
              Expanded(child: rightPane),
            ],
          );
        } else {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [leftPane, const SizedBox(height: 18), rightPane],
          );
        }
      },
    );
  }

  // ==========================================
  // LEFT PANE: STUDENT ROSTER MASTER LIST
  // ==========================================
  Widget _buildStudentRosterPane({
    required bool peerApplicable,
    required List<_StudentDetailData> students,
    required int? selectedStudentId,
    required ValueChanged<int?> onSelectStudent,
    required bool isDark,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? DefensysTokens.mistSurface : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? DefensysTokens.mistBorder : const Color(0xFFE2E8F0),
        ),
        boxShadow: isDark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x05000000),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Left Pane Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: isDark
                  ? DefensysTokens.mistSurface
                  : const Color(0xFFF8FAFC),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(11),
              ),
              border: Border(
                bottom: BorderSide(
                  color: isDark
                      ? DefensysTokens.mistBorder
                      : const Color(0xFFE2E8F0),
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF1E3A8A)
                        : const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    Icons.people_alt_rounded,
                    size: 16,
                    color: isDark
                        ? const Color(0xFF60A5FA)
                        : const Color(0xFF2563EB),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'Student Members',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: isDark
                                  ? DefensysTokens.textPrimaryDark
                                  : const Color(0xFF0F172A),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? DefensysTokens.mistInputFill
                                  : const Color(0xFFE2E8F0),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${students.length}',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: isDark
                                    ? DefensysTokens.textSecondaryDark
                                    : const Color(0xFF475569),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 1),
                      Text(
                        'Select a student to view rubric evaluation',
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark
                              ? DefensysTokens.textSecondaryDark
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // Student List
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: students.map((s) {
                final isSelected = s.studentId == selectedStudentId;
                final isPassed = s.finalGrade != null && s.finalGrade! >= 75.0;
                final initials = s.name
                    .trim()
                    .split(' ')
                    .map((w) => w.isNotEmpty ? w[0] : '')
                    .take(2)
                    .join()
                    .toUpperCase();

                return InkWell(
                  onTap: () => onSelectStudent(s.studentId),
                  borderRadius: BorderRadius.circular(10),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? (isDark
                                ? const Color(0xFF1E293B)
                                : const Color(0xFFF0F7FF))
                          : (isDark
                                ? DefensysTokens.mistInputFill
                                : Colors.white),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected
                            ? const Color(0xFF2563EB)
                            : (isDark
                                  ? DefensysTokens.mistBorder
                                  : const Color(0xFFE2E8F0)),
                        width: isSelected ? 1.8 : 1.0,
                      ),
                      boxShadow: isSelected
                          ? [
                              BoxShadow(
                                color: const Color(
                                  0xFF2563EB,
                                ).withValues(alpha: isDark ? 0.3 : 0.12),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : null,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Top Row: Avatar + Name + Final Grade
                        Row(
                          children: [
                            CircleAvatar(
                              radius: 14,
                              backgroundColor: isSelected
                                  ? const Color(0xFF2563EB)
                                  : (isDark
                                        ? DefensysTokens.mistBorder
                                        : const Color(0xFFF1F5F9)),
                              child: Text(
                                initials.isEmpty ? 'S' : initials,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: isSelected
                                      ? Colors.white
                                      : (isDark
                                            ? DefensysTokens.textSecondaryDark
                                            : const Color(0xFF475569)),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      s.name,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: isSelected
                                            ? FontWeight.w800
                                            : FontWeight.w700,
                                        color: isSelected
                                            ? (isDark
                                                  ? DefensysTokens
                                                        .textPrimaryDark
                                                  : const Color(0xFF0F172A))
                                            : (isDark
                                                  ? DefensysTokens
                                                        .textPrimaryDark
                                                  : const Color(0xFF1E293B)),
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (s.isLeader) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? const Color(0xFF78350F)
                                            : const Color(0xFFFEF3C7),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: const Color(0xFFF59E0B)
                                              .withValues(
                                                alpha: isDark ? 0.5 : 0.3,
                                              ),
                                        ),
                                      ),
                                      child: Text(
                                        'LEADER',
                                        style: TextStyle(
                                          fontSize: 8.5,
                                          fontWeight: FontWeight.w800,
                                          color: isDark
                                              ? const Color(0xFFFDE68A)
                                              : const Color(0xFFB45309),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            // Final Grade Badge
                            if (s.finalGrade != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: isPassed
                                      ? (isDark
                                            ? const Color(0xFF064E3B)
                                            : const Color(0xFFECFDF5))
                                      : (isDark
                                            ? const Color(0xFF7F1D1D)
                                            : const Color(0xFFFEF2F2)),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '${s.finalGrade!.toStringAsFixed(1)}%',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: isPassed
                                        ? (isDark
                                              ? const Color(0xFF6EE7B7)
                                              : const Color(0xFF059669))
                                        : (isDark
                                              ? const Color(0xFFF87171)
                                              : const Color(0xFFDC2626)),
                                  ),
                                ),
                              )
                            else
                              Text(
                                'Pending',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: isDark
                                      ? DefensysTokens.textSecondaryDark
                                      : const Color(0xFF94A3B8),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        // Quick Formula Snippets
                        Row(
                          children: [
                            _miniFormulaTag(
                              'Panel',
                              s.panelScore,
                              const Color(0xFF2563EB),
                              isDark: isDark,
                            ),
                            if (s.adviserScore != null) ...[
                              const SizedBox(width: 6),
                              _miniFormulaTag(
                                'Adv',
                                s.adviserScore,
                                const Color(0xFF059669),
                                isDark: isDark,
                              ),
                            ],
                            if (peerApplicable) ...[
                              const SizedBox(width: 6),
                              _miniFormulaTag(
                                'Peer',
                                s.peerScore,
                                const Color(0xFF0284C7),
                                isDark: isDark,
                              ),
                            ],
                            const Spacer(),
                            Icon(
                              Icons.arrow_forward_ios_rounded,
                              size: 11,
                              color: isSelected
                                  ? (isDark
                                        ? const Color(0xFF60A5FA)
                                        : const Color(0xFF2563EB))
                                  : (isDark
                                        ? DefensysTokens.textSecondaryDark
                                        : const Color(0xFFCBD5E1)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniFormulaTag(
    String label,
    double? score,
    Color color, {
    bool isDark = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.2 : 0.08),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        '$label: ${score != null ? '${score.toStringAsFixed(0)}%' : '—'}',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: isDark ? color.withValues(alpha: 0.95) : color,
        ),
      ),
    );
  }

  // ==========================================
  // RIGHT PANE: LIVE CRITERIA & RUBRIC INSPECTOR
  // ==========================================
  Widget _buildCriteriaInspectorPane({
    required Map<String, dynamic> grade,
    required _StudentDetailData selectedStudent,
    required List<_StudentDetailData> students,
    required List<Map<String, dynamic>> breakdowns,
    required List<Map<String, dynamic>> peers,
    required Map<String, String> panelistMap,
    required double panelWeight,
    required double adviserWeight,
    required double peerWeight,
    required bool isPit,
    required bool isDark,
  }) {
    final isPassed =
        selectedStudent.finalGrade != null &&
        selectedStudent.finalGrade! >= 75.0;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? DefensysTokens.mistSurface : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? DefensysTokens.mistBorder : const Color(0xFFE2E8F0),
        ),
        boxShadow: isDark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x05000000),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Inspector Header Bar with Student Identity
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            decoration: BoxDecoration(
              color: isDark
                  ? DefensysTokens.mistSurface
                  : const Color(0xFFF8FAFC),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(11),
              ),
              border: Border(
                bottom: BorderSide(
                  color: isDark
                      ? DefensysTokens.mistBorder
                      : const Color(0xFFE2E8F0),
                ),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            '🎓 ${selectedStudent.name}',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: isDark
                                  ? DefensysTokens.textPrimaryDark
                                  : const Color(0xFF0F172A),
                              letterSpacing: -0.2,
                            ),
                          ),
                          if (selectedStudent.isLeader) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? const Color(0xFF78350F)
                                    : const Color(0xFFFEF3C7),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: const Color(
                                    0xFFF59E0B,
                                  ).withValues(alpha: isDark ? 0.5 : 0.3),
                                ),
                              ),
                              child: Text(
                                'LEADER',
                                style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800,
                                  color: isDark
                                      ? const Color(0xFFFDE68A)
                                      : const Color(0xFFB45309),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Individual rubric criteria evaluation & evaluator feedback',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: isDark
                              ? DefensysTokens.textSecondaryDark
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ),
                // Final Grade Capsule
                if (selectedStudent.finalGrade != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: isPassed
                          ? (isDark
                                ? const Color(0xFF064E3B)
                                : const Color(0xFFECFDF5))
                          : (isDark
                                ? const Color(0xFF7F1D1D)
                                : const Color(0xFFFEF2F2)),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: isPassed
                            ? const Color(
                                0xFF059669,
                              ).withValues(alpha: isDark ? 0.5 : 0.3)
                            : const Color(
                                0xFFDC2626,
                              ).withValues(alpha: isDark ? 0.5 : 0.3),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isPassed
                              ? Icons.check_circle_rounded
                              : Icons.cancel_rounded,
                          size: 15,
                          color: isPassed
                              ? (isDark
                                    ? const Color(0xFF6EE7B7)
                                    : const Color(0xFF059669))
                              : (isDark
                                    ? const Color(0xFFF87171)
                                    : const Color(0xFFDC2626)),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'FINAL: ${selectedStudent.finalGrade!.toStringAsFixed(2)}%',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: isPassed
                                ? (isDark
                                      ? const Color(0xFF6EE7B7)
                                      : const Color(0xFF059669))
                                : (isDark
                                      ? const Color(0xFFF87171)
                                      : const Color(0xFFDC2626)),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 1. PANEL EVALUATION SECTION
                _buildEvaluatorSectionCard(
                  title: 'Panel Evaluation',
                  weightText: '${panelWeight.toStringAsFixed(0)}% Weight',
                  scoreText: selectedStudent.panelScore != null
                      ? '${selectedStudent.panelScore!.toStringAsFixed(2)}%'
                      : 'Pending',
                  contribText: selectedStudent.panelContrib != null
                      ? '+${selectedStudent.panelContrib!.toStringAsFixed(2)} pts'
                      : null,
                  icon: Icons.gavel_rounded,
                  themeColor: isDark
                      ? const Color(0xFF60A5FA)
                      : const Color(0xFF2563EB),
                  isDark: isDark,
                  child: _buildCriteriaBreakdownList(
                    breakdowns: breakdowns,
                    evalType: 'panel',
                    selectedStudentId: selectedStudent.studentId,
                    panelistMap: panelistMap,
                    themeColor: isDark
                        ? const Color(0xFF60A5FA)
                        : const Color(0xFF2563EB),
                    isDark: isDark,
                  ),
                ),

                // 2. ADVISER EVALUATION SECTION (if not PIT)
                if (!isPit && adviserWeight > 0) ...[
                  const SizedBox(height: 20),
                  _buildEvaluatorSectionCard(
                    title: 'Adviser Assessment',
                    weightText: '${adviserWeight.toStringAsFixed(0)}% Weight',
                    scoreText: selectedStudent.adviserScore != null
                        ? '${selectedStudent.adviserScore!.toStringAsFixed(2)}%'
                        : 'Pending',
                    contribText: selectedStudent.adviserContrib != null
                        ? '+${selectedStudent.adviserContrib!.toStringAsFixed(2)} pts'
                        : null,
                    icon: Icons.school_rounded,
                    themeColor: isDark
                        ? const Color(0xFF34D399)
                        : const Color(0xFF059669),
                    isDark: isDark,
                    child: _buildCriteriaBreakdownList(
                      breakdowns: breakdowns,
                      evalType: 'adviser',
                      selectedStudentId: selectedStudent.studentId,
                      panelistMap: panelistMap,
                      themeColor: isDark
                          ? const Color(0xFF34D399)
                          : const Color(0xFF059669),
                      isDark: isDark,
                    ),
                  ),
                ],

                // 3. PEER EVALUATION SECTION (Full Criteria + All Teammate Ratings)
                if (peerWeight > 0) ...[
                  const SizedBox(height: 20),
                  _buildEvaluatorSectionCard(
                    title: 'Peer Evaluation',
                    weightText: '${peerWeight.toStringAsFixed(0)}% Weight',
                    scoreText: selectedStudent.peerScore != null
                        ? '${selectedStudent.peerScore!.toStringAsFixed(2)}%'
                        : 'Pending',
                    contribText: selectedStudent.peerContrib != null
                        ? '+${selectedStudent.peerContrib!.toStringAsFixed(2)} pts'
                        : null,
                    icon: Icons.groups_rounded,
                    themeColor: isDark
                        ? const Color(0xFF38BDF8)
                        : const Color(0xFF0284C7),
                    isDark: isDark,
                    child: _buildPeerStudentDetail(
                      peers: peers,
                      breakdowns: breakdowns,
                      selectedStudentId: selectedStudent.studentId,
                      studentName: selectedStudent.name,
                      students: students,
                      grade: grade,
                      isDark: isDark,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEvaluatorSectionCard({
    required String title,
    required String weightText,
    required String scoreText,
    required String? contribText,
    required IconData icon,
    required Color themeColor,
    required Widget child,
    required bool isDark,
  }) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: isDark ? DefensysTokens.mistSurface : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isDark ? DefensysTokens.mistBorder : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section Top Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isDark ? DefensysTokens.mistInputFill : Colors.white,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(9),
              ),
              border: Border(
                bottom: BorderSide(
                  color: isDark
                      ? DefensysTokens.mistBorder
                      : const Color(0xFFE2E8F0),
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: themeColor.withValues(alpha: isDark ? 0.2 : 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(icon, size: 15, color: themeColor),
                ),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: isDark
                        ? DefensysTokens.textPrimaryDark
                        : const Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: themeColor.withValues(alpha: isDark ? 0.2 : 0.08),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    weightText,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: themeColor,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  scoreText,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: themeColor,
                  ),
                ),
                if (contribText != null) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: themeColor.withValues(alpha: isDark ? 0.2 : 0.1),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      contribText,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: themeColor,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Padding(padding: const EdgeInsets.all(14), child: child),
        ],
      ),
    );
  }

  Widget _buildCriteriaBreakdownList({
    required List<Map<String, dynamic>> breakdowns,
    required String evalType,
    required int? selectedStudentId,
    required Map<String, String> panelistMap,
    required Color themeColor,
    required bool isDark,
  }) {
    // Filter breakdown rows for this eval type
    final typeRows = breakdowns
        .where((b) => b['evaluation_type'] == evalType)
        .toList();
    if (typeRows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          'No criterion breakdown posted yet.',
          style: TextStyle(
            color: isDark
                ? DefensysTokens.textSecondaryDark
                : const Color(0xFF94A3B8),
            fontSize: 12,
          ),
        ),
      );
    }

    // Group by criterion_name
    final criteriaMap = <String, List<Map<String, dynamic>>>{};
    for (final row in typeRows) {
      final name = (row['criterion_name']?.toString() ?? 'Criterion').trim();
      criteriaMap.putIfAbsent(name, () => []).add(row);
    }

    return Column(
      children: criteriaMap.entries.map((entry) {
        final critName = entry.key;
        final rows = entry.value;
        final isIndividual = rows.any(
          (r) => r['student_id'] != null || r['student'] != null,
        );

        // Filter for rows matching this student (if individual) or all rows (if team)
        final relevantRows = isIndividual
            ? rows
                  .where(
                    (r) =>
                        asInt(r['student_id'] ?? r['student']) ==
                        selectedStudentId,
                  )
                  .toList()
            : rows;

        final maxScore = asDouble(rows.first['max_score']) ?? 10.0;
        double sum = 0;
        int count = 0;
        for (final r in relevantRows) {
          final s = asDouble(r['score']);
          if (s != null) {
            sum += s;
            count++;
          }
        }
        final avgScore = count > 0 ? (sum / count) : 0.0;
        final pct = maxScore > 0 ? (avgScore / maxScore * 100.0) : 0.0;

        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isDark ? DefensysTokens.mistInputFill : Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isDark
                  ? DefensysTokens.mistBorder
                  : const Color(0xFFE2E8F0),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Criterion Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: isIndividual
                          ? (isDark
                                ? const Color(0xFF4C1D95).withValues(alpha: 0.5)
                                : const Color(0xFFF5F3FF))
                          : (isDark
                                ? DefensysTokens.mistBorder
                                : const Color(0xFFF1F5F9)),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: isIndividual
                            ? (isDark
                                  ? const Color(
                                      0xFF7C3AED,
                                    ).withValues(alpha: 0.5)
                                  : const Color(0xFFDDD6FE))
                            : (isDark
                                  ? DefensysTokens.mistBorder
                                  : const Color(0xFFCBD5E1)),
                      ),
                    ),
                    child: Text(
                      isIndividual ? 'INDIVIDUAL' : 'TEAM',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        color: isIndividual
                            ? (isDark
                                  ? const Color(0xFFC4B5FD)
                                  : const Color(0xFF7C3AED))
                            : (isDark
                                  ? DefensysTokens.textSecondaryDark
                                  : const Color(0xFF64748B)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      critName,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: isDark
                            ? DefensysTokens.textPrimaryDark
                            : const Color(0xFF0F172A),
                      ),
                    ),
                  ),
                  Text(
                    '${avgScore.toStringAsFixed(1)} / ${maxScore.toStringAsFixed(0)}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: isDark
                          ? DefensysTokens.textPrimaryDark
                          : const Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: themeColor.withValues(alpha: isDark ? 0.2 : 0.1),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '${pct.toStringAsFixed(0)}%',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: themeColor,
                      ),
                    ),
                  ),
                ],
              ),
              // Progress Bar
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: (pct / 100.0).clamp(0.0, 1.0),
                  minHeight: 4.5,
                  backgroundColor: isDark
                      ? DefensysTokens.mistBorder
                      : const Color(0xFFF1F5F9),
                  valueColor: AlwaysStoppedAnimation<Color>(
                    pct >= 75
                        ? (isDark
                              ? const Color(0xFF10B981)
                              : const Color(0xFF059669))
                        : (isDark
                              ? const Color(0xFFEF4444)
                              : const Color(0xFFDC2626)),
                  ),
                ),
              ),
              // Evaluator Detail Cards
              if (relevantRows.isNotEmpty) ...[
                const SizedBox(height: 10),
                ...relevantRows.asMap().entries.map((e) {
                  final idx = e.key + 1;
                  final row = e.value;
                  final score = asDouble(row['score']) ?? 0.0;
                  final raw = publicEvaluationText(
                    row['remarks']?.toString() ?? '',
                  );
                  final lines = raw.split('\n');
                  final firstLine = lines.first.trim();
                  final rest = lines.sublist(1).join('\n').trim();

                  String evalName = publicEvaluationText(
                    row['evaluator_name']?.toString() ?? '',
                  );
                  if (evalName.isEmpty && firstLine.startsWith('Panelist:')) {
                    final key = firstLine.substring('Panelist:'.length).trim();
                    evalName =
                        panelistMap[key] ??
                        (key.isNotEmpty ? 'Panelist $key' : 'Panelist #$idx');
                  } else if (evalName.isEmpty &&
                      firstLine.startsWith('Guest panelist:')) {
                    evalName = legacyExternalEvaluatorName(
                      firstLine.substring('Guest panelist:'.length).trim(),
                    );
                  } else if (evalName.isEmpty &&
                      firstLine.isNotEmpty &&
                      lines.length == 1 &&
                      !firstLine.toLowerCase().startsWith('panelist:')) {
                    evalName = firstLine;
                  }

                  if (evalName.isEmpty) {
                    evalName =
                        row['evaluator_name']?.toString() ??
                        (evalType == 'adviser'
                            ? 'Adviser Analiza Corpuz'
                            : 'Panelist #$idx');
                  }

                  final comment = rest.isNotEmpty
                      ? rest
                      : (raw.isNotEmpty &&
                                !raw.startsWith('Panelist:') &&
                                !raw.startsWith('Guest panelist:')
                            ? raw
                            : null);

                  return Container(
                    margin: const EdgeInsets.only(top: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? DefensysTokens.mistSurface
                          : const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              evalType == 'adviser'
                                  ? Icons.school_rounded
                                  : Icons.person_rounded,
                              size: 13,
                              color: isDark
                                  ? DefensysTokens.textSecondaryDark
                                  : const Color(0xFF64748B),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              evalName,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: isDark
                                    ? DefensysTokens.textPrimaryDark
                                    : const Color(0xFF334155),
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '${score.toStringAsFixed(1)} / ${maxScore.toStringAsFixed(0)}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: isDark
                                    ? DefensysTokens.textPrimaryDark
                                    : const Color(0xFF0F172A),
                              ),
                            ),
                          ],
                        ),
                        if (comment != null && comment.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            '💬 "$comment"',
                            style: TextStyle(
                              fontSize: 11,
                              color: isDark
                                  ? DefensysTokens.textSecondaryDark
                                  : const Color(0xFF64748B),
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                }),
              ],
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildPeerStudentDetail({
    required List<Map<String, dynamic>> peers,
    required List<Map<String, dynamic>> breakdowns,
    required int? selectedStudentId,
    required String studentName,
    required List<_StudentDetailData> students,
    required Map<String, dynamic> grade,
    required bool isDark,
  }) {
    final peerBreakdowns = breakdowns
        .where((b) => b['evaluation_type'] == 'peer')
        .toList();

    final totalEvaluators =
        asInt(grade['peer_evaluators_total']) ?? students.length;
    final doneEvaluators =
        asInt(grade['peer_evaluators_done']) ?? students.length;
    final isComplete =
        grade['peer_eval_complete'] == true ||
        (totalEvaluators > 0 && doneEvaluators >= totalEvaluators);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. Peer Rubric Criteria Breakdown (if peer criteria exist in breakdowns)
        if (peerBreakdowns.isNotEmpty) ...[
          _buildCriteriaBreakdownList(
            breakdowns: breakdowns,
            evalType: 'peer',
            selectedStudentId: selectedStudentId,
            panelistMap: {},
            themeColor: isDark
                ? const Color(0xFF38BDF8)
                : const Color(0xFF0284C7),
            isDark: isDark,
          ),
          const SizedBox(height: 14),
        ],

        // 2. Intra-Team Member Ratings Card
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: isDark ? DefensysTokens.mistInputFill : Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isDark
                  ? DefensysTokens.mistBorder
                  : const Color(0xFFE2E8F0),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top Bar
              Row(
                children: [
                  Icon(
                    Icons.people_outline_rounded,
                    size: 16,
                    color: isDark
                        ? const Color(0xFF38BDF8)
                        : const Color(0xFF0284C7),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Intra-Team Peer Contribution Ratings',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: isDark
                          ? DefensysTokens.textPrimaryDark
                          : const Color(0xFF0F172A),
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: isComplete
                          ? (isDark
                                ? const Color(0xFF064E3B)
                                : const Color(0xFFECFDF5))
                          : (isDark
                                ? const Color(0xFF78350F)
                                : const Color(0xFFFFFBEB)),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: isComplete
                            ? const Color(
                                0xFF059669,
                              ).withValues(alpha: isDark ? 0.5 : 0.25)
                            : const Color(
                                0xFFD97706,
                              ).withValues(alpha: isDark ? 0.5 : 0.25),
                      ),
                    ),
                    child: Text(
                      isComplete
                          ? '$doneEvaluators / $totalEvaluators Evaluated · Complete'
                          : '$doneEvaluators / $totalEvaluators Evaluated',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: isComplete
                            ? (isDark
                                  ? const Color(0xFF6EE7B7)
                                  : const Color(0xFF059669))
                            : (isDark
                                  ? const Color(0xFFFDE68A)
                                  : const Color(0xFFD97706)),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Teammate rows
              ...students.map((s) {
                final isCurrent = s.studentId == selectedStudentId;
                final pScore = s.peerScore;
                final pPct = pScore != null
                    ? (pScore / 100.0).clamp(0.0, 1.0)
                    : 0.0;
                final initials = s.name
                    .trim()
                    .split(' ')
                    .map((w) => w.isNotEmpty ? w[0] : '')
                    .take(2)
                    .join()
                    .toUpperCase();

                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: isCurrent
                        ? (isDark
                              ? const Color(0xFF075985).withValues(alpha: 0.3)
                              : const Color(0xFFF0F9FF))
                        : (isDark
                              ? DefensysTokens.mistSurface
                              : const Color(0xFFF8FAFC)),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: isCurrent
                          ? const Color(
                              0xFF0284C7,
                            ).withValues(alpha: isDark ? 0.7 : 0.4)
                          : (isDark
                                ? DefensysTokens.mistBorder
                                : const Color(0xFFE2E8F0)),
                      width: isCurrent ? 1.5 : 1.0,
                    ),
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 12,
                        backgroundColor: isCurrent
                            ? const Color(0xFF0284C7)
                            : (isDark
                                  ? DefensysTokens.mistBorder
                                  : const Color(0xFFE2E8F0)),
                        child: Text(
                          initials.isEmpty ? 'S' : initials,
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            color: isCurrent
                                ? Colors.white
                                : (isDark
                                      ? DefensysTokens.textSecondaryDark
                                      : const Color(0xFF475569)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 3,
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                s.name,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: isCurrent
                                      ? FontWeight.w800
                                      : FontWeight.w600,
                                  color: isCurrent
                                      ? (isDark
                                            ? DefensysTokens.textPrimaryDark
                                            : const Color(0xFF0F172A))
                                      : (isDark
                                            ? DefensysTokens.textPrimaryDark
                                            : const Color(0xFF334155)),
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (s.isLeader) ...[
                              const SizedBox(width: 5),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: isDark
                                      ? const Color(0xFF78350F)
                                      : const Color(0xFFFEF3C7),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                                child: Text(
                                  'LEADER',
                                  style: TextStyle(
                                    fontSize: 8,
                                    fontWeight: FontWeight.w800,
                                    color: isDark
                                        ? const Color(0xFFFDE68A)
                                        : const Color(0xFFB45309),
                                  ),
                                ),
                              ),
                            ],
                            if (isCurrent) ...[
                              const SizedBox(width: 5),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(
                                    0xFF0284C7,
                                  ).withValues(alpha: isDark ? 0.2 : 0.1),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                                child: Text(
                                  'INSPECTED',
                                  style: TextStyle(
                                    fontSize: 8,
                                    fontWeight: FontWeight.w800,
                                    color: isDark
                                        ? const Color(0xFF7DD3FC)
                                        : const Color(0xFF0284C7),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      // Mini progress bar
                      Expanded(
                        flex: 2,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: pPct,
                            minHeight: 4,
                            backgroundColor: isDark
                                ? DefensysTokens.mistBorder
                                : const Color(0xFFE2E8F0),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              pScore != null && pScore >= 75
                                  ? (isDark
                                        ? const Color(0xFF10B981)
                                        : const Color(0xFF059669))
                                  : (isDark
                                        ? const Color(0xFF38BDF8)
                                        : const Color(0xFF0284C7)),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        pScore != null
                            ? '${pScore.toStringAsFixed(1)}%'
                            : 'Pending',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: pScore != null
                              ? (isDark
                                    ? DefensysTokens.textPrimaryDark
                                    : const Color(0xFF0F172A))
                              : (isDark
                                    ? DefensysTokens.textSecondaryDark
                                    : const Color(0xFF94A3B8)),
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatusBadgeCell(bool isPassed, double? finalGrade, bool isDark) {
    if (finalGrade == null) {
      return Text(
        '—',
        style: TextStyle(
          color: isDark
              ? DefensysTokens.textSecondaryDark
              : const Color(0xFF94A3B8),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: isPassed
            ? (isDark ? const Color(0xFF064E3B) : const Color(0xFFECFDF5))
            : (isDark ? const Color(0xFF7F1D1D) : const Color(0xFFFEF2F2)),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: isPassed
              ? const Color(0xFF059669).withValues(alpha: isDark ? 0.5 : 0.25)
              : const Color(0xFFDC2626).withValues(alpha: isDark ? 0.5 : 0.25),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isPassed ? Icons.check_circle_rounded : Icons.cancel_rounded,
            size: 12,
            color: isPassed
                ? (isDark ? const Color(0xFF6EE7B7) : const Color(0xFF059669))
                : (isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626)),
          ),
          const SizedBox(width: 4),
          Text(
            isPassed ? 'PASSED' : 'FAILED',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: isPassed
                  ? (isDark ? const Color(0xFF6EE7B7) : const Color(0xFF059669))
                  : (isDark
                        ? const Color(0xFFF87171)
                        : const Color(0xFFDC2626)),
            ),
          ),
        ],
      ),
    );
  }

  List<_PanelistColumnDef> _extractPanelists(Map<String, dynamic> grade) {
    return gradePanelistColumns(grade)
        .map(
          (column) => _PanelistColumnDef(
            key: column['key']!,
            displayName: column['name']!,
          ),
        )
        .toList();
  }

  double? _getPanelistScoreForStudent({
    required Map<String, dynamic> grade,
    required List<Map<String, dynamic>> breakdowns,
    required String panelistKey,
    required int? studentId,
  }) {
    if (grade['panel_evaluation_scores'] is List) {
      return recordedPanelPercentage(grade, panelistKey, studentId);
    }
    final rows = breakdowns.where((b) {
      if (b['evaluation_type'] != 'panel') return false;

      final raw = b['remarks']?.toString() ?? '';
      final firstLine = raw.split('\n').first.trim();
      bool isMatch = false;
      if (b['panelist_key'] != null) {
        isMatch = b['panelist_key'] == panelistKey;
      } else if (firstLine.startsWith('Panelist:')) {
        final key = firstLine.substring('Panelist:'.length).trim();
        isMatch = key == panelistKey;
      } else if (firstLine.startsWith('Guest panelist:')) {
        final key = firstLine.substring('Guest panelist:'.length).trim();
        isMatch = key == panelistKey;
      }

      if (!isMatch) return false;

      final bSid = asInt(b['student_id'] ?? b['student']);
      if (bSid != null && studentId != null) {
        return bSid == studentId;
      }
      return true;
    }).toList();

    if (rows.isEmpty) return null;

    return rubricPercentage(
      rows.map(
        (row) => RubricScore(
          asDouble(row['score']) ?? 0,
          asDouble(row['max_score']) ?? 10,
          rubricWeight(row['weight_snapshot']),
        ),
      ),
    );
  }

  Widget _teamReturnLink(Map<String, dynamic>? grade) {
    if (widget.returnToBoard) {
      return Align(
        alignment: Alignment.centerLeft,
        child: ShadButton.ghost(
          key: const ValueKey('back-to-defense-operations'),
          onPressed: widget.onBack,
          leading: const Icon(Icons.arrow_back_rounded, size: 18),
          child: const Text('Back to Defense Operations'),
        ),
      );
    }
    final teamName = grade?['team_name']?.toString().trim() ?? '';
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: widget.onBack,
        icon: const Icon(Icons.arrow_back_rounded, size: 18),
        label: Text(
          teamName.isEmpty ? 'Back to team profile' : 'Back to $teamName',
        ),
      ),
    );
  }

  Widget _detailHeader({
    required String title,
    required String subtitle,
    required VoidCallback onBack,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.returnToTeam || widget.returnToBoard) ...[
          _teamReturnLink(null),
          const SizedBox(height: 8),
        ],
        Row(
          children: [
            if (!widget.returnToTeam && !widget.returnToBoard) ...[
              IconButton(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: DefensysUi.pageTitle),
                  if (subtitle.isNotEmpty)
                    Text(subtitle, style: DefensysUi.subtitle),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PanelistColumnDef {
  final String key;
  final String displayName;

  const _PanelistColumnDef({required this.key, required this.displayName});
}

class _StudentDetailData {
  final int? studentId;
  final String name;
  final bool isLeader;
  final Map<String, double?> panelistScores;
  final double? panelScore;
  final double? panelContrib;
  final double? adviserScore;
  final double? adviserContrib;
  final double? peerScore;
  final double? peerContrib;
  final double? finalGrade;

  const _StudentDetailData({
    this.studentId,
    required this.name,
    this.isLeader = false,
    this.panelistScores = const {},
    this.panelScore,
    this.panelContrib,
    this.adviserScore,
    this.adviserContrib,
    this.peerScore,
    this.peerContrib,
    this.finalGrade,
  });
}
