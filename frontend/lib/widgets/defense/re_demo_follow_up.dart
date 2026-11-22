import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../../config/api_config.dart';
import '../../services/authenticated_client.dart';
import '../../services/app/data_refresh_provider.dart';
import '../../theme/defensys_tokens.dart';
import 're_demo_session.dart';
import '../shadcn/defensys_shadcn_scope.dart';

Future<void> showReDemoFollowUpDialog(
  BuildContext context, {
  required int scheduleId,
}) => showDialog<void>(
  context: context,
  builder: (dialogContext) => DefensysShadcnScope(
    child: Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: ShadButton.ghost(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ReDemoFollowUp(scheduleId: scheduleId),
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);

/// Follow-up records sit beside the original outcome without editing its minutes.
class ReDemoFollowUp extends ConsumerStatefulWidget {
  const ReDemoFollowUp({super.key, required this.scheduleId});
  final int scheduleId;
  @override
  ConsumerState<ReDemoFollowUp> createState() => _ReDemoFollowUpState();
}

class _ReDemoFollowUpState extends ConsumerState<ReDemoFollowUp> {
  final _rows = <Map<String, dynamic>>[];
  Map? _progress;
  String? _error;
  bool _loading = true;
  int _total = 0, _generation = 0;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ReDemoFollowUp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scheduleId != widget.scheduleId) _load();
  }

  Future<void> _load({bool more = false}) async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final uri = Uri.parse('${ApiConfig.baseUrl}/defense/re-demos/').replace(
        queryParameters: {
          'source_schedule_id': '${widget.scheduleId}',
          'offset': '${more ? _rows.length : 0}',
          'limit': '50',
        },
      );
      final response = await ref
          .read(authenticatedHttpClientProvider)
          .get(uri)
          .timeout(const Duration(seconds: 30));
      final body = jsonDecode(response.body) as Map;
      if (response.statusCode != 200) {
        throw Exception(body['detail'] ?? 'Unable to load re-demo history.');
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        if (!more) _rows.clear();
        _rows.addAll(
          (body['appointments'] as List? ?? []).whereType<Map>().map(
            (row) => Map<String, dynamic>.from(row),
          ),
        );
        _progress = body['progress'] as Map?;
        _total = (body['total'] as num?)?.toInt() ?? _rows.length;
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = '$error');
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(dataRefreshProvider, (before, after) {
      if (before?[DataArea.documenter] != after[DataArea.documenter]) _load();
    });
    return DefensysShadcnScope(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          const Text(
            'Re-demo follow-up',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          if (_progress != null) Text(reDemoProgressLabel(_progress!)),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null) ...[
            Text(_error!),
            ShadButton.outline(
              onPressed: () => _load(),
              child: const Text('Retry follow-up'),
            ),
          ],
          for (var i = 0; i < _rows.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Re-demo ${i + 1} · ${_rows[i]['scheduled_date']} · ${_rows[i]['start_time'].toString().split(':').take(2).join(':')}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    _rows[i]['status'] == 'done'
                        ? _rows[i]['verification_result'] == 'verified'
                              ? 'Demonstrations verified'
                              : 'Another re-demo required'
                        : _rows[i]['status'] == 'cancelled'
                        ? 'Cancelled'
                        : 'Scheduled',
                  ),
                  if (_rows[i]['remarks']?.toString().isNotEmpty == true)
                    Text(
                      '${_rows[i]['remarks']}',
                      style: TextStyle(
                        color: DefensysTokens.textSecondaryOf(context),
                      ),
                    ),
                  ShadButton.outline(
                    onPressed: () async {
                      await showReDemoSessionDialog(
                        context,
                        appointmentId: (_rows[i]['id'] as num).toInt(),
                      );
                      if (mounted) await _load();
                    },
                    child: const Text('View re-demo'),
                  ),
                ],
              ),
            ),
          if (!_loading && _rows.length < _total)
            ShadButton.outline(
              onPressed: () => _load(more: true),
              child: const Text('More re-demo records'),
            ),
        ],
      ),
    );
  }
}
