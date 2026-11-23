import 'dart:convert';
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:go_router/go_router.dart';

import '../../config/api_config.dart';
import '../../services/authenticated_client.dart';
import '../../services/app/data_refresh_provider.dart';
import '../../services/auth_provider.dart';
import '../../navigation/admin_route_paths.dart';
import '../../theme/defensys_tokens.dart';
import '../../utils/operation_request_id.dart';
import '../minutes/minutes_pdf_dialog.dart';
import '../../screens/web/faculty/documenter/minutes_form_screen.dart';
import '../shadcn/defensys_shadcn_scope.dart';

String reDemoProgressLabel(Map progress) => switch (progress['state']) {
  'verified' => 'Demonstrations verified',
  'scheduled' =>
    'Re-demo scheduled · ${progress['outstanding_count']} outstanding',
  _ =>
    'Another re-demo required · ${progress['outstanding_count']} outstanding',
};

void openReDemoScheduling(BuildContext context, {int? stageId}) => context.go(
  Uri(
    path: AdminRoutes.defenseScheduler,
    queryParameters: {
      'scope': 'capstone',
      if (stageId != null) 'stage': '$stageId',
    },
  ).toString(),
);

Future<void> showReDemoSessionDialog(
  BuildContext context, {
  required int appointmentId,
}) => showDialog<void>(
  context: context,
  builder: (dialogContext) => DefensysShadcnScope(
    child: Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960, maxHeight: 760),
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: ShadButton.ghost(
                onPressed: () => Navigator.maybePop(dialogContext),
                child: const Text('Close'),
              ),
            ),
            Expanded(child: ReDemoSession(appointmentId: appointmentId)),
          ],
        ),
      ),
    ),
  ),
);

/// The verification content of an assigned session, with no grading requests.
class ReDemoSession extends ConsumerStatefulWidget {
  const ReDemoSession({
    super.key,
    required this.appointmentId,
    this.onVerified,
    this.draft,
    this.onBusyChanged,
  });
  final int appointmentId;
  final Future<void> Function()? onVerified;
  final Map<String, dynamic>? draft;
  final ValueChanged<bool>? onBusyChanged;

  @override
  ConsumerState<ReDemoSession> createState() => _ReDemoSessionState();
}

