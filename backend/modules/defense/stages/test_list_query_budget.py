"""The stage list loads its per-stage facts in bulk, without changing the payload."""
from datetime import date, time
from unittest.mock import patch

from django.db import connection
from django.test.utils import CaptureQueriesContext
from rest_framework.test import APITestCase

from academic_period_management import tests_capstone_transition as fixtures
from defense.scheduler.models import DefenseSchedule
from defense.stages.grading_config import get_or_create_stage_grading_config
from defense.stages.models import DefenseStage
from student_teams.models import TeamStageProgress


class StageListFactsTests(APITestCase):
    setUp = fixtures.CapstoneTransitionTests.setUp
    make_team = fixtures.CapstoneTransitionTests.make_team
    enroll = fixtures.CapstoneTransitionTests.enroll
    assess = fixtures.CapstoneTransitionTests.assess

    def get(self, params=None):
        return self.client.get('/api/defense/stages/', params or {'scope': 'active'})

    def legacy(self, params=None):
        # No facts in the serializer context: every stage answers on its own.
        with patch('defense.stages.facts.StageFacts', lambda stages, semester=None: None):
            return self.get(params)

    def assert_same_as_legacy(self, params=None):
        actual, expected = self.get(params), self.legacy(params)
        self.assertEqual(actual.status_code, 200)
        self.assertEqual(actual.data, expected.data)
        return actual

    def test_payload_matches_per_stage_reads_through_every_lock_state(self):
        third = DefenseStage.objects.create(label='Final review', display_order=3)
        fourth = DefenseStage.objects.create(label='Closing review', display_order=4)
        states = [
            ('fresh', lambda: None),
            ('configured', lambda: get_or_create_stage_grading_config(self.first, self.intake)),
            ('officially complete', lambda: self._complete(self.second)),
            ('ready progress', lambda: TeamStageProgress.objects.create(
                team=self.team, semester=self.intake, defense_stage=third, status='ready')),
            ('schedule', lambda: DefenseSchedule.objects.create(
                team=self.team, semester=self.intake, defense_stage=fourth,
                scheduled_date=date(2026, 9, 1), start_time=time(9, 0), slot_duration=60, room='R1')),
            ('published grade', lambda: self.assess(self.team, self.first)),
            ('pending legacy grade', lambda: self._legacy_grade(third)),
        ]
        for name, change in states:
            change()
            for params in (None, {'scope': 'history'}, {'semester_id': str(self.normal.pk)}):
                with self.subTest(state=name, params=params):
                    self.assert_same_as_legacy(params)
        with CaptureQueriesContext(connection) as bulk:
            self.get()
        with CaptureQueriesContext(connection) as per_stage:
            self.legacy()
        self.assertLess(len(bulk), len(per_stage))  # the comparison really exercises two paths
        stages = {s['label']: s for s in self.get().data['stages']}
        self.assertTrue(stages['Product review']['is_locked'])
        self.assertTrue(stages['Closing review']['structure_locked'])
        self.assertFalse(stages['Closing review']['can_delete'])

    def _complete(self, stage):
        config = get_or_create_stage_grading_config(stage, self.intake)
        config.is_officially_complete = True
        config.save()

    def _legacy_grade(self, stage):
        from grading.grades.models import TeamGrade
        grade = TeamGrade(team=self.team, semester=self.intake, defense_stage=None, scope='capstone',
            stage_label=stage.label, verdict='approved', status='pending')
        grade.save(clean=False)

    def test_query_count_does_not_grow_with_the_number_of_stages(self):
        self.get()
        with CaptureQueriesContext(connection) as before:
            self.get()
        for index in range(6):
            DefenseStage.objects.create(label=f'Extra {index}', display_order=10 + index)
        with CaptureQueriesContext(connection) as after:
            self.get()
        # Evidence lookups are per kind, not per stage (it used to be ~21 queries
        # per stage). What still grows is one submission-history check per stage
        # and serialization, plus the phase-group lifecycle lookup per stage.
        self.assertLessEqual(len(after) - len(before), 6 * 3)
