"""The Student Teams list reads per-team facts in bulk without changing its payload."""
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.db import connection
from django.test.utils import CaptureQueriesContext
from rest_framework.test import APITestCase

from academic_period_management import tests_capstone_transition as fixtures
from grading.grades.models import TeamGrade
from student_teams.models import (StudentCapstoneParticipation, StudentCapstonePlacement,
                                  TeamMembership)

LIST_PARAMS = {'level': 'Capstone', 'scope': 'active', 'roster_view': 'current'}


class TeamListBulkReadTests(APITestCase):
    setUp_transition = fixtures.CapstoneTransitionTests.setUp
    make_team = fixtures.CapstoneTransitionTests.make_team
    enroll = fixtures.CapstoneTransitionTests.enroll
    assess = fixtures.CapstoneTransitionTests.assess

    def setUp(self):
        self.setUp_transition()
        self.adviser = get_user_model().objects.create_user(
            username='list-adviser', role='faculty', is_adviser=True)
        self.team.adviser = self.adviser
        self.team.save(update_fields=['adviser'])

    def get(self):
        return self.client.get('/api/teams/', LIST_PARAMS)

    def legacy(self):
        # Every bulk path off: no list prefetches, no batched member participation,
        # and every adviser workload team gets the full project_outcome evaluation.
        with patch('student_teams.capstone_lifecycle.lifecycle_prefetches', lambda: ()), \
                patch('student_teams.participation.member_participations', lambda ids: None), \
                patch('student_teams.adviser_assignments._may_be_closed', lambda team, published: True):
            return self.get()

    def assert_same_as_legacy(self):
        actual, expected = self.get(), self.legacy()
        self.assertEqual(actual.status_code, 200, actual.data)
        self.assertEqual(expected.status_code, 200, expected.data)
        self.assertEqual(actual.data, expected.data)
        return actual

    def add_member(self, team, name, *, placed=True, number=1):
        student = get_user_model().objects.create_user(username=f'member-{name}', role='student')
        TeamMembership.objects.create(team=team, student=student)
        if placed:
            participation = StudentCapstoneParticipation.objects.create(
                student=student, intake_semester=self.intake, number=number)
            StudentCapstonePlacement.objects.create(participation=participation, team=team)
        return student

    def adviser_capacity(self, response):
        adviser = next(a for a in response.data['advisers'] if a['id'] == self.adviser.pk)
        return adviser['capacity']

    def test_payload_matches_per_team_reads_through_grade_states(self):
        failing = self.make_team('Birch')
        failing.adviser = self.adviser
        failing.save(update_fields=['adviser'])
        self.add_member(self.team, 'placed')
        self.add_member(self.team, 'unplaced', placed=False)
        states = [
            ('fresh', lambda: None),
            ('first stage passed', lambda: self.assess(self.team, self.first)),
            ('pending grade', lambda: self.assess(failing, self.first, status='pending', verdict='')),
            ('all stages passed', lambda: self.assess(self.team, self.second)),
            ('failed verdict', lambda: self.assess(failing, self.second, verdict=TeamGrade.VERDICT_FAILED)),
        ]
        for name, change in states:
            change()
            with self.subTest(state=name):
                self.assert_same_as_legacy()
        response = self.get()
        teams = {team['name']: team for team in response.data['teams']}
        members = {m['username']: m['capstone_participation'] for m in teams['Cedar']['members']}
        self.assertEqual(members['member-placed']['number'], 1)
        self.assertEqual(members['member-unplaced']['state'], 'needs_review')
        self.assertEqual(self.adviser_capacity(response)['adviser_id'], self.adviser.pk)

    def test_query_count_does_not_grow_per_team(self):
        self.get()
        with CaptureQueriesContext(connection) as before:
            self.get()
        second = get_user_model().objects.create_user(
            username='list-adviser-2', role='faculty', is_adviser=True)
        for index in range(5):
            team = self.make_team(f'Extra {index}')
            team.adviser = self.adviser if index < 2 else second  # stay within the limit of 4
            team.save(update_fields=['adviser'])
            self.add_member(team, f'extra-{index}')
            self.assess(team, self.first)
        with CaptureQueriesContext(connection) as after:
            response = self.get()
        self.assertEqual(response.status_code, 200)
        with CaptureQueriesContext(connection) as per_team:
            self.legacy()
        self.assertLess(len(after), len(per_team))  # the comparison exercises two paths
        # About 19 reads per added team remain, all stage-context and continuation
        # lookups (stage_context, team_display/approved_source). The per-team
        # project_outcome for adviser capacity (~17 each), member participation,
        # and lifecycle history reads are gone; the legacy path is ~34 per team.
        self.assertLessEqual(len(after) - len(before), 5 * 20)
