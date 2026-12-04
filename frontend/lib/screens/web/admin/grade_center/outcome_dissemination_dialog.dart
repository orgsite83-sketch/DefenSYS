import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../services/grading/outcome_dissemination_provider.dart';
import '../../../../theme/defensys_tokens.dart';
import '../../../../widgets/branding/status_badge.dart';
import '../../../../widgets/shadcn/defensys_shadcn_scope.dart';
import 'grade_table_values.dart';

Future<bool?> showOutcomeDisseminationDialog(
  BuildContext context, {
  required Map<String, String> filters,
  List<int>? gradeIds,
  GradeRow? statusCell,
  bool history = false,
}) => showDialog<bool>(
  context: context,
  barrierDismissible: false,
  builder: (_) => OutcomeDisseminationDialog(
    filters: filters,
    gradeIds: gradeIds,
    statusCell: statusCell,
    history: history,
  ),
);

class OutcomeDisseminationDialog extends ConsumerStatefulWidget {
  const OutcomeDisseminationDialog({
    super.key,
    required this.filters,
    this.gradeIds,
    this.statusCell,
    this.history = false,
  });
  final Map<String, String> filters;
  final List<int>? gradeIds;
  final GradeRow? statusCell;
  final bool history;

  @override
  ConsumerState<OutcomeDisseminationDialog> createState() =>
      _OutcomeDisseminationDialogState();
}