class _ReDemoSessionState extends ConsumerState<ReDemoSession> {
  Map<String, dynamic>? _item;
  final _results = <String, String>{};
  final _remarks = TextEditingController();
  String? _error;
  bool _loading = true, _busy = false;
  String _requestId = newOperationRequestId();
  String get _base =>
      '${ApiConfig.baseUrl}/defense/re-demos/${widget.appointmentId}';
  String get _draftKey =>
      'redemo-results:${ref.read(authProvider).user?['id']}:${widget.appointmentId}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _remarks.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final response = await ref
          .read(authenticatedHttpClientProvider)
          .get(Uri.parse('$_base/'))
          .timeout(const Duration(seconds: 30));
      final body = jsonDecode(response.body) as Map;
      if (response.statusCode != 200) {
        throw Exception(body['detail'] ?? 'Unable to load demonstrations.');
      }
      if (!mounted) return;
      final item = Map<String, dynamic>.from(body['appointment'] as Map);
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(_draftKey);
      Map? draft = widget.draft;
      if (draft == null && stored != null) {
        try {
          draft = jsonDecode(stored) as Map;
        } catch (_) {
          /* Ignore an invalid local draft. */
        }
      }
      if (!mounted) return;
      final restore =
          item['can_verify'] == true &&
          draft?['review_token'] == item['review_token'];
      setState(() {
        _item = item;
        _results.clear();
        for (final row in (item['results'] as List? ?? []).whereType<Map>()) {
          _results['${row['requirement_id']}'] = '${row['status']}';
        }
        if (restore && draft?['results'] is Map) {
          _results.addAll(Map<String, String>.from(draft!['results'] as Map));
        }
        _remarks.text = restore
            ? '${draft?['remarks'] ?? ''}'
            : '${item['remarks'] ?? ''}';
        _requestId = restore && draft?['request_id'] is String
            ? draft!['request_id'] as String
            : newOperationRequestId();
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _remember() {
    final draft = {
      'review_token': _item?['review_token'],
      'request_id': _requestId,
      'results': Map<String, String>.from(_results),
      'remarks': _remarks.text,
    };
    widget.draft?.addAll(draft);
    final key = _draftKey;
    unawaited(
      SharedPreferences.getInstance().then(
        (prefs) => prefs.setString(key, jsonEncode(draft)),
      ),
    );
  }

  Future<void> _confirm() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    widget.onBusyChanged?.call(true);
    try {
      final response = await ref
          .read(authenticatedHttpClientProvider)
          .post(
            Uri.parse('$_base/verify/'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'request_id': _requestId,
              'review_token': _item!['review_token'],
              'results': [
                for (final row
                    in (_item!['requirements'] as List).whereType<Map>())
                  {
                    'requirement_id': row['id'],
                    'status': _results['${row['id']}'],
                  },
              ],
              'remarks': _remarks.text.trim(),
            }),
          )
          .timeout(const Duration(seconds: 30));
      final body = jsonDecode(response.body) as Map;
      if (response.statusCode != 200) {
        throw Exception(body['detail'] ?? 'Unable to confirm verification.');
      }
      widget.draft?.clear();
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_draftKey);
      if (!mounted) return;
      ref.read(dataRefreshProvider.notifier).markChanged(const [
        DataArea.dashboard,
        DataArea.scheduler,
        DataArea.defenseBoard,
        DataArea.teams,
        DataArea.grades,
        DataArea.deliverables,
        DataArea.audit,
        DataArea.documenter,
      ]);
      setState(
        () => _item = Map<String, dynamic>.from(body['appointment'] as Map),
      );
      await widget.onVerified?.call();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      widget.onBusyChanged?.call(false);
      if (mounted) setState(() => _busy = false);
    }
  }

  String _recordedTime(dynamic value) {
    final parsed = DateTime.tryParse('$value');
    return parsed == null
        ? ''
        : ' · ${DateFormat('MMM d, yyyy h:mm a').format(parsed.toUtc().add(const Duration(hours: 8)))}';
  }

  @override
  Widget build(BuildContext context) => DefensysShadcnScope(
    maroonActions: true,
    child: Builder(
      builder: (context) {
        if (_loading) return const Center(child: CircularProgressIndicator());
        final item = _item;
        if (item == null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_error ?? 'Unable to load demonstrations.'),
                  const SizedBox(height: 12),
                  ShadButton.outline(
                    onPressed: _load,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          );
        }
        if (item['can_review_re_demo_minutes'] == true) {
          return MinutesFormScreen(
            key: ValueKey('re-demo-minutes-${widget.appointmentId}'),
            scheduleId: widget.appointmentId,
            isReDemo: true,
            embedded: true,
            onBack: () => Navigator.of(context).pop(),
          );
        }
        final canVerify = item['can_verify'] == true;
        final requirements = (item['requirements'] as List? ?? [])
            .whereType<Map>()
            .toList();
        final complete =
            requirements.isNotEmpty &&
            requirements.every(
              (r) => const [
                'satisfied',
                'needs_work',
              ].contains(_results['${r['id']}']),
            );
        final needsRemarks = _results.containsValue('needs_work');
        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ShadCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Re-demo',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${item['team_name']}',
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${item['stage_label']} · ${item['scheduled_date']} · ${item['start_time'].toString().split(':').take(2).join(':')} · ${item['room']}',
                        ),
                        const SizedBox(height: 8),
                        Text('Panel chair: ${item['chair_name']}'),
                        if (item['documenter_name']?.toString().isNotEmpty ==
                            true)
                          Text('Documenter: ${item['documenter_name']}'),
                        if (item['recorded_by_name']?.toString().isNotEmpty ==
                            true)
                          Text(
                            'Recorded by ${item['recorded_by_name']}${_recordedTime(item['recorded_at'])}',
                          ),
                        if (item['status'] == 'done') ...[
                          const SizedBox(height: 12),
                          Text(
                            item['verification_result'] == 'verified'
                                ? 'Demonstrations verified'
                                : 'Further corrections required',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ],
                        if (item['progress'] is Map) ...[
                          const SizedBox(height: 12),
                          Text(
                            reDemoProgressLabel(item['progress'] as Map),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ],
                        if (item['can_view_minutes'] == true) ...[
                          const SizedBox(height: 12),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: ShadButton.outline(
                              onPressed: () => MinutesPdfDialog.show(
                                context,
                                scheduleId: (item['source_schedule_id'] as num)
                                    .toInt(),
                                finalized: item['minutes_finalized'] == true,
                                teamName: '${item['team_name']}',
                              ),
                              child: const Text('View original minutes'),
                            ),
                          ),
                        ],
                        if (item['minutes_status'] == 'completed' &&
                            item['can_view_re_demo_minutes'] == true) ...[
                          const SizedBox(height: 12),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: ShadButton.outline(
                              onPressed: () => MinutesPdfDialog.show(
                                context,
                                scheduleId: widget.appointmentId,
                                isReDemo: true,
                                finalized: true,
                                teamName: '${item['team_name']}',
                              ),
                              child: const Text('View signed re-demo minutes'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Required demonstrations',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${_results.length}/${requirements.length} checked · ${_results.values.where((v) => v == 'satisfied').length} satisfied',
                    style: DefensysTokens.caption.copyWith(
                      color: DefensysTokens.textSecondaryOf(context),
                    ),
                  ),
                  for (final requirement in requirements)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: ShadCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              '${requirement['text']}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 12),
                            if (canVerify)
                              ShadSelect<String>(
                                key: ValueKey(
                                  'demonstration-${requirement['id']}',
                                ),
                                initialValue: _results['${requirement['id']}'],
                                placeholder: const Text('Not checked'),
                                enabled: !_busy,
                                options: const [
                                  ShadOption(
                                    value: 'not_checked',
                                    child: Text('Not checked'),
                                  ),
                                  ShadOption(
                                    value: 'satisfied',
                                    child: Text('Satisfied'),
                                  ),
                                  ShadOption(
                                    value: 'needs_work',
                                    child: Text('Needs work'),
                                  ),
                                ],
                                selectedOptionBuilder: (_, value) =>
                                    Text(switch (value) {
                                      'satisfied' => 'Satisfied',
                                      'needs_work' => 'Needs work',
                                      _ => 'Not checked',
                                    }),
                                onChanged: (value) => setState(() {
                                  if (value == null || value == 'not_checked') {
                                    _results.remove('${requirement['id']}');
                                  } else {
                                    _results['${requirement['id']}'] = value;
                                  }
                                  _remember();
                                }),
                              )
                            else
                              Text(switch (_results['${requirement['id']}']) {
                                'satisfied' => 'Satisfied',
                                'needs_work' => 'Needs work',
                                _ =>
                                  item['documenter_id'] != null
                                      ? 'Awaiting recorded panel results'
                                      : 'Awaiting chair verification',
                              }),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 20),
                  Text(
                    needsRemarks && canVerify
                        ? 'Remarks (required)'
                        : 'Remarks',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  if (canVerify)
                    ShadInput(
                      controller: _remarks,
                      enabled: !_busy,
                      maxLines: 4,
                      maxLength: 5000,
                      onChanged: (_) => setState(_remember),
                    )
                  else
                    Text(
                      _remarks.text.isEmpty
                          ? 'No remarks recorded.'
                          : _remarks.text,
                    ),
                  if (!canVerify && item['status'] != 'done') ...[
                    const SizedBox(height: 16),
                    Text(
                      item['documenter_id'] != null
                          ? 'The documenter records the panel’s announced results. Outstanding items require another re-demo.'
                          : 'The assigned re-demo chair confirms the panel’s verification.',
                    ),
                  ],
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          color: DefensysTokens.dangerText,
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (canVerify)
                        ShadButton(
                          enabled:
                              !_busy &&
                              complete &&
                              (!needsRemarks ||
                                  _remarks.text.trim().isNotEmpty),
                          onPressed: _confirm,
                          child: Flexible(
                            child: Text(
                              _busy ? 'Saving…' : 'Confirm verification',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ShadButton.outline(
                        enabled: !_busy,
                        onPressed: _load,
                        child: const Text('Refresh record'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
