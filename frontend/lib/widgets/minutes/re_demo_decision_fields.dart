import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../../theme/defensys_tokens.dart';

/// Structured decisions live alongside the ordinary panelist minutes notes.
class ReDemoDecisionFields extends StatelessWidget {
  const ReDemoDecisionFields({
    super.key,
    required this.contextData,
    required this.value,
    required this.enabled,
    required this.onChanged,
    required this.status,
  });
  final Map<String, dynamic> contextData, value;
  final bool enabled;
  final String? status;
  final ValueChanged<Map<String, dynamic>> onChanged;

  void _change(Map<String, String> results) => onChanged({
    ...value,
    'results': [
      for (final row in results.entries)
        {'requirement_id': row.key, 'status': row.value},
    ],
  });

  @override
  Widget build(BuildContext context) {
    final results = <String, String>{
      for (final row in (value['results'] as List? ?? []).whereType<Map>())
        '${row['requirement_id']}': '${row['status']}',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Re-demo outcome',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Text(
          status == 'completed'
              ? 'The finalized minutes record the panel’s decisions.'
              : 'Record the panel’s decision for each demonstration.',
          style: TextStyle(color: DefensysTokens.textSecondaryOf(context)),
        ),
        const SizedBox(height: 16),
        for (final requirement
            in (contextData['requirements'] as List? ?? []).whereType<Map>())
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${requirement['text']}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                if (enabled)
                  ShadSelect<String>(
                    key: ValueKey(
                      '${requirement['id']}-${results['${requirement['id']}']}',
                    ),
                    initialValue: results['${requirement['id']}'],
                    placeholder: const Text('Record panel decision'),
                    options: const [
                      ShadOption(value: 'satisfied', child: Text('Satisfied')),
                      ShadOption(
                        value: 'needs_work',
                        child: Text('Needs further demonstration'),
                      ),
                    ],
                    selectedOptionBuilder: (_, value) => Text(
                      value == 'satisfied'
                          ? 'Satisfied'
                          : 'Needs further demonstration',
                    ),
                    onChanged: (value) {
                      if (value != null) {
                        results['${requirement['id']}'] = value;
                        _change(results);
                      }
                    },
                  )
                else
                  Text(switch (results['${requirement['id']}']) {
                    'satisfied' => 'Satisfied',
                    'needs_work' => 'Needs further demonstration',
                    _ => 'Awaiting recorded panel decision',
                  }),
              ],
            ),
          ),
        if (status != 'draft' &&
            (value['remarks']?.toString().trim().isNotEmpty ?? false)) ...[
          const Text(
            'Panel remarks',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(value['remarks'].toString()),
        ],
      ],
    );
  }
}
