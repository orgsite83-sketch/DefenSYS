import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../services/capstone_deliverables_provider.dart';
import '../../../theme/defensys_tokens.dart';
import '../../../widgets/student_team_setup_tasks.dart';
import 'team/next_defense_card.dart';
import 'team/peer_review_card.dart';
import 'team/team_members_card.dart';
import 'team/team_overview_card.dart';
import 'team/team_overview_format.dart';
import '../../../services/academic/team_formation_service.dart';
import '../../../services/dashboard_provider.dart';
import '../../../services/app/data_refresh_provider.dart';
import '../../../widgets/repository/team_concept_title_editor.dart';
import '../../../widgets/repository/shared_concept_review.dart'
    show systemLetter;
import 'student_stage_data.dart';
import '../../../services/academic/team_concept_service.dart';
import '../../../widgets/repository/title_review_card.dart';
import '../../../widgets/shadcn/defensys_shadcn_scope.dart';

/// Screen 1: the student's Team tab.
/// Resolves the dashboard payload and lays out the section widgets in
/// `team/`: team identity, next defense (countdown + stage tracker), the
/// peer-evaluation call to action, and the roster.
class TeamTab extends ConsumerStatefulWidget {
  final Map<String, dynamic>? studentData;
  final Future<void> Function()? onRefresh;
  final void Function(int index, {int? subTabIndex})? onSelectTab;
  final void Function(int projectId, String? stageLabel)? onOpenIntegration;

  const TeamTab({
    super.key,
    required this.studentData,
    this.onRefresh,
    this.onSelectTab,
    this.onOpenIntegration,
  });

  @override
  ConsumerState<TeamTab> createState() => _TeamTabState();
}