class _OutcomeDisseminationDialogState
    extends ConsumerState<OutcomeDisseminationDialog> {
  GradeRow? _review;
  List<GradeRow> _history = [];
  String? _error;
  bool _busy = true, _changed = false;
  String _batchId = newOutcomeBatchId();
  final _reason = TextEditingController();

  /// Grade ids the admin chose from the reviewed list; defaults to all.
  Set<int> _picked = {};

  /// Token signed for a narrowed selection, reused on retry so the batch id
  /// stays idempotent. Cleared whenever the selection changes.
  String? _subsetToken;

  List<int> get _reviewedIds => gradeMaps(
    _review?['entries'],
  ).map((entry) => gradeNumber(entry['grade_id'])!.toInt()).toList();

  bool get _allPicked => _reviewedIds.every(_picked.contains);

  /// Review list view state: rows with details open, search text, and
  /// whether the not-included teams are listed.
  final Set<int> _expanded = {};
  final _search = TextEditingController();
  bool _showExcluded = false;

  void _pick(Iterable<int> ids, bool picked) => setState(() {
    picked ? _picked.addAll(ids) : _picked.removeAll(ids);
    _subsetToken = null;
    _batchId = newOutcomeBatchId();
    _error = null;
  });

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _reason.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final api = ref.read(outcomeDisseminationApiProvider);
      if (widget.history) {
        final data = await api.history(widget.filters);
        if (mounted) setState(() => _history = gradeMaps(data['batches']));
      } else if (widget.statusCell != null &&
          gradeMap(widget.statusCell!['dissemination'])['status'] ==
              'released') {
        final data = await api.history(widget.filters);
        final releaseId = gradeMap(
          widget.statusCell!['dissemination'],
        )['release_id'];
        if (mounted) {
          setState(
            () => _history = gradeMaps(data['batches'])
                .where(
                  (batch) => gradeMaps(
                    batch['entries'],
                  ).any((entry) => entry['release_id'] == releaseId),
                )
                .toList(),
          );
        }
      } else if (widget.statusCell == null) {
        final data = await api.preview(widget.filters, widget.gradeIds);
        if (mounted) {
          setState(() {
            _review = data;
            _picked = _reviewedIds.toSet();
            _subsetToken = null;
          });
        }
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error.toString().replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Signs a review for only the picked teams, refusing if any outcome changed
  /// since the admin reviewed it.
  Future<String> _tokenForPicked() async {
    if (_allPicked) return '${_review!['review_token']}';
    if (_subsetToken != null) return _subsetToken!;
    final reviewed = {
      for (final entry in gradeMaps(_review!['entries']))
        gradeNumber(entry['grade_id'])!.toInt(): entry['fingerprint'],
    };
    final ids = _reviewedIds.where(_picked.contains).toList();
    final narrowed = await ref
        .read(outcomeDisseminationApiProvider)
        .preview(widget.filters, ids);
    final current = gradeMaps(narrowed['entries']);
    if (current.length != ids.length ||
        current.any(
          (entry) =>
              reviewed[gradeNumber(entry['grade_id'])?.toInt()] !=
              entry['fingerprint'],
        )) {
      throw Exception(
        'An outcome changed since this review. Review the outcomes again.',
      );
    }
    return _subsetToken = '${narrowed['review_token']}';
  }

  Future<void> _confirm() async {
    if (_busy || _review == null || _picked.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final token = await _tokenForPicked();
      await ref.read(outcomeDisseminationApiProvider).confirm(token, _batchId);
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error.toString().replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _hold(bool held) async {
    final entries = gradeMaps(_review?['entries']);
    final entry =
        widget.statusCell ?? (entries.length == 1 ? entries.first : null);
    if (entry == null) return;
    final metadata = gradeMap(entry['metadata'] ?? entry['dissemination']);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(outcomeDisseminationApiProvider)
          .hold(
            gradeNumber(entry['grade_id'])!.toInt(),
            metadata,
            held,
            _reason.text.trim(),
          );
      _changed = true;
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error.toString().replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _verdict(dynamic value) => switch (value) {
    'approved' => 'Approved',
    'approved_with_revisions' => 'Approved with revisions',
    'for_redefense' => 'For re-defense',
    'failed' => 'Failed',
    'project_rejected' => 'Project rejected',
    _ => 'Pending',
  };

  Widget _snapshot(GradeRow data) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: ShadAccordion<String>(
      children: [
        ShadAccordionItem<String>(
          value: '${data['team_id']}-${data['schedule_id']}',
          title: Text(
            '${data['team_name']} · Attempt ${data['attempt'] ?? 1} · ${_verdict(data['verdict'])}',
            style: const TextStyle(fontFamily: DefensysTokens.fontFamilyInter),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if ('${data['approved_title'] ?? ''}'.isNotEmpty) ...[
                Text('${data['approved_title']}'),
                const SizedBox(height: 8),
              ],
              const Text(
                'Panel feedback',
                style: TextStyle(
                  fontFamily: DefensysTokens.fontFamilyInter,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${data['verdict_remarks'] ?? ''}'.isEmpty
                    ? 'No panel feedback recorded.'
                    : '${data['verdict_remarks']}',
              ),
              if (data['revision_deadline'] != null) ...[
                const SizedBox(height: 8),
                Text('Deadline: ${data['revision_deadline']}'),
              ],
            ],
          ),
        ),
      ],
    ),
  );

  TextStyle _style(
    BuildContext context, {
    double size = 13,
    FontWeight weight = FontWeight.w400,
    bool muted = false,
  }) => TextStyle(
    fontFamily: DefensysTokens.fontFamilyInter,
    fontSize: size,
    fontWeight: weight,
    height: 1.35,
    color: muted
        ? DefensysTokens.textSecondaryOf(context)
        : DefensysTokens.textPrimaryOf(context),
  );

  Widget _verdictBadge(dynamic verdict, {String? label}) {
    label ??= _verdict(verdict);
    return switch (verdict) {
      'approved' => StatusBadge.success(label: label),
      'approved_with_revisions' => StatusBadge.info(label: label),
      'for_redefense' => StatusBadge.warning(label: label),
      'failed' || 'project_rejected' => StatusBadge.danger(label: label),
      _ => StatusBadge.inactive(label: label),
    };
  }

  List<Widget> _progress(BuildContext context) => [
    if (_busy)
      const Padding(
        padding: EdgeInsets.all(18),
        child: Center(child: CircularProgressIndicator()),
      ),
    if (_error != null) ...[
      Text(
        _error!,
        style: TextStyle(color: DefensysTokens.maroonTextOf(context)),
      ),
      const SizedBox(height: 12),
      if (!_busy)
        ShadButton.outline(
          onPressed: _load,
          child: Text(_review == null ? 'Retry review' : 'Review again'),
        ),
      const SizedBox(height: 12),
    ],
  ];

  Widget _metric(BuildContext context, String value, String label) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        value,
        style: _style(
          context,
          size: 22,
          weight: FontWeight.w600,
        ).copyWith(height: 1.1),
      ),
      const SizedBox(height: 4),
      Text(label, style: _style(context, size: 12, muted: true)),
    ],
  );

  /// Verdict tally of the ticked teams, so a re-defense or failure being sent
  /// is visible without reading every row.
  Widget _tally(List<GradeRow> picked) {
    final counts = <String, int>{};
    for (final entry in picked) {
      final verdict = '${gradeMap(entry['snapshot'])['verdict'] ?? ''}';
      counts[verdict] = (counts[verdict] ?? 0) + 1;
    }
    const order = [
      'approved',
      'approved_with_revisions',
      'for_redefense',
      'failed',
      'project_rejected',
    ];
    final keys = counts.keys.toList()
      ..sort((a, b) {
        final ia = order.indexOf(a), ib = order.indexOf(b);
        return (ia < 0 ? 99 : ia).compareTo(ib < 0 ? 99 : ib);
      });
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final key in keys)
          _verdictBadge(key, label: '${counts[key]} ${_verdict(key)}'),
      ],
    );
  }

  Widget _teamRow(
    BuildContext context,
    GradeRow entry, {
    required bool selectable,
    required bool last,
  }) {
    final data = gradeMap(entry['snapshot']);
    final id = gradeNumber(entry['grade_id'])!.toInt();
    final picked = !selectable || _picked.contains(id);
    final open = !selectable || _expanded.contains(id);
    final project = '${data['approved_title'] ?? ''}';
    final attempt = gradeNumber(data['attempt'])?.toInt() ?? 1;
    final students = entry['recipient_ids'] is List
        ? (entry['recipient_ids'] as List).length
        : null;
    final remarks = '${data['verdict_remarks'] ?? ''}';
    final meta = [
      if (students != null)
        '$students ${students == 1 ? 'student' : 'students'}',
      if (attempt > 1) 'Attempt $attempt',
    ].join(' · ');
    final badge = _verdictBadge(data['verdict']);
    final details = Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: DefensysTokens.backgroundOf(context),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Panel feedback',
            style: _style(
              context,
              size: 12,
              weight: FontWeight.w600,
              muted: true,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            remarks.isEmpty ? 'No panel feedback recorded.' : remarks,
            style: _style(context, muted: remarks.isEmpty),
          ),
          if (data['revision_deadline'] != null) ...[
            const SizedBox(height: 8),
            Text(
              'Revision deadline: ${data['revision_deadline']}',
              style: _style(context, size: 12, weight: FontWeight.w500),
            ),
          ],
        ],
      ),
    );
    return Container(
      decoration: BoxDecoration(
        border: last
            ? null
            : Border(
                bottom: BorderSide(color: DefensysTokens.borderOf(context)),
              ),
      ),
      child: MouseRegion(
        cursor: selectable && !_busy
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: selectable && !_busy ? () => _pick([id], !picked) : null,
          child: Padding(
            padding: EdgeInsets.fromLTRB(14, 12, selectable ? 6 : 14, 12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Wide rows keep the verdict in its own column for scanning.
                final wide = constraints.maxWidth >= 460;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (selectable) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Semantics(
                          label: 'Include ${data['team_name']}',
                          child: ShadCheckbox(
                            value: picked,
                            enabled: !_busy,
                            onChanged: (value) => _pick([id], value),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: AnimatedOpacity(
                        opacity: picked ? 1 : .5,
                        duration: const Duration(milliseconds: 120),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: '${data['team_name']}',
                                    style: _style(
                                      context,
                                      size: 14,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                  if (meta.isNotEmpty)
                                    TextSpan(
                                      text: '   $meta',
                                      style: _style(
                                        context,
                                        size: 12,
                                        muted: true,
                                      ),
                                    ),
                                ],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (project.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                project,
                                maxLines: open ? null : 1,
                                overflow: open ? null : TextOverflow.ellipsis,
                                style: _style(context, size: 12, muted: true),
                              ),
                            ],
                            if (!wide) ...[const SizedBox(height: 8), badge],
                            if (open) details,
                          ],
                        ),
                      ),
                    ),
                    if (wide) ...[
                      const SizedBox(width: 12),
                      AnimatedOpacity(
                        opacity: picked ? 1 : .5,
                        duration: const Duration(milliseconds: 120),
                        child: badge,
                      ),
                    ],
                    if (selectable)
                      Tooltip(
                        message: open ? 'Hide details' : 'Show details',
                        child: ShadButton.ghost(
                          width: 30,
                          height: 24,
                          padding: EdgeInsets.zero,
                          onPressed: () => setState(
                            () =>
                                open ? _expanded.remove(id) : _expanded.add(id),
                          ),
                          child: Icon(
                            open
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: 18,
                            color: DefensysTokens.textSecondaryOf(context),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _reviewBody(
    BuildContext context,
    List<GradeRow> entries,
    List<GradeRow> picked,
    dynamic pickedStudents,
  ) {
    final selectable = entries.length > 1;
    final border = DefensysTokens.borderOf(context);
    final muted = DefensysTokens.textSecondaryOf(context);
    final query = _search.text.trim().toLowerCase();
    final visible = query.isEmpty
        ? entries
        : entries.where((entry) {
            final data = gradeMap(entry['snapshot']);
            return '${data['team_name']} ${data['approved_title'] ?? ''}'
                .toLowerCase()
                .contains(query);
          }).toList();
    final excluded = gradeMaps(_review!['excluded']);
    final excludedCount =
        gradeNumber(_review!['excluded_count'])?.toInt() ?? excluded.length;
    final byReason = <String, List<String>>{};
    for (final entry in excluded) {
      final reason = '${entry['reason'] ?? ''}'.isNotEmpty
          ? '${entry['reason']}'
          : '${entry['label'] ?? 'Not ready'}';
      byReason.putIfAbsent(reason, () => []).add('${entry['team_name']}');
    }

    final summary = Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: DefensysTokens.backgroundOf(context),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Wrap(
        spacing: 28,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.end,
        children: [
          _metric(
            context,
            selectable
                ? '${picked.length} of ${entries.length}'
                : '${entries.length}',
            entries.length == 1 ? 'Team' : 'Teams',
          ),
          _metric(
            context,
            '${selectable ? pickedStudents : _review!['student_count']}',
            'Students notified',
          ),
          if (selectable && picked.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: _tally(picked),
            ),
        ],
      ),
    );

    final listHeader = Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: DefensysTokens.backgroundOf(context),
        border: Border(bottom: BorderSide(color: border)),
      ),
      child: Row(
        children: [
          Semantics(
            label: 'Select all ready teams',
            child: ShadCheckbox(
              value: _allPicked,
              enabled: !_busy,
              onChanged: (all) => _pick(_reviewedIds, all),
            ),
          ),
          const SizedBox(width: 12),
          Text('Select all', style: _style(context, weight: FontWeight.w500)),
          const Spacer(),
          Text(
            '${picked.length} selected',
            style: _style(context, size: 12, muted: true),
          ),
        ],
      ),
    );

    final list = Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        border: Border.all(color: border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (selectable) listHeader,
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'No teams match “${_search.text.trim()}”.',
                style: _style(context, muted: true),
              ),
            ),
          for (var index = 0; index < visible.length; index++)
            _teamRow(
              context,
              visible[index],
              selectable: selectable,
              last: index == visible.length - 1,
            ),
        ],
      ),
    );

    final notIncluded = excludedCount == 0
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 16),
              Semantics(
                button: excluded.isNotEmpty,
                expanded: _showExcluded,
                child: MouseRegion(
                  cursor: excluded.isEmpty
                      ? MouseCursor.defer
                      : SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: excluded.isEmpty
                        ? null
                        : () => setState(() => _showExcluded = !_showExcluded),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(
                            excluded.isEmpty
                                ? Icons.info_outline_rounded
                                : _showExcluded
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: 16,
                            color: muted,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text:
                                      '$excludedCount ${excludedCount == 1 ? 'team' : 'teams'} not included',
                                  style: _style(
                                    context,
                                    size: 12,
                                    weight: FontWeight.w600,
                                    muted: true,
                                  ),
                                ),
                                TextSpan(
                                  text:
                                      ' · They stay private until a later release.',
                                  style: _style(context, size: 12, muted: true),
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
              if (_showExcluded)
                Padding(
                  padding: const EdgeInsets.only(left: 24, top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final reason in byReason.entries)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                reason.key,
                                style: _style(context, size: 12, muted: true),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                reason.value.join(', '),
                                style: _style(
                                  context,
                                  size: 12,
                                  weight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          );

    final search = entries.length > 6
        ? Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: ShadInput(
              controller: _search,
              placeholder: const Text('Search teams'),
              leading: Icon(Icons.search_rounded, size: 16, color: muted),
              onChanged: (_) => setState(() {}),
            ),
          )
        : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        summary,
        const SizedBox(height: 16),
        ?search,
        // Only the team list scrolls; counts and the release note stay put.
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [list, ?notIncluded],
            ),
          ),
        ),
        if (entries.length == 1) ...[
          const SizedBox(height: 16),
          ShadInput(
            controller: _reason,
            placeholder: const Text('Hold reason (optional, admin only)'),
            maxLength: 1000,
          ),
        ],
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(Icons.lock_outline_rounded, size: 14, color: muted),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Releases each team’s outcome, approved concept and panel feedback. Numeric grades stay private.',
                style: _style(context, size: 12, muted: true),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = gradeMaps(_review?['entries']);
    final picked = entries
        .where(
          (entry) => _picked.contains(gradeNumber(entry['grade_id'])?.toInt()),
        )
        .toList();
    final pickedStudents = picked.every((e) => e['recipient_ids'] is List)
        ? picked
              .expand((entry) => entry['recipient_ids'] as List)
              .toSet()
              .length
        : _review?['student_count'];
    final noun = picked.length == 1 ? 'outcome' : 'outcomes';
    final status = gradeMap(widget.statusCell?['dissemination']);
    final title = widget.history
        ? 'Dissemination history'
        : widget.statusCell != null
        ? '${status['label'] ?? 'Outcome status'}'
        : _review == null
        ? 'Review dissemination'
        : 'Disseminate ${picked.length} $noun?';
    return PopScope(
      canPop: !_busy,
      child: DefensysShadcnScope(
        child: ShadDialog(
          constraints: const BoxConstraints(maxWidth: 640),
          actionsAxis:
              MediaQuery.sizeOf(context).width < 900 ||
                  MediaQuery.textScalerOf(context).scale(1) > 1.2
              ? Axis.vertical
              : Axis.horizontal,
          title: Text(title),
          description: Text(
            [
              '${gradeMap(_review?['context'])['assessment_label'] ?? widget.filters['stage_label'] ?? 'Selected assessment'}',
              if (_review != null)
                _review!['selection_mode'] == 'selected'
                    ? 'Selected team'
                    : 'Ready teams matching your filters, all pages',
            ].join(' · '),
          ),
          actions: [
            ShadButton.outline(
              enabled: !_busy,
              onPressed: _busy ? null : () => Navigator.pop(context, _changed),
              child: const Text('Close'),
            ),
            if (status['status'] == 'held')
              ShadButton(
                backgroundColor: DefensysTokens.maroonOf(context),
                foregroundColor: Colors.white,
                enabled: !_busy,
                onPressed: _busy ? null : () => _hold(false),
                child: const Text('Remove hold'),
              ),
            if (_review != null && entries.length == 1)
              ShadButton.outline(
                enabled: !_busy,
                onPressed: _busy ? null : () => _hold(true),
                child: const Text('Place on hold'),
              ),
            if (_review != null)
              ShadButton(
                backgroundColor: DefensysTokens.maroonOf(context),
                foregroundColor: Colors.white,
                enabled: !_busy && picked.isNotEmpty,
                onPressed: _busy || picked.isEmpty ? null : _confirm,
                child: Text(
                  _busy ? 'Please wait…' : 'Disseminate ${picked.length} $noun',
                ),
              ),
          ],
          child: SizedBox(
            width: 580,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .62,
              ),
              child: _review != null
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ..._progress(context),
                        Flexible(
                          child: _reviewBody(
                            context,
                            entries,
                            picked,
                            pickedStudents,
                          ),
                        ),
                      ],
                    )
                  : SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ..._progress(context),
                          if (widget.statusCell != null) ...[
                            Text(
                              '${status['reason'] ?? status['label'] ?? ''}',
                            ),
                            const SizedBox(height: 8),
                            if (status['status'] == 'held')
                              const Text(
                                'Removing the hold does not release this outcome.',
                              ),
                          ],
                          if (widget.history && !_busy && _history.isEmpty)
                            const Text(
                              'No outcomes have been disseminated for this assessment.',
                            ),
                          ..._history.map(
                            (batch) => Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const SizedBox(height: 12),
                                Text(
                                  '${batch['actor_name']} · ${batch['released_at']}',
                                ),
                                Text(
                                  '${batch['team_count']} team outcomes · ${batch['student_count']} students',
                                ),
                                ...gradeMaps(batch['entries']).map(
                                  (entry) =>
                                      _snapshot(gradeMap(entry['snapshot'])),
                                ),
                              ],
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
}
