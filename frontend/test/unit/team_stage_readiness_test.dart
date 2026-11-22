import 'package:flutter_test/flutter_test.dart';
import 'package:defensys/screens/web/admin/defense_scheduler/models/schedule_import_models.dart';

void main() {
  test(
    're-demo scheduling uses server eligibility without a new endorsement',
    () {
      const stage = 'Project Proposal';
      final team = <String, dynamic>{
        'level': '4th Year Capstone',
        'eligible_stages': <String>[],
        'scheduled_stages': [stage],
        'stage_progress': {stage: 're_demo_required'},
        'shared_readiness': {
          stage: {'complete': false},
        },
        're_demo_stages': {
          stage: {'state': 'required', 'can_schedule': true},
        },
      };
      expect(isTeamReadyToSchedule(team, stage), isTrue);
      expect(isTeamStageReady(team, stage), isFalse);
      expect(getTeamStageStatus(team, stage), 're_demo_required');
      for (final state in ['scheduled', 'verified', 'required']) {
        team['re_demo_stages'] = {
          stage: {'state': state, 'can_schedule': false},
        };
        expect(isTeamReadyToSchedule(team, stage), isFalse);
      }
      team.remove('re_demo_stages');
      expect(isTeamReadyToSchedule(team, stage), isFalse);
      expect(isTeamReadyToSchedule(team, 'Final Defense'), isFalse);
    },
  );

  test(
    'PIT scheduling requires endorsement for every required pre-defense file',
    () {
      const event = 'System Concept Pitching';
      final team = <String, dynamic>{
        'level': '1st Year PIT',
        'year_level': '1st Year',
        'ready_for_stage': null,
      };
      final defenseFilesOnly = <String, dynamic>{
        'year_level': '1st Year',
        'deliverables': [
          {
            'deliverable_type': 'pre',
            'required': true,
            'requirement_timing': 'defense',
          },
          {
            'deliverable_type': 'pre',
            'required': false,
            'requirement_timing': 'scheduling',
          },
        ],
      };
      expect(pitEventRequiresEndorsement(defenseFilesOnly), isTrue);
      expect(isPitTeamReadyToSchedule(team, event, defenseFilesOnly), isFalse);

      final schedulingFile = <String, dynamic>{
        'year_level': '1st Year',
        'deliverables': [
          {
            'deliverable_type': 'pre',
            'required': true,
            'requirement_timing': 'scheduling',
          },
        ],
      };
      expect(pitEventRequiresEndorsement(schedulingFile), isTrue);
      expect(isPitTeamReadyToSchedule(team, event, schedulingFile), isFalse);
      team['ready_for_stage'] = event;
      expect(isPitTeamReadyToSchedule(team, event, schedulingFile), isTrue);
      team['scheduled_stages'] = [event];
      expect(isPitTeamReadyToSchedule(team, event, defenseFilesOnly), isFalse);
    },
  );

  group('Team Stage Readiness & Completion Lifecycle Tests', () {
    for (final status in [
      'awaiting_verdict',
      'grading_incomplete',
      'awaiting_completion',
      'revisions_pending',
      'failed',
      'project_rejected',
      'assessed',
      'archived',
    ]) {
      test('$status overrides historical endorsement and scheduled flags', () {
        final team = {
          'level': '4th Year Capstone',
          'ready_for_stage': 'Project Proposal',
          'scheduled_stages': ['Project Proposal'],
          'eligible_stages': <String>[],
          'stage_progress': {'Project Proposal': status},
        };
        expect(getTeamStageStatus(team, 'Project Proposal'), status);
        expect(isTeamStageReady(team, 'Project Proposal'), isFalse);
        expect(isTeamStageCompleted(team, 'Project Proposal'), isFalse);
      });
    }

    test('backend eligibility overrides stale ready progress', () {
      final team = {
        'level': '4th Year Capstone',
        'ready_for_stage': 'Project Proposal',
        'eligible_stages': <String>[],
        'stage_progress': {'Project Proposal': 'ready'},
      };
      expect(getTeamStageStatus(team, 'Project Proposal'), 'pending');
      expect(isTeamStageReady(team, 'Project Proposal'), isFalse);
    });

    test(
      'active schedule remains unavailable while waiting for its verdict',
      () {
        final team = {
          'level': '4th Year Capstone',
          'scheduled_stages': ['Project Proposal'],
          'stage_progress': {'Project Proposal': 'awaiting_verdict'},
          'eligible_stages': <String>[],
        };
        expect(
          getTeamStageStatus(team, 'Project Proposal'),
          'awaiting_verdict',
        );
        expect(isTeamStageScheduled(team, 'Project Proposal'), isTrue);
        expect(isTeamStageReady(team, 'Project Proposal'), isFalse);
      },
    );

    test(
      're-defense keeps its outcome and uses explicit scheduling eligibility',
      () {
        final team = <String, dynamic>{
          'level': '4th Year Capstone',
          'ready_for_stage': 'Project Proposal',
          'stage_progress': {'Project Proposal': 'for_redefense'},
          'eligible_stages': <String>[],
        };
        expect(
          getTeamStageStatus(team, 'Project Proposal'),
          'redefense_required',
        );
        expect(isTeamStageReady(team, 'Project Proposal'), isFalse);
        team['eligible_stages'] = ['Project Proposal'];
        expect(isTeamStageReady(team, 'Project Proposal'), isTrue);
        expect(isTeamStageCompleted(team, 'Project Proposal'), isFalse);
      },
    );

    test('completed defense does not imply readiness for the next stage', () {
      final team = {
        'level': '4th Year Capstone',
        'stage_progress': {'Concept Proposal': 'completed'},
        'eligible_stages': <String>[],
      };
      expect(isTeamStageCompleted(team, 'Concept Proposal'), isTrue);
      expect(isTeamStageReady(team, 'Project Proposal'), isFalse);
    });

    test(
      'completed_stages correctly returns completed and overrides ready_for_stage',
      () {
        final team = {
          'id': 1,
          'name': 'Team SkyLedger',
          'ready_for_stage': 'Project Proposal',
          'completed_stages': ['Concept Proposal', 'Project Proposal'],
          'scheduled_stages': <String>[],
          'stage_progress': {
            'Concept Proposal': 'completed',
            'Project Proposal': 'completed',
          },
        };

        expect(getTeamStageStatus(team, 'Concept Proposal'), 'completed');
        expect(isTeamStageCompleted(team, 'Concept Proposal'), isTrue);
        expect(isTeamStageReady(team, 'Concept Proposal'), isFalse);

        expect(getTeamStageStatus(team, 'Project Proposal'), 'completed');
        expect(isTeamStageCompleted(team, 'Project Proposal'), isTrue);
        expect(isTeamStageReady(team, 'Project Proposal'), isFalse);
      },
    );

    test('ready_for_stage returns ready when not completed or scheduled', () {
      final team = {
        'id': 2,
        'name': 'Team Alpha',
        'ready_for_stage': 'Project Proposal',
        'completed_stages': ['Concept Proposal'],
        'scheduled_stages': <String>[],
        'stage_progress': {
          'Concept Proposal': 'completed',
          'Project Proposal': 'ready',
        },
      };

      expect(getTeamStageStatus(team, 'Concept Proposal'), 'completed');
      expect(isTeamStageCompleted(team, 'Concept Proposal'), isTrue);

      expect(getTeamStageStatus(team, 'Project Proposal'), 'ready');
      expect(isTeamStageReady(team, 'Project Proposal'), isTrue);
      expect(isTeamStageCompleted(team, 'Project Proposal'), isFalse);
    });

    test('scheduled_stages returns scheduled status', () {
      final team = {
        'id': 3,
        'name': 'Team Beta',
        'ready_for_stage': '',
        'completed_stages': ['Concept Proposal'],
        'scheduled_stages': ['Project Proposal'],
        'stage_progress': {
          'Concept Proposal': 'completed',
          'Project Proposal': 'scheduled',
        },
      };

      expect(getTeamStageStatus(team, 'Project Proposal'), 'scheduled');
      expect(isTeamStageScheduled(team, 'Project Proposal'), isTrue);
      expect(isTeamStageReady(team, 'Project Proposal'), isFalse);
      expect(isTeamStageCompleted(team, 'Project Proposal'), isFalse);
    });

    test('pending status when milestone is not yet ready or completed', () {
      final team = {
        'id': 4,
        'name': 'Team Gamma',
        'ready_for_stage': null,
        'completed_stages': <String>[],
        'scheduled_stages': <String>[],
        'stage_progress': <String, dynamic>{},
      };

      expect(getTeamStageStatus(team, 'Concept Proposal'), 'pending');
      expect(isTeamStageReady(team, 'Concept Proposal'), isFalse);
      expect(isTeamStageCompleted(team, 'Concept Proposal'), isFalse);
      expect(isTeamStageScheduled(team, 'Concept Proposal'), isFalse);
    });
  });
}
