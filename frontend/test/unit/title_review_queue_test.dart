import 'package:defensys/screens/web/shared/team_deliverables/deliverables_view_types.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'title queue honors stage, review permissions and shared selection without requiring files',
    () {
      Map<String, dynamic> concept(
        String key,
        String state, {
        bool canAccept = true,
      }) => {
        'key': key,
        'title': 'Proposed title $key',
        'title_review': {'state': state, 'can_accept': canAccept},
      };
      final stage = {
        'stage_label': 'Concept Selection',
        'concept_workflow': {
          'enabled': true,
          'concepts': [
            concept('c1', 'accepted'),
            concept('c2', 'submitted'),
            concept('c3', 'draft'),
            concept('c4', 'changes_requested'),
            concept('c5', 'submitted', canAccept: false),
          ],
        },
      };
      final team = <String, dynamic>{
        'id': 7,
        'stages': [stage],
      };
      expect(pendingTeamTitleReviews([team], stageLabel: 'Concept Selection'), [
        (teamId: 7, stageLabel: 'Concept Selection', conceptKey: 'c2'),
      ]);
      expect(
        pendingTeamTitleReviews([team], stageLabel: 'Final Defense'),
        isEmpty,
      );
      final workflow = stage['concept_workflow'] as Map;
      workflow['section_selected_key'] = 'c1';
      expect(
        pendingTeamTitleReviews([team], stageLabel: 'Concept Selection'),
        isEmpty,
      );
      workflow['section_selected_key'] = 'c2';
      expect(
        pendingTeamTitleReviews([team], stageLabel: 'Concept Selection'),
        hasLength(1),
      );
      workflow['enabled'] = false;
      expect(
        pendingTeamTitleReviews([team], stageLabel: 'Concept Selection'),
        isEmpty,
      );
    },
  );
}
