import 'package:defensys/theme/defensys_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:defensys/services/academic/team_formation_service.dart';
import 'package:defensys/services/unsaved_changes_provider.dart';
import 'package:defensys/services/auth_provider.dart';
import 'dialogs/generate_teams_dialog.dart';
import 'student_teams_screen.dart';

Future<bool?> openTeamCreation(
  BuildContext context, {
  bool importTab = false,
  String? level,
  String? section,
  String? event,
  bool instructor = false,
}) {
  String current = '';
  try {
    current = GoRouterState.of(context).uri.path;
  } catch (_) {}
  final base = current.startsWith('/admin/')
      ? '/admin/student-teams'
      : (instructor ||
            current.startsWith('/faculty/deliverables') ||
            (current.isEmpty && section != null && section.isNotEmpty))
      ? '/faculty/deliverables'
      : '/faculty/student-teams';
  final targetUri = Uri(
    path: '$base/creation',
    queryParameters: {
      'tab': importTab ? 'import' : 'generate',
      if (level != null && level.isNotEmpty) 'level': level,
      if (section != null && section.isNotEmpty) 'section': section,
      if (event != null && event.isNotEmpty) 'event': event,
    },
  ).toString();

  try {
    return context.push<bool>(targetUri);
  } catch (_) {
    return Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => importTab
            ? Scaffold(
                backgroundColor: DefensysTokens.backgroundOf(context),
                body: StudentTeamsScreen(
                  mode: base == '/faculty/deliverables'
                      ? TeamListMode.pitInstructor
                      : (base.startsWith('/admin')
                            ? TeamListMode.capstoneAdmin
                            : TeamListMode.pitLead),
                  initialBulkImport: true,
                  pitYearLevel: level
                      ?.replaceAll(RegExp(r'\s+(PIT|Capstone)$'), '')
                      .trim(),
                  pitSection: section,
                  initialPitEvent: event,
                ),
              )
            : TeamCreationPage(
                initialTab: 'generate',
                initialLevel: level,
                initialSection: section,
                initialEvent: event,
                importMode: base == '/faculty/deliverables'
                    ? TeamListMode.pitInstructor
                    : base.startsWith('/admin')
                    ? TeamListMode.capstoneAdmin
                    : TeamListMode.pitLead,
              ),
      ),
    );
  }
}

List<Map<String, dynamic>> _maps(dynamic value) => (value as List? ?? [])
    .map((e) => Map<String, dynamic>.from(e as Map))
    .toList();

class TeamCreationPage extends ConsumerStatefulWidget {
  const TeamCreationPage({
    super.key,
    this.initialTab = 'generate',
    this.initialLevel,
    this.initialSection,
    this.initialEvent,
    this.importMode,
  });
  final String initialTab;
  final String? initialLevel, initialSection, initialEvent;
  final TeamListMode? importMode;
  @override
  ConsumerState<TeamCreationPage> createState() => _TeamCreationPageState();
}

