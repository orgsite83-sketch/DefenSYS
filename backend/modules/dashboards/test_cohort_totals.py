"""Cohort totals remain independent of roster search and table filters."""
from django.contrib.auth import get_user_model
from rest_framework.test import APITestCase

from academic_period_management.models import SchoolYear, Semester
from student_teams.models import StudentTeam, TeamMembership
from user_management.academic_records.models import StudentAcademicRecord


class CohortTotalsTests(APITestCase):
    @classmethod
    def setUpTestData(cls):
        User = get_user_model()
        cls.lead = User.objects.create_user(
            username='cohort-totals-lead', role='faculty',
            is_pit_lead=True, pit_lead_year='3rd Year',
        )
        year = SchoolYear.objects.create(label='2026-2027')
        cls.active = Semester.objects.create(
            school_year=year, label=Semester.FIRST, is_active=True,
        )
        cls.history = Semester.objects.create(
            school_year=SchoolYear.objects.create(label='2025-2026'),
            label=Semester.FIRST,
        )
        cls.students = []
        for index, name in enumerate(('Gabriel', 'Valerie', 'Christopher')):
            student = User.objects.create_user(
                username=f'cohort-totals-{index}', role='student', first_name=name,
            )
            cls.students.append(student)
            StudentAcademicRecord.objects.create(
                student=student, semester=cls.active, year_level='3rd Year',
            )
        team = StudentTeam.objects.create(
            name='Cohort Totals Team', leader=cls.students[0],
            semester=cls.active, level=StudentTeam.LEVEL_3_PIT, year_level='3rd Year',
        )
        TeamMembership.objects.create(team=team, student=cls.students[0], is_leader=True)
        for student in cls.students[:2]:
            StudentAcademicRecord.objects.create(
                student=student, semester=cls.history, year_level='3rd Year',
            )
        # Neither another year nor an inactive account belongs in these totals.
        for username, year_level, is_active in (
            ('cohort-other-year', '2nd Year', True),
            ('cohort-inactive', '3rd Year', False),
        ):
            student = User.objects.create_user(
                username=username, role='student', first_name='Gabriel', is_active=is_active,
            )
            StudentAcademicRecord.objects.create(
                student=student, semester=cls.active, year_level=year_level,
            )

    def setUp(self):
        self.client.force_authenticate(self.lead)

    def test_search_status_and_empty_results_preserve_active_cohort_totals(self):
        expected_counts = {'all': 3, 'on_team': 1, 'unassigned': 2}
        for query, expected_names in (
            ({}, {'Gabriel', 'Valerie', 'Christopher'}),
            ({'search': 'ga'}, {'Gabriel'}),
            ({'search': 'no-match'}, set()),
            ({'team_status': 'on_team'}, {'Gabriel'}),
            ({'team_status': 'unassigned'}, {'Valerie', 'Christopher'}),
            ({'search': 'ga', 'team_status': 'unassigned'}, set()),
            ({'search': ''}, {'Gabriel', 'Valerie', 'Christopher'}),
        ):
            with self.subTest(query=query):
                response = self.client.get('/api/dashboards/pit-lead/cohort/', query)
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.data['counts'], expected_counts)
                self.assertEqual({row['name'] for row in response.data['students']}, expected_names)

    def test_historical_totals_stay_with_selected_roster(self):
        for search, expected_rows in (('', 2), ('ga', 1), ('no-match', 0)):
            with self.subTest(search=search):
                response = self.client.get(
                    '/api/dashboards/pit-lead/cohort/', {'scope': 'history', 'search': search},
                )
                self.assertEqual(response.status_code, 200)
                self.assertEqual(len(response.data['students']), expected_rows)
                self.assertEqual(response.data['counts'], {'all': 2, 'on_team': 0, 'unassigned': 2})
                self.assertEqual(response.data['history_counts'], response.data['counts'])

    def test_lead_tasks_offer_event_setup_and_direct_team_formation(self):
        from defense.scheduler.models import PitEventGradingConfig

        response = self.client.get('/api/dashboards/faculty/')
        self.assertEqual(response.status_code, 200)
        tasks = {item['id']: item for item in response.data['pit_lead_overview']['action_items']}
        self.assertEqual(tasks['missing_pit_events']['target_section'], 'pit_events')
        self.assertEqual(tasks['unassigned_students']['target_section'], 'student_teams')
        self.assertIn('3rd Year', tasks['unassigned_students']['description'])
        # Another year and a historical event cannot resolve this year's task.
        PitEventGradingConfig.objects.create(
            semester=self.active, year_level='2nd Year', event_name='Other year',
        )
        PitEventGradingConfig.objects.create(
            semester=self.history, year_level='3rd Year', event_name='History',
        )
        response = self.client.get('/api/dashboards/faculty/')
        self.assertIn('missing_pit_events', {
            item['id'] for item in response.data['pit_lead_overview']['action_items']
        })
        PitEventGradingConfig.objects.create(
            semester=self.active, year_level='3rd Year', event_name='Current year',
        )
        response = self.client.get('/api/dashboards/faculty/')
        self.assertNotIn('missing_pit_events', {
            item['id'] for item in response.data['pit_lead_overview']['action_items']
        })

    def test_audit_mode_does_not_offer_active_roster_or_event_setup(self):
        self.active.is_active = False
        self.active.save(update_fields=['is_active'])
        Semester.objects.create(
            school_year=self.active.school_year, label=Semester.SECOND, is_active=True,
            capstone_program_phase=Semester.PHASE_CAPSTONE_1,
        )
        response = self.client.get('/api/dashboards/faculty/')
        self.assertEqual(response.status_code, 200)
        ids = {item['id'] for item in response.data['pit_lead_overview']['action_items']}
        self.assertTrue(ids.isdisjoint({
            'missing_pit_events', 'unassigned_students', 'unassigned_instructors',
        }))

    def test_lead_overview_projects_only_assigned_year_and_active_term(self):
        from defense.scheduler.models import PitEventGradingConfig
        from authentication_access_control.models import SystemAuditLog

        for term, year, name in (
            (self.active, '3rd Year', 'Current third year'),
            (self.active, '2nd Year', 'Other year'),
            (self.history, '3rd Year', 'Historical event'),
        ):
            PitEventGradingConfig.objects.create(semester=term, year_level=year, event_name=name)
        for year in ('3rd Year', '2nd Year'):
            SystemAuditLog.objects.create(
                actor=self.lead, category='teams', action='team.update',
                target_type='StudentTeam', target_id='1',
                new_values={'scope': 'pit', 'year_level': year},
            )
        response = self.client.get('/api/dashboards/faculty/')
        self.assertEqual(response.status_code, 200)
        overview = response.data['pit_lead_overview']
        cards = {row['section']: row for row in overview['workflow']}
        self.assertEqual(cards['userManagement']['value'], 3)
        self.assertEqual(cards['defenseStages']['value'], 1)
        self.assertEqual(cards['studentTeams']['value'], 1)
        self.assertEqual(cards['defenseBoardSchedules']['value'], 0)
        self.assertEqual(overview['totals']['pit']['ready'], 0)
        self.assertEqual([row['label'] for row in overview['team_pipeline']['stage_distribution']], ['Current third year'])
        self.assertEqual(len(overview['recent_activity']), 1)