class _TeamTabState extends ConsumerState<TeamTab> {
  final _conceptOverrides = <String, Map<String, dynamic>>{};

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.onRefresh == null) return;
      final team = widget.studentData?['team'] as Map<String, dynamic>?;
      if (team == null) return;
      final deliv = ref.read(capstoneDeliverablesProvider);
      if (deliv.stageOptions.isNotEmpty) return;

      final isCapstone = team['isCapstone'] == true;
      final yearLevel = widget.studentData?['year_level']?.toString().trim();

      ref
          .read(capstoneDeliverablesProvider.notifier)
          .fetchDeliverables(
            scope: isCapstone ? 'capstone' : 'pit',
            yearLevel: isCapstone
                ? null
                : (yearLevel?.isNotEmpty == true ? yearLevel : null),
          );
    });
  }

  @override
  void didUpdateWidget(TeamTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.studentData, widget.studentData)) {
      _conceptOverrides.clear();
    }
    if (widget.onRefresh == null) return;
    final oldTeam = oldWidget.studentData?['team'];
    final newTeam = widget.studentData?['team'] as Map<String, dynamic>?;
    if (newTeam != null &&
        (oldTeam?['id'] != newTeam['id'] ||
            oldTeam?['isCapstone'] != newTeam['isCapstone'])) {
      final isCapstone = newTeam['isCapstone'] == true;
      final yearLevel = widget.studentData?['year_level']?.toString().trim();
      ref
          .read(capstoneDeliverablesProvider.notifier)
          .fetchDeliverables(
            scope: isCapstone ? 'capstone' : 'pit',
            yearLevel: isCapstone
                ? null
                : (yearLevel?.isNotEmpty == true ? yearLevel : null),
          );
    }
  }

  @override
  Widget build(BuildContext context) {
    final studentData = widget.studentData;
    final onRefresh = widget.onRefresh;
    final onSelectTab = widget.onSelectTab;

    final team = studentData?['team'] as Map<String, dynamic>?;
    final members =
        (studentData?['members'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final studentInfo = studentData?['student'] as Map<String, dynamic>?;
    final isCapstone = team?['isCapstone'] == true;

    if (team == null) {
      final emptyContent = Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (onRefresh != null)
                StudentTeamSetupTasks(
                  showSectionTasks: false,
                  onRefresh: onRefresh,
                  onOpenIntegration: widget.onOpenIntegration,
                ),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: DefensysTokens.maroonOf(
                    context,
                  ).withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.group_off_rounded,
                  size: 48,
                  color: DefensysTokens.maroonTextOf(context),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'No Team Assigned Yet',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: DefensysTokens.textPrimaryOf(context),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'You will see your project details, defense timeline, and teammate roster once an instructor or administrator assigns you to a team.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: DefensysTokens.textSecondaryOf(context),
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 20),
              if (onRefresh != null)
                OutlinedButton.icon(
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Refresh Status'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: DefensysTokens.maroonOf(context),
                    side: BorderSide(color: DefensysTokens.maroonOf(context)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );

      if (onRefresh == null) return emptyContent;

      return RefreshIndicator(
        color: DefensysTokens.maroonOf(context),
        onRefresh: onRefresh,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.7,
            child: emptyContent,
          ),
        ),
      );
    }

    final delivState = ref.watch(capstoneDeliverablesProvider);
    final teamData = delivState.teams
        .where((t) => t['id'] == team['id'])
        .firstOrNull;

    final teamName = team['name']?.toString() ?? 'Team Project';
    final rawProjectTitle =
        team['projectTitle']?.toString() ??
        team['project_title']?.toString() ??
        '';
    final projectTitle =
        team['project_pending'] == true || rawProjectTitle.trim().isEmpty
        ? 'Project not selected'
        : rawProjectTitle;
    final semester = team['semester']?.toString() ?? '';
    final schoolYear = team['schoolYear']?.toString() ?? '';
    final section =
        team['section']?.toString() ??
        widget.studentData?['section']?.toString() ??
        '';
    final yearLevel =
        team['yearLevel']?.toString() ??
        widget.studentData?['year_level']?.toString() ??
        '';
    final adviserName =
        team['adviserName']?.toString() ?? (isCapstone ? 'Unassigned' : 'N/A');

    // Dynamic stage resolution
    final backendStageOptions =
        (widget.studentData?['stage_options'] as List?)
            ?.map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty)
            .toList() ??
        const <String>[];

    final stagesList =
        (widget.studentData?['stages'] as List? ??
                teamData?['stages'] as List? ??
                [])
            .cast<Map<String, dynamic>>();

    final stagesListOptions = stagesList
        .map((s) => s['stage_label']?.toString().trim() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();

    final stageOptions =
        widget.studentData?.containsKey('stage_options') == true
        ? backendStageOptions
        : (delivState.stageOptions.isNotEmpty
              ? delivState.stageOptions
              : stagesListOptions);

    final rawActiveStageName =
        teamData?['current_stage']?.toString() ??
        teamData?['current_defense_stage']?.toString() ??
        teamData?['ready_for_stage']?.toString() ??
        team['currentStage']?.toString() ??
        team['readyForStage']?.toString() ??
        team['ready_for_stage']?.toString() ??
        widget.studentData?['current_stage']?.toString() ??
        (stageOptions.isNotEmpty ? stageOptions.first : '');

    final activeStageName = stageOptions.isEmpty
        ? ''
        : (stageOptions.any(
                (s) =>
                    s.trim().toLowerCase() ==
                    rawActiveStageName.trim().toLowerCase(),
              )
              ? rawActiveStageName
              : stageOptions.first);

    final schedule = studentStageRecord(
      stage: activeStageName,
      stages: stagesList,
      field: 'schedule',
      fallback: studentData?['schedule'] as Map<String, dynamic>?,
    );
    final grades = studentStageRecord(
      stage: activeStageName,
      stages: stagesList,
      field: 'grade',
      fallback: studentData?['grades'] as Map<String, dynamic>?,
    );

    final hasPendingPeer = StudentTaskBadgeHelper.hasPendingPeerEval(
      studentData,
    );
    final peerEvalComplete =
        !hasPendingPeer &&
        (studentData?['myPeerEvalComplete'] == true ||
            studentData?['peerEvalComplete'] == true);

    // Extract set of evaluated teammate IDs/names
    final mySubmissions =
        (studentData?['myPeerSubmissions'] as List?)
            ?.cast<Map<String, dynamic>>() ??
        [];
    final evaluatedTeammateKeys = <String>{};
    for (final sub in mySubmissions) {
      final id =
          sub['evaluateeId']?.toString() ?? sub['evaluatee_id']?.toString();
      if (id != null && id.isNotEmpty) evaluatedTeammateKeys.add(id);
      final name =
          sub['evaluateeName']?.toString() ?? sub['evaluatee_name']?.toString();
      if (name != null && name.trim().isNotEmpty) {
        evaluatedTeammateKeys.add(name.trim().toLowerCase());
      }
    }
    if (evaluatedTeammateKeys.isEmpty) {
      final stages =
          (studentData?['stages'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      for (final s in stages) {
        if (s['stage_label']?.toString().trim().toLowerCase() !=
            activeStageName.trim().toLowerCase()) {
          continue;
        }
        final stageSubs =
            (s['my_peer_submissions'] as List?)?.cast<Map<String, dynamic>>() ??
            [];
        for (final sub in stageSubs) {
          final id =
              sub['evaluateeId']?.toString() ?? sub['evaluatee_id']?.toString();
          if (id != null && id.isNotEmpty) evaluatedTeammateKeys.add(id);
          final name =
              sub['evaluateeName']?.toString() ??
              sub['evaluatee_name']?.toString();
          if (name != null && name.trim().isNotEmpty) {
            evaluatedTeammateKeys.add(name.trim().toLowerCase());
          }
        }
      }
    }

    final needsName =
        team['needs_name'] == true || team['setup_pending'] == true;
    final isLeader = StudentTaskBadgeHelper.isTeamLeader(widget.studentData);

    final leaderMember = members
        .where((m) => m['isLeader'] == true || m['is_leader'] == true)
        .firstOrNull;
    final leaderName =
        team['leader_name']?.toString() ??
        leaderMember?['name']?.toString() ??
        leaderMember?['first_name']?.toString() ??
        '';

    Map<String, dynamic>? conceptWorkflow;
    for (final s in stagesList) {
      if ('${s['stage_label']}'.trim().toLowerCase() !=
          activeStageName.trim().toLowerCase()) {
        continue;
      }
      if (s['team_id'] != null && s['team_id'] != team['id']) continue;
      final cw = s['concept_workflow'];
      if (cw is Map &&
          (cw['enabled'] == true ||
              (cw['concepts'] as List? ?? []).isNotEmpty)) {
        conceptWorkflow = Map<String, dynamic>.from(cw);
        break;
      }
    }
    conceptWorkflow =
        _conceptOverrides['${team['id']}:$activeStageName'] ?? conceptWorkflow;
    final concepts = (conceptWorkflow?['concepts'] as List? ?? [])
        .whereType<Map>()
        .map((c) => Map<String, dynamic>.from(c))
        .toList();
    final isSharedSystem =
        conceptWorkflow?['section_project_id'] != null ||
        conceptWorkflow?['shared_import_pending'] == true ||
        conceptWorkflow?['selection_mode'] == 'shared_module' ||
        team['section_project_id'] != null;
    final hasConceptWorkflow = conceptWorkflow != null && concepts.isNotEmpty;
    final isPendingSelection =
        team['project_pending'] == true ||
        rawProjectTitle.trim().isEmpty ||
        conceptWorkflow?['status'] != 'approved';

    // Roster rows resolved once so the roster and peer-review card agree.
    final memberEntries = [
      for (final m in members)
        () {
          final rawName = m['name']?.toString().trim() ?? '';
          final username = m['username']?.toString() ?? '';
          final name = rawName.isEmpty || rawName == username
              ? 'Student'
              : displayPersonName(rawName);
          final isCurrent =
              m['id']?.toString() == studentInfo?['id']?.toString() ||
              (username.isNotEmpty &&
                  username == studentInfo?['username']?.toString());
          final isEvaluated =
              peerEvalComplete ||
              evaluatedTeammateKeys.contains(m['id']?.toString() ?? '') ||
              evaluatedTeammateKeys.contains(rawName.toLowerCase()) ||
              (username.isNotEmpty && evaluatedTeammateKeys.contains(username));
          return TeamMemberEntry(
            name: name,
            isLeader: m['isLeader'] == true || m['is_leader'] == true,
            isCurrent: isCurrent,
            isEvaluated: isEvaluated,
          );
        }(),
    ];
    // Peer evaluation covers every member, including the student's own
    // self-evaluation (see PeerEvalTab and StudentTaskBadgeHelper).
    void openPeerEval() => onSelectTab?.call(1, subTabIndex: 2);
    final teamId = team['id'] as int?;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (onRefresh != null ||
            team['setup_pending'] == true ||
            team['project_pending'] == true)
          StudentTeamSetupTasks(
            showSectionTasks: false,
            onOpenRepository: () => onSelectTab?.call(1, subTabIndex: 1),
            onOpenIntegration: widget.onOpenIntegration,
            onRefresh: onRefresh,
            refreshKey: delivState.teams,
            showConceptTasks: false,
          ),
        // 1. Team identity
        TeamOverviewCard(
          teamData: team,
          teamName: teamName,
          projectTitle: projectTitle,
          isCapstone: isCapstone,
          yearLevel: yearLevel,
          section: section,
          semester: semester,
          schoolYear: schoolYear,
          adviserName: adviserName,
          leaderName: leaderName,
          needsName: needsName,
          onNameTeam: needsName && isLeader && teamId != null
              ? () => _handleNameTeam(teamId, teamName)
              : null,
          conceptProgress: hasConceptWorkflow && isPendingSelection
              ? '${concepts.where((c) => '${c['title'] ?? ''}'.trim().isNotEmpty).length} of ${concepts.length} ${isSharedSystem ? 'module' : 'concept'} titles provided'
              : null,
        ),
        if (hasConceptWorkflow && isPendingSelection) ...[
          const SizedBox(height: 12),
          _buildProposedConceptsCard(
            workflow: conceptWorkflow,
            teamId: team['id'] as int,
            stageLabel: activeStageName,
            concepts: concepts,
            isSharedSystem: isSharedSystem,
            isLeader: isLeader,
            onEdit: () =>
                _editConceptTitles(team['id'] as int, activeStageName),
            onSelectTab: onSelectTab,
          ),
        ],
        const SizedBox(height: DefensysTokens.spacingMd),

        // 2. Next defense / current stage (focal card)
        NextDefenseCard(
          activeStageName: activeStageName,
          isCapstone: isCapstone,
          stageOptions: stageOptions,
          stages: stagesList,
          schedule: schedule,
          grades: grades,
          onOpenDetails: () => onSelectTab?.call(1, subTabIndex: 0),
        ),

        // 3. Peer evaluation — the one place this task is asked for
        if (hasPendingPeer || peerEvalComplete) ...[
          const SizedBox(height: DefensysTokens.spacingMd),
          PeerReviewCard(
            reviewed: memberEntries.where((m) => m.isEvaluated).length,
            total: memberEntries.length,
            complete: peerEvalComplete,
            onOpen: openPeerEval,
          ),
        ],
        const SizedBox(height: DefensysTokens.spacingMd),

        // 4. Roster
        TeamMembersCard(
          members: memberEntries,
          showReviewStatus: hasPendingPeer || peerEvalComplete,
          onOpenPeerEval: openPeerEval,
        ),
        const SizedBox(height: DefensysTokens.spacing2xl),
      ],
    );

    const pagePadding = EdgeInsets.all(DefensysTokens.spacingLg);
    if (onRefresh == null) {
      return SingleChildScrollView(padding: pagePadding, child: content);
    }

    return RefreshIndicator(
      color: DefensysTokens.maroonOf(context),
      onRefresh: onRefresh,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: pagePadding,
        child: content,
      ),
    );
  }

  Future<void> _handleNameTeam(int teamId, String currentName) async {
    final name = await showTeamNameDialog(context, initialName: currentName);
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      await ref
          .read(teamFormationServiceProvider)
          .completeName(teamId, name.trim());
      await widget.onRefresh?.call();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    }
  }

  Future<void> _editConceptTitles(int teamId, String stageLabel) async {
    final workflow = await editTeamConceptTitles(
      context,
      teamId: teamId,
      stageLabel: stageLabel,
    );
    if (workflow == null || !mounted) return;
    setState(() => _conceptOverrides['$teamId:$stageLabel'] = workflow);
    ref
        .read(dashboardProvider('student').notifier)
        .applyStudentConceptWorkflow(teamId, stageLabel, workflow);
    ref.read(dataRefreshProvider.notifier).markChanged(const [
      DataArea.dashboard,
      DataArea.teams,
      DataArea.deliverables,
    ]);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          (workflow['concepts'] as List? ?? []).whereType<Map>().any(
                (c) => '${c['title'] ?? ''}'.trim().isEmpty,
              )
              ? 'Draft saved. Complete the remaining titles before review.'
              : workflow['section_project_id'] != null ||
                    workflow['shared_import_pending'] == true
              ? 'Module titles saved.'
              : 'Concept titles saved.',
        ),
      ),
    );
    await widget.onRefresh?.call();
  }

  // ─── 1B. PROPOSED CONCEPTS OVERVIEW CARD ──────────────────────────────────

  Widget _buildProposedConceptsCard({
    required Map<String, dynamic> workflow,
    required int teamId,
    required String stageLabel,
    required List<Map<String, dynamic>> concepts,
    required bool isSharedSystem,
    required bool isLeader,
    required VoidCallback onEdit,
    required void Function(int index, {int? subTabIndex})? onSelectTab,
  }) {
    if (workflow['title_workflow_version'] == 2) {
      return DefensysShadcnScope(
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: DefensysTokens.surfaceOf(context),
            border: Border.all(color: DefensysTokens.borderOf(context)),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isSharedSystem
                    ? 'Proposed module titles'
                    : 'Proposed concept titles',
                style: DefensysTokens.body,
              ),
              for (final concept in concepts)
                TitleReviewCard(
                  key: ValueKey('student-title-$teamId-${concept['key']}'),
                  concept: concept,
                  onAction: (action, title, reason) async {
                    final updated = await ref
                        .read(teamConceptServiceProvider)
                        .titleAction(
                          teamId,
                          stageLabel,
                          workflow,
                          '${concept['key']}',
                          action,
                          title,
                          reason,
                        );
                    if (!mounted) return false;
                    setState(
                      () => _conceptOverrides['$teamId:$stageLabel'] = updated,
                    );
                    ref
                        .read(dashboardProvider('student').notifier)
                        .applyStudentConceptWorkflow(
                          teamId,
                          stageLabel,
                          updated,
                        );
                    ref.read(dataRefreshProvider.notifier).markChanged(const [
                      DataArea.dashboard,
                      DataArea.teams,
                      DataArea.deliverables,
                    ]);
                    await widget.onRefresh?.call();
                    return true;
                  },
                ),
            ],
          ),
        ),
      );
    }
    final canEditTitles =
        isLeader && StudentTaskBadgeHelper.canEditConceptTitles(workflow);
    final status = switch (workflow['status']) {
      'concepts_needed' =>
        isSharedSystem ? 'Modules needed' : 'Concepts needed',
      'replacement_concepts_needed' => 'Replacement needed',
      'concept_review_pending' => 'Review pending',
      'concept_endorsement_pending' => 'Awaiting endorsement',
      'module_confirmation_pending' => 'Awaiting module confirmation',
      'shared_clearance_pending' => 'Team endorsed · Shared papers pending',
      'shared_acknowledgment_pending' =>
        'Team endorsed · Adviser shared review pending',
      'ready_to_schedule' => 'Ready to schedule',
      'scheduled' => 'Hearing scheduled',
      'approved' => 'Approved',
      _ => isSharedSystem ? 'Module stage' : 'Concept Stage',
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceOf(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: DefensysTokens.borderOf(context)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: DefensysTokens.darkGold.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.lightbulb_outline_rounded,
                  color: DefensysTokens.darkGold,
                  size: 17,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isSharedSystem ? 'Proposed Modules' : 'Proposed Concepts',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                    color: DefensysTokens.textPrimaryOf(context),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: DefensysTokens.panelOf(context),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: DefensysTokens.borderOf(context)),
                ),
                child: Text(
                  status,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: DefensysTokens.textSecondaryOf(context),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: isSharedSystem ? 24 : 12),
          if (concepts.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                isSharedSystem
                    ? 'No modules configured for this stage yet.'
                    : 'No concepts configured for this stage yet.',
                style: TextStyle(
                  fontSize: 12,
                  color: DefensysTokens.textSecondaryOf(context),
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          for (var i = 0; i < concepts.length; i++) ...[
            Builder(
              builder: (context) {
                final c = concepts[i];
                final modTitle = c['title']?.toString().trim() ?? '';
                final systemTitle = '${c['system_title'] ?? ''}'.trim();
                final docStatus = c['documents_status']?.toString() ?? '';
                final confirmed = c['faculty_confirmed'] == true;

                return Container(
                  margin: EdgeInsets.only(bottom: isSharedSystem ? 0 : 6),
                  padding: isSharedSystem
                      ? EdgeInsets.zero
                      : const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: isSharedSystem
                      ? null
                      : BoxDecoration(
                          color: DefensysTokens.panelOf(context),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: confirmed
                                ? const Color(0xFF86EFAC)
                                : DefensysTokens.borderOf(context),
                            width: 1.0,
                          ),
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (isSharedSystem && i > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: Divider(
                            height: 1,
                            color: DefensysTokens.borderOf(context),
                          ),
                        ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          if (isSharedSystem)
                            Expanded(
                              child: Text(
                                'System ${systemLetter(c['key'])}',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: DefensysTokens.textPrimaryOf(context),
                                ),
                              ),
                            )
                          else
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: DefensysTokens.maroonOf(
                                  context,
                                ).withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                'Concept ${i + 1}',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.bold,
                                  color: DefensysTokens.maroonOf(context),
                                ),
                              ),
                            ),
                          const SizedBox(width: 12),
                          if (confirmed)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFDCFCE7),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: const Color(0xFF86EFAC),
                                ),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.check_rounded,
                                    size: 10,
                                    color: Color(0xFF15803D),
                                  ),
                                  SizedBox(width: 3),
                                  Text(
                                    'Confirmed',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF15803D),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else if (docStatus == 'uploaded' ||
                              docStatus == 'ready')
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: DefensysTokens.surfaceOf(context),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: DefensysTokens.borderOf(context),
                                ),
                              ),
                              child: Text(
                                'Paper ready',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: DefensysTokens.textSecondaryOf(
                                    context,
                                  ),
                                ),
                              ),
                            )
                          else
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: DefensysTokens.surfaceOf(context),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                docStatus.isNotEmpty
                                    ? docStatus.replaceAll('_', ' ')
                                    : 'Pending',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: DefensysTokens.textSecondaryOf(
                                    context,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (isSharedSystem) ...[
                        const SizedBox(height: 8),
                        Text(
                          systemTitle.isEmpty
                              ? 'System name not yet provided'
                              : systemTitle,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: DefensysTokens.textSecondaryOf(context),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Module title',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: DefensysTokens.textPrimaryOf(context),
                          ),
                        ),
                      ],
                      SizedBox(height: isSharedSystem ? 8 : 5),
                      Text(
                        modTitle.isNotEmpty
                            ? modTitle
                            : (isSharedSystem
                                  ? 'Module title not yet proposed'
                                  : 'Concept title not yet proposed'),
                        style: TextStyle(
                          fontSize: isSharedSystem ? 14 : 13,
                          fontWeight: FontWeight.w600,
                          color: modTitle.isNotEmpty
                              ? DefensysTokens.textPrimaryOf(context)
                              : DefensysTokens.steelGrey,
                          fontStyle: modTitle.isEmpty
                              ? FontStyle.italic
                              : FontStyle.normal,
                          height: isSharedSystem ? 1.5 : 1.25,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
          if (isSharedSystem)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Divider(
                height: 1,
                color: DefensysTokens.borderOf(context),
              ),
            )
          else
            const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (canEditTitles) ...[
                  Expanded(
                    child: FilledButton.icon(
                      key: const ValueKey('edit-team-concepts'),
                      onPressed: onEdit,
                      style: FilledButton.styleFrom(
                        backgroundColor: DefensysTokens.maroonOf(context),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                      ),
                      icon: const Icon(Icons.edit_outlined, size: 14),
                      label: Text(
                        isSharedSystem
                            ? 'Edit module titles'
                            : 'Edit concept titles',
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => isSharedSystem
                        ? onSelectTab?.call(3)
                        : onSelectTab?.call(1, subTabIndex: 1),
                    icon: Icon(
                      isSharedSystem
                          ? Icons.hub_outlined
                          : Icons.description_outlined,
                      size: 14,
                      color: DefensysTokens.maroonOf(context),
                    ),
                    label: Text(
                      isSharedSystem ? 'Integration →' : 'View deliverables',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: DefensysTokens.maroonOf(context),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: DefensysTokens.maroonOf(context),
                      side: BorderSide(
                        color: DefensysTokens.maroonOf(
                          context,
                        ).withValues(alpha: 0.3),
                      ),
                      backgroundColor: isSharedSystem
                          ? DefensysTokens.maroonOf(
                              context,
                            ).withValues(alpha: 0.04)
                          : null,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
