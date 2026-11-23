import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../config/api_config.dart';
import '../../../../services/authenticated_client.dart';
import '../../../../services/authz_errors.dart';
import '../../../../theme/defensys_tokens.dart';
import '../../../../widgets/minutes/minutes_pdf_dialog.dart';
import '../panelist_models.dart';

class ReDemoReviewCard extends ConsumerStatefulWidget {
  const ReDemoReviewCard({
    super.key,
    required this.team,
    required this.onReviewed,
    this.onNextTeam,
    this.onReturnToAssignments,
  });

  final TeamData team;
  final ValueChanged<String> onReviewed;
  final VoidCallback? onNextTeam;
  final VoidCallback? onReturnToAssignments;

  @override
  ConsumerState<ReDemoReviewCard> createState() => _ReDemoReviewCardState();
}

class _ReDemoReviewCardState extends ConsumerState<ReDemoReviewCard> {
  final _comment = TextEditingController();
  Map<String, dynamic>? _appointment;
  String? _error;
  bool _busy = false;
  String get _endpoint =>
      '${ApiConfig.baseUrl}/defense/re-demos/${widget.team.reDemoId}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final response = await ref
          .read(authenticatedHttpClientProvider)
          .get(Uri.parse('$_endpoint/'))
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (response.statusCode != 200) {
        setState(
          () => _error = friendlyHttpErrorMessage(
            response.statusCode,
            response.body,
          ),
        );
        return;
      }
      final appointment = Map<String, dynamic>.from(
        jsonDecode(response.body)['appointment'] as Map,
      );
      setState(() {
        _appointment = appointment;
        _comment.text = appointment['my_comment']?.toString() ?? '';
        final draft = widget.team.reDemoDraft;
        if (appointment['can_comment'] == true &&
            draft['comment_token'] == appointment['review_token']) {
          _comment.text = draft['comment_text']?.toString() ?? _comment.text;
        }
      });
      final reviewedAt = appointment['reviewed_at'] as String?;
      if (reviewedAt != null && !widget.team.reDemoReviewed) {
        widget.onReviewed(reviewedAt);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not load this re-demo. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _finishReview() async {
    final appointment = _appointment;
    if (_busy || appointment?['can_finish_review'] != true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final response = await ref
          .read(authenticatedHttpClientProvider)
          .post(
            Uri.parse('$_endpoint/review/'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              if (appointment?['can_comment'] == true) 'comment': _comment.text,
              'review_token': appointment?['review_token'],
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (response.statusCode != 200) {
        setState(
          () => _error = friendlyHttpErrorMessage(
            response.statusCode,
            response.body,
          ),
        );
        return;
      }
      final reviewed = Map<String, dynamic>.from(
        jsonDecode(response.body)['appointment'] as Map,
      );
      final reviewedAt = reviewed['reviewed_at'] as String?;
      if (reviewedAt == null) {
        throw const FormatException('Missing review status.');
      }
      setState(() {
        _appointment = reviewed;
        _comment.text = _appointment?['my_comment']?.toString() ?? '';
        widget.team.reDemoDraft.remove('comment_token');
        widget.team.reDemoDraft.remove('comment_text');
      });
      widget.onReviewed(reviewedAt);
      if (widget.onNextTeam == null) widget.onReturnToAssignments?.call();
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not finish your review. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final appointment = _appointment;
    final canComment = appointment?['can_comment'] == true;
    final reviewed = appointment?['reviewed_at'] != null;
    final requirements = (appointment?['requirements'] as List? ?? [])
        .whereType<Map>();
    final canViewOriginal = appointment?['can_view_minutes'] == true;
    final canViewSignedOriginal =
        appointment?['can_view_original_signed_minutes'] == true;
    return ShadCard(
      width: double.infinity,
      backgroundColor: DefensysTokens.surfaceOf(context),
      radius: BorderRadius.circular(16),
      border: ShadBorder.all(
        color: DefensysTokens.borderOf(context),
        radius: BorderRadius.circular(16),
      ),
      shadows: const [],
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (appointment == null) ...[
            if (_busy)
              const Center(child: CircularProgressIndicator())
            else
              ShadButton.outline(onPressed: _load, child: const Text('Retry')),
          ] else ...[
            if (requirements.isNotEmpty) ...[
              Text(
                'Required demonstrations',
                style: DefensysTokens.sectionTitle,
              ),
              const SizedBox(height: 8),
              for (final item in requirements)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(item['text'].toString()),
                ),
              const SizedBox(height: 10),
            ],
            if (canViewOriginal || canViewSignedOriginal)
              Align(
                alignment: Alignment.centerLeft,
                child: ShadButton.outline(
                  onPressed: () => MinutesPdfDialog.show(
                    context,
                    scheduleId: (appointment['source_schedule_id'] as num)
                        .toInt(),
                    originalReDemoId: canViewOriginal
                        ? null
                        : widget.team.reDemoId,
                    finalized:
                        canViewSignedOriginal ||
                        appointment['minutes_finalized'] == true,
                    teamName: widget.team.name,
                  ),
                  child: const Text('View original minutes'),
                ),
              )
            else
              const Text('Original minutes are unavailable.'),
            const Divider(height: 28),
            Text('Your comment (optional)', style: DefensysTokens.sectionTitle),
            const SizedBox(height: 6),
            Text(
              'The documenter records the outcome in the re-demo minutes.',
              style: DefensysTokens.caption.copyWith(
                color: DefensysTokens.textSecondaryOf(context),
              ),
            ),
            const SizedBox(height: 12),
            if (canComment)
              ShadInput(
                controller: _comment,
                enabled: !_busy,
                minLines: 3,
                maxLines: 6,
                maxLength: 5000,
                placeholder: const Text('Add your observations'),
                onChanged: (value) => setState(() {
                  widget.team.reDemoDraft['comment_token'] =
                      appointment['review_token'];
                  widget.team.reDemoDraft['comment_text'] = value;
                }),
              )
            else if (_comment.text.isNotEmpty)
              Text(_comment.text)
            else
              Text(reviewed ? 'No comment added.' : 'Comments are closed.'),
            if (reviewed) ...[
              const SizedBox(height: 16),
              const Text(
                'Reviewed',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
            if (appointment['can_finish_review'] == true ||
                (reviewed &&
                    (widget.onNextTeam != null ||
                        widget.onReturnToAssignments != null))) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: ShadButton(
                  enabled: !_busy,
                  onPressed: reviewed
                      ? widget.onNextTeam ?? widget.onReturnToAssignments
                      : _finishReview,
                  child: Text(
                    reviewed
                        ? (widget.onNextTeam != null
                              ? 'Next team'
                              : 'Back to assignments')
                        : (_busy ? 'Finishing…' : 'Finish review'),
                  ),
                ),
              ),
            ],
          ],
          if (_error != null) ...[
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            if (appointment != null)
              Align(
                alignment: Alignment.centerLeft,
                child: ShadButton.ghost(
                  enabled: !_busy,
                  onPressed: _load,
                  child: const Text('Reload review'),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
