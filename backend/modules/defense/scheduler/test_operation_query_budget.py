"""Board operations stay cheap as a term grows, and previews take no locks.

Previews used to hold every Semester row lock (shared with roster, team and
user-management writes) while running ~15 queries per defense.
"""
from datetime import time

from django.contrib.auth import get_user_model
from django.db import connection
from django.test.utils import CaptureQueriesContext
from rest_framework.test import APITestCase

from student_teams.models import StudentTeam, TeamMembership
from . import tests as fixtures
from .models import DefenseSchedule, SchedulePanelist


class OperationQueryBudgetTests(APITestCase):
    _complete_prior_stages = fixtures.DefenseSchedulerApiTests._complete_prior_stages
    setUp = fixtures.DefenseSchedulerApiTests.setUp

    def add_defenses(self, count):
        rows = []
        for _ in range(count):
            n = DefenseSchedule.objects.count()
            leader = get_user_model().objects.create_user(username=f'budget-{n}', password='x', role='student')
            team = StudentTeam.objects.create(name=f'Budget {n}', project_title='P', level=StudentTeam.LEVEL_3_CAPSTONE,
                year_level='3rd Year', semester=self.semester, leader=leader)
            TeamMembership.objects.create(team=team, student=leader, is_leader=True, order=0)
            schedule = DefenseSchedule.objects.create(scope='capstone', semester=self.semester, team=team,
                defense_stage=self.stage, rubric=self.rubric, scheduled_date='2026-05-15',
                start_time=time(7 + n // 2, 30 * (n % 2)), slot_duration=30, room=f'Room {n}',
                status='scheduled', created_by=self.admin)
            SchedulePanelist.objects.create(schedule=schedule, panelist=self.panelist, order=0, is_chair=True)
            rows.append(schedule)
        return rows

    def stage_operation(self, action, changes):
        rows = list(DefenseSchedule.objects.filter(defense_stage=self.stage, semester=self.semester).order_by('pk'))
        return self.client.post('/api/defense/board/operations/', {
            'action': action, 'target': 'stage', 'anchor_id': rows[0].pk, 'reason': 'Venue moved',
            'expected_revisions': {str(r.pk): r.revision for r in rows}, 'changes': changes}, format='json')

    def queries(self, request):
        with CaptureQueriesContext(connection) as ctx:
            response = request()
        self.assertEqual(response.status_code, 200, getattr(response, 'data', response))
        return ctx.captured_queries

    def growth_per_defense(self, request, added=6):
        self.add_defenses(2)
        before = len(self.queries(request))
        self.add_defenses(added)
        return (len(self.queries(request)) - before) / added

    def test_preview_takes_no_row_locks(self):
        self.add_defenses(3)
        for action, changes in (('preview_update', {'room': 'Hall A'}), ('preview_delete', None)):
            sql = [q['sql'] for q in self.queries(lambda: self.stage_operation(action, changes or {}))]
            self.assertFalse([s for s in sql if 'FOR UPDATE' in s], action)

    def test_commit_still_locks_and_revalidates(self):
        self.add_defenses(2)
        sql = [q['sql'] for q in self.queries(lambda: self.stage_operation('update', {'room': 'Hall A'}))]
        self.assertTrue(any('FOR UPDATE' in s and 'semester' in s for s in sql))

    def test_preview_update_cost_does_not_grow_per_defense(self):
        growth = self.growth_per_defense(lambda: self.stage_operation('preview_update', {'room': 'Hall A'}))
        self.assertLessEqual(growth, 1, f'{growth:.1f} queries per added defense')

    def test_management_context_cost_stays_small_per_defense(self):
        growth = self.growth_per_defense(lambda: self.client.get('/api/defense/board/operations/?management=1'))
        # Only the continuing-assignment lookup remains per defense.
        self.assertLessEqual(growth, 3, f'{growth:.1f} queries per added defense')

    def test_operation_options_omit_scheduler_team_eligibility(self):
        data = self.client.get('/api/defense/board/operations/').data
        self.assertNotIn('teams', data)
        for key in ('panelists', 'external_evaluators', 'faculty', 'allowed_scopes', 'active_semester'):
            self.assertIn(key, data)