class _TeamCreationPageState extends ConsumerState<TeamCreationPage> {
  Map<String, dynamic>? config;
  String? level, event, error, selectedSection;
  String? get currentSection => selectedSection;
  List<String> get assignedSections {
    final sections =
        _maps(config?['assignments'])
            .where(
              (a) => a['year_level'] == level?.split(' ').take(2).join(' '),
            )
            .map((a) => a['section']?.toString().trim() ?? '')
            .where((section) => section.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    return sections;
  }

  final busyTabs = <int, bool>{}, dirtyTabs = <int, bool>{};
  late final UnsavedChangesNotifier guard;
  late final UnsavedChangesSaveDraftNotifier draftGuard;
  bool get busy => busyTabs.values.any((v) => v);
  bool get dirty => dirtyTabs.values.any((v) => v);
  List<Map<String, dynamic>> get events => _maps(config?['events'])
      .where(
        (e) =>
            e['year_level'] == level?.split(' ').take(2).join(' ') &&
            e['is_officially_complete'] != true,
      )
      .toList();

  @override
  void initState() {
    super.initState();
    guard = ref.read(unsavedChangesProvider.notifier);
    draftGuard = ref.read(unsavedChangesSaveDraftProvider.notifier);
    if (widget.initialTab != 'import') Future.microtask(load);
  }

  @override
  void dispose() {
    releaseUnsavedChangesAfterFrame(guard, draftGuard);
    super.dispose();
  }

  Future<void> load() async {
    try {
      final result = await ref.read(teamFormationServiceProvider).context();
      if (!mounted) return;
      final levels = List<String>.from(result['levels'] as List);
      setState(() {
        config = result;
        error = null;
        final preferred = widget.initialLevel == 'Capstone'
            ? (result['semester']?['label']?.toString().contains('1st') == true
                  ? '4th Year Capstone'
                  : '3rd Year Capstone')
            : widget.initialLevel;
        level = levels.contains(preferred) ? preferred : levels.firstOrNull;
        selectedSection = assignedSections.contains(widget.initialSection)
            ? widget.initialSection
            : assignedSections.firstOrNull ?? widget.initialSection;
        event = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() => error = e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  void track(int index, {bool? saving, bool? edited}) {
    if (!mounted ||
        (saving == null || busyTabs[index] == saving) &&
            (edited == null || dirtyTabs[index] == edited)) {
      return;
    }
    setState(() {
      if (saving != null) busyTabs[index] = saving;
      if (edited != null) dirtyTabs[index] = edited;
    });
    guard.setDirty(dirty);
    draftGuard.setCallback(null);
  }

  Future<bool> canLeave() async {
    if (busy) return false;
    if (!dirty) return true;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Leave team creation?'),
            content: const Text(
              'Your unsaved team previews will be discarded.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Stay'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Discard and leave'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> back({bool saved = false}) async {
    if (!saved && !await canLeave() || !mounted) return;
    setState(() {
      busyTabs.clear();
      dirtyTabs.clear();
    });
    guard.setDirty(false);
    // PopScope must rebuild before a programmatic pop after discarding a draft.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (context.canPop()) {
        context.pop(saved);
      } else {
        context.go(
          GoRouterState.of(context).uri.path.replaceFirst('/creation', ''),
        );
      }
    });
  }

  Future<void> changeContext(String? nextLevel, String? nextEvent) async {
    if (!await canLeave() || !mounted) return;
    setState(() {
      dirtyTabs.clear();
      busyTabs.clear();
      level = nextLevel;
      if (!assignedSections.contains(selectedSection)) {
        selectedSection = assignedSections.firstOrNull;
      }
      event = events.any((e) => e['event_name'] == nextEvent)
          ? nextEvent
          : null;
    });
    guard.setDirty(false);
  }

  Future<void> changeSection(String nextSection) async {
    if (!assignedSections.contains(nextSection) ||
        !await canLeave() ||
        !mounted) {
      return;
    }
    setState(() {
      dirtyTabs.clear();
      busyTabs.clear();
      selectedSection = nextSection;
    });
    guard.setDirty(false);
  }

  @override
  Widget build(BuildContext context) {
    // Import links and roles without generation access share the established
    // bulk importer. Team generation owns no upload/review/commit implementation.
    if (widget.initialTab == 'import' || config?['can_generate'] == false) {
      final user = ref.watch(authProvider).user;
      final mode =
          widget.importMode ??
          (config?['can_manage_policy'] == false
              ? TeamListMode.pitInstructor
              : user?['role'] == 'admin'
              ? TeamListMode.capstoneAdmin
              : TeamListMode.pitLead);
      return Scaffold(
        backgroundColor: DefensysTokens.backgroundOf(context),
        body: StudentTeamsScreen(
          mode: mode,
          initialBulkImport: true,
          pitYearLevel: (level ?? widget.initialLevel)
              ?.replaceAll(RegExp(r'\s+(PIT|Capstone)$'), '')
              .trim(),
          pitSection: widget.initialSection,
          initialPitEvent: widget.initialEvent,
        ),
      );
    }
    final levels = List<String>.from(config?['levels'] as List? ?? []);
    final scopeKey = '$level-$event-$currentSection';
    return PopScope(
      canPop: !busy && !dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) back();
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Back to teams',
                      onPressed: busy ? null : back,
                      icon: const Icon(Icons.arrow_back),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Generate teams',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      config?['semester']?['display_name']?.toString() ??
                          'Active semester',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (config != null && levels.isNotEmpty) ...[
                      if (level != null)
                        if (levels.length > 1)
                          PopupMenuButton<String>(
                            tooltip: 'Switch year level',
                            initialValue: level,
                            onSelected: busy
                                ? null
                                : (v) => changeContext(v, null),
                            itemBuilder: (context) => levels
                                .map(
                                  (v) =>
                                      PopupMenuItem(value: v, child: Text(v)),
                                )
                                .toList(),
                            child: Chip(
                              avatar: const Icon(
                                Icons.school_outlined,
                                size: 16,
                              ),
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    level!,
                                    style: const TextStyle(
                                      fontFamily:
                                          DefensysTokens.fontFamilyInter,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  const Icon(Icons.arrow_drop_down, size: 16),
                                ],
                              ),
                            ),
                          )
                        else
                          Chip(
                            avatar: const Icon(Icons.school_outlined, size: 16),
                            label: Text(
                              level!,
                              style: const TextStyle(
                                fontFamily: DefensysTokens.fontFamilyInter,
                              ),
                            ),
                          ),
                      if (currentSection?.isNotEmpty == true)
                        if (assignedSections.length > 1)
                          PopupMenuButton<String>(
                            key: const ValueKey('team-creation-section'),
                            tooltip: 'Switch assigned section',
                            initialValue: currentSection,
                            onSelected: busy ? null : changeSection,
                            itemBuilder: (context) => assignedSections
                                .map(
                                  (section) => PopupMenuItem(
                                    value: section,
                                    child: Text(section),
                                  ),
                                )
                                .toList(),
                            child: Chip(
                              avatar: const Icon(
                                Icons.groups_outlined,
                                size: 16,
                              ),
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Section $currentSection',
                                    style: const TextStyle(
                                      fontFamily:
                                          DefensysTokens.fontFamilyInter,
                                    ),
                                  ),
                                  const Icon(Icons.arrow_drop_down, size: 16),
                                ],
                              ),
                            ),
                          )
                        else
                          Chip(
                            avatar: const Icon(Icons.groups_outlined, size: 16),
                            label: Text(
                              'Section $currentSection',
                              style: const TextStyle(
                                fontFamily: DefensysTokens.fontFamilyInter,
                              ),
                            ),
                          ),
                      if (event?.isNotEmpty == true)
                        if (events.length > 1)
                          PopupMenuButton<String>(
                            tooltip: 'Switch PIT event',
                            initialValue: event,
                            onSelected: busy
                                ? null
                                : (v) => changeContext(level, v),
                            itemBuilder: (context) => events
                                .map(
                                  (e) => PopupMenuItem(
                                    value: e['event_name'].toString(),
                                    child: Text(e['event_name'].toString()),
                                  ),
                                )
                                .toList(),
                            child: Chip(
                              avatar: const Icon(
                                Icons.event_outlined,
                                size: 16,
                              ),
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    event!,
                                    style: const TextStyle(
                                      fontFamily:
                                          DefensysTokens.fontFamilyInter,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  const Icon(Icons.arrow_drop_down, size: 16),
                                ],
                              ),
                            ),
                          )
                        else
                          Chip(
                            avatar: const Icon(Icons.event_outlined, size: 16),
                            label: Text(
                              event!,
                              style: const TextStyle(
                                fontFamily: DefensysTokens.fontFamilyInter,
                              ),
                            ),
                          ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  TextButton(onPressed: load, child: const Text('Retry')),
                ],
              ),
            ),
          if (config == null && error == null) const LinearProgressIndicator(),
          if (config != null && levels.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'No active instructor assignment is available. Ask your admin/PIT lead to assign your handled section.',
              ),
            ),
          if (config != null && level != null) ...[
            Expanded(
              child: GenerateTeamsDialog(
                key: ValueKey('generate-$scopeKey'),
                embedded: true,
                levels: [level!],
                initialLevel: level!,
                semester: Map<String, dynamic>.from(config!['semester'] as Map),
                initialSection: currentSection,
                initialEvent: event,
                events: events,
                onBusyChanged: (v) => track(1, saving: v),
                onDraftChanged: (v) => track(1, edited: v),
                onCreated: () => back(saved: true),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
