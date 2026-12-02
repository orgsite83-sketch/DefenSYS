from django.contrib.auth import get_user_model
from rest_framework.test import APITestCase

from academic_period_management.models import SchoolYear, Semester
from defense.scheduler.models import DefenseSchedule, SchedulePanelist
from defense.stages.models import DefenseStage
from student_teams.models import StudentTeam, TeamMembership


User = get_user_model()


class DefenseBoardApiTests(APITestCase):
    def setUp(self):
        from defense.testing import seed_stage_fixtures
        seed_stage_fixtures()
        self.admin = User.objects.create_user(
            username='admin-user',
            password='pass12345',
            role='admin',
            is_staff=True,
        )
        self.pit_lead = User.objects.create_user(
            username='pit-lead',
            password='pass12345',
            role='faculty',
            is_pit_lead=True,
            pit_lead_year='2nd Year',
        )
        self.panelist = User.objects.create_user(
            username='panel-1',
            password='pass12345',
            role='faculty',
            first_name='Grace',
            last_name='Hopper',
            is_panelist=True,
        )
        self.student = User.objects.create_user(
            username='2024-0001',
            password='pass12345',
            role='student',
        )
        self.pit_student = User.objects.create_user(
            username='2025-0001',
            password='pass12345',
            role='student',
        )
        self.school_year = SchoolYear.objects.create(label='2026-2027')
        self.semester = Semester.objects.create(
            school_year=self.school_year,
            label=Semester.SECOND,
            is_active=True,
        )
        self.first_semester = Semester.objects.create(
            school_year=self.school_year,
            label=Semester.FIRST,
        )
        self.stage = DefenseStage.objects.get(label='Project Proposal')
        self.capstone_team = StudentTeam.objects.create(
            name='Team VaultSync',
            project_title='Cloud File Sync',
            level=StudentTeam.LEVEL_3_CAPSTONE,
            year_level='3rd Year',
            semester=self.semester,
            leader=self.student,
            ready_for_stage=self.stage.label,
        )
        TeamMembership.objects.create(team=self.capstone_team, student=self.student, is_leader=True)
        self.pit_team = StudentTeam.objects.create(
            name='Team Circuit',
            project_title='Circuit Trainer',
            level=StudentTeam.LEVEL_2_PIT,
            year_level='2nd Year',
            semester=self.first_semester,
            leader=self.pit_student,
        )
        TeamMembership.objects.create(team=self.pit_team, student=self.pit_student, is_leader=True)
        self.capstone_schedule = DefenseSchedule.objects.create(
            scope=DefenseSchedule.SCOPE_CAPSTONE,
            semester=self.semester,
            team=self.capstone_team,
            defense_stage=self.stage,
            scheduled_date='2099-05-15',
            start_time='08:00',
            slot_duration=60,
            room='Room 301',
            status=DefenseSchedule.STATUS_SCHEDULED,
            created_by=self.admin,
        )
        self.pit_schedule = DefenseSchedule.objects.create(
            scope=DefenseSchedule.SCOPE_PIT,
            semester=self.first_semester,
            team=self.pit_team,
            event_name='PIT Expo',
            scheduled_date='2099-05-16',
            start_time='09:00',
            slot_duration=45,
            room='Lab 2',
            status=DefenseSchedule.STATUS_DONE,
            created_by=self.admin,
        )
        SchedulePanelist.objects.create(schedule=self.capstone_schedule, panelist=self.panelist)
        SchedulePanelist.objects.create(schedule=self.pit_schedule, panelist=self.panelist)
        self.client.force_authenticate(user=self.admin)

    def test_deletion_blockers_are_computed_once_per_schedule(self):
        from unittest.mock import patch
        from defense.scheduler.services import deletion_blockers
        with patch('defense.scheduler.services.deletion_blockers', wraps=deletion_blockers) as checks:
            response = self.client.get('/api/defense/board/')
        self.assertEqual(response.status_code, 200)
        self.assertEqual(checks.call_count, len(response.data['schedules']))
        for row in response.data['schedules']:
            self.assertEqual(row['can_delete'], not row['deletion_blockers'])

    def test_notification_schedule_lookup_preserves_workspace_permissions_and_creates_no_minutes(self):
        from defense.minutes.models import DefenseMinutes
        response = self.client.get('/api/defense/board/', {
            'schedule_id': self.capstone_schedule.pk, 'workspace': 'operations', 'scope': 'capstone'})
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual([row['id'] for row in response.data['schedules']], [self.capstone_schedule.pk])
        self.client.force_authenticate(self.pit_student)
        response = self.client.get('/api/defense/board/', {'schedule_id': self.capstone_schedule.pk})
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data['schedules'], [])
        self.assertFalse(DefenseMinutes.objects.exists())
        for invalid in ('0', '-1', 'bad'):
            response = self.client.get('/api/defense/board/', {'schedule_id': invalid})
            self.assertEqual(response.status_code, 400)

    def test_students_and_advisers_see_upcoming_defenses_without_creating_minutes(self):
        from defense.minutes.models import DefenseMinutes
        adviser = User.objects.create_user(username='record-adviser', role='faculty')
        documenter = User.objects.create_user(username='record-documenter', role='faculty', is_documenter=True)
        self.capstone_team.adviser = adviser
        self.capstone_team.save(update_fields=['adviser'])
        self.capstone_schedule.documenter = documenter
        self.capstone_schedule.save(update_fields=['documenter'])
        SchedulePanelist.objects.filter(schedule=self.capstone_schedule).update(is_chair=True)
        for actor in (self.student, adviser):
            self.client.force_authenticate(actor)
            response = self.client.get('/api/defense/board/', {'scope': 'capstone'})
            self.assertEqual(response.status_code, 200, response.data)
            self.assertEqual(len(response.data['schedules']), 1)
            record = response.data['schedules'][0]
            self.assertEqual(record['id'], self.capstone_schedule.pk)
            self.assertIsNone(record['minutes_status'])
            self.assertEqual(record['display_status'], 'scheduled')
            self.assertTrue(record['panelists'][0]['is_chair'])
            self.assertEqual(record['documenter'], documenter.pk)
        self.assertFalse(DefenseMinutes.objects.exists())
        self.client.force_authenticate(self.student)
        team = self.client.get('/api/dashboards/student/').data['team']
        self.assertEqual(team['project_version'], self.capstone_team.project_version)
        self.assertEqual(team['semester_id'], self.capstone_team.semester_id)
        from repository.deliverables.services import team_payload
        dossier = team_payload(self.capstone_team)
        self.assertEqual(dossier['project_version'], self.capstone_team.project_version)
        self.assertEqual(dossier['semester_id'], self.capstone_team.semester_id)

    def test_record_keeps_legacy_and_inactive_external_participants_without_duplicates(self):
        from user_management.models import ExternalEvaluator, GuestPanelistCode
        evaluator = ExternalEvaluator.objects.create(name='Dr. Lina Santos', status='approved')
        invitation = GuestPanelistCode.objects.create(evaluator=evaluator, guest_name=evaluator.name,
            defense_schedule=self.capstone_schedule, is_active=False)
        invitation.schedules.add(self.capstone_schedule)
        GuestPanelistCode.objects.create(guest_name='Prof. Rivera', defense_schedule=self.capstone_schedule,
            is_active=False)
        self.client.force_authenticate(self.student)
        response = self.client.get('/api/defense/board/', {'scope': 'capstone'})
        self.assertEqual(response.status_code, 200)
        panel = response.data['schedules'][0]['external_evaluators']
        self.assertEqual([person['name'] for person in panel], ['Dr. Lina Santos', 'Prof. Rivera'])
        self.assertTrue(all(not person['is_active'] for person in panel))

    def test_pit_lead_retains_assigned_capstone_records_and_minutes_actions(self):
        from defense.minutes.models import DefenseMinutes

        self.capstone_team.adviser = self.pit_lead
        self.capstone_team.save(update_fields=['adviser'])
        self.capstone_schedule.status = DefenseSchedule.STATUS_DONE
        self.capstone_schedule.save(update_fields=['status'])
        DefenseMinutes.objects.create(schedule=self.capstone_schedule, status='submitted',
            defense_date=self.capstone_schedule.scheduled_date, defense_time=self.capstone_schedule.start_time)
        unrelated_team = StudentTeam.objects.create(
            name='Unassigned Capstone Team', level=StudentTeam.LEVEL_3_CAPSTONE,
            year_level='3rd Year', semester=self.semester, leader=self.pit_student,
        )
        unrelated = DefenseSchedule.objects.create(
            scope=DefenseSchedule.SCOPE_CAPSTONE, semester=self.semester,
            team=unrelated_team, defense_stage=self.stage, scheduled_date='2099-05-17',
            start_time='08:00', slot_duration=60, room='Room 302', created_by=self.admin,
        )
        self.client.force_authenticate(self.pit_lead)

        for _ in range(2):  # A refresh must not return to the PIT-only scope.
            response = self.client.get('/api/defense/board/', {'scope': 'capstone'})
            self.assertEqual(response.status_code, 200)
            self.assertEqual([s['id'] for s in response.data['schedules']], [self.capstone_schedule.pk])
            self.assertEqual(response.data['schedules'][0]['minutes_status'], 'submitted')
        all_records = self.client.get('/api/defense/board/').data['schedules']
        self.assertEqual({s['id'] for s in all_records}, {self.capstone_schedule.pk, self.pit_schedule.pk})
        self.assertNotIn(unrelated.pk, {s['id'] for s in all_records})

    def test_pit_lead_read_access_does_not_allow_capstone_schedule_management(self):
        self.capstone_team.adviser = self.pit_lead
        self.capstone_team.save(update_fields=['adviser'])
        self.client.force_authenticate(self.pit_lead)
        self.assertEqual(self.client.get('/api/defense/board/', {'scope': 'capstone'}).data['counts']['filtered'], 1)
        for path in ('board', 'schedules'):
            url = f'/api/defense/{path}/{self.capstone_schedule.pk}/'
            self.assertEqual(self.client.patch(url, {'status': 'cancelled'}, format='json').status_code, 404)
            self.assertEqual(self.client.delete(url).status_code, 404)
        self.capstone_schedule.refresh_from_db()
        self.assertEqual(self.capstone_schedule.status, DefenseSchedule.STATUS_SCHEDULED)

    def test_pit_lead_keeps_panel_and_documenter_assignments_without_a_pit_year(self):
        self.pit_lead.pit_lead_year = ''
        self.pit_lead.is_panelist = True
        self.pit_lead.is_documenter = True
        self.pit_lead.save(update_fields=['pit_lead_year', 'is_panelist', 'is_documenter'])
        self.client.force_authenticate(self.pit_lead)
        for assignment in ('adviser', 'panelist', 'documenter'):
            with self.subTest(assignment=assignment):
                self.capstone_team.adviser = None
                self.capstone_team.save(update_fields=['adviser'])
                self.capstone_schedule.refresh_from_db()
                if assignment == 'adviser':
                    self.capstone_team.adviser = self.pit_lead
                    self.capstone_team.save(update_fields=['adviser'])
                elif assignment == 'panelist':
                    SchedulePanelist.objects.create(schedule=self.capstone_schedule, panelist=self.pit_lead)
                else:
                    self.capstone_schedule.documenter = self.pit_lead
                    self.capstone_schedule.save(update_fields=['documenter'])
                response = self.client.get('/api/defense/board/')
                self.assertEqual([s['id'] for s in response.data['schedules']], [self.capstone_schedule.pk])
                self.capstone_team.adviser = None
                self.capstone_team.save(update_fields=['adviser'])
                SchedulePanelist.objects.filter(schedule=self.capstone_schedule, panelist=self.pit_lead).delete()
                self.capstone_schedule.refresh_from_db()
                self.capstone_schedule.documenter = None
                self.capstone_schedule.save(update_fields=['documenter'])

    def test_recorded_verdict_and_revision_requirements_do_not_wait_for_publication_or_minutes(self):
        from datetime import date
        from grading.grades.models import TeamGrade
        from grading.grades.services import GradeContextService
        grade, _, _ = GradeContextService.get_or_create_for_schedule(self.capstone_schedule)
        TeamGrade.objects.filter(pk=grade.pk).update(verdict='approved_with_revisions',
            verdict_remarks='Calibrate the soil sensors.', revision_deadline=date(2099, 5, 22))
        DefenseSchedule.objects.filter(pk=self.capstone_schedule.pk).update(status='done')
        self.client.force_authenticate(self.admin)
        response = self.client.get('/api/defense/board/', {'scope': 'capstone'})
        record = response.data['schedules'][0]
        self.assertEqual(record['display_status'], 'revisions_pending')
        self.assertIsNone(record['minutes_status'])
        self.assertEqual(record['assessment']['verdict'], 'approved_with_revisions')
        self.assertEqual(record['grade_id'], grade.pk)
        self.assertEqual(record['assessment']['revision_deadline'], '2099-05-22')
        self.assertEqual(record['assessment']['verdict_remarks'], 'Calibrate the soil sensors.')
        self.assertIsNone(record['assessment']['published_result'])
        self.assertFalse(record['assessment']['is_completed'])

    def test_record_uses_the_earlier_attempt_snapshot_instead_of_current_stage_grade(self):
        from datetime import date
        from grading.grades.models import GradeAttemptHistory, TeamGrade
        from grading.grades.services import GradeContextService
        grade, _, _ = GradeContextService.get_or_create_for_schedule(self.capstone_schedule)
        GradeAttemptHistory.objects.create(team_grade=grade, schedule=self.capstone_schedule,
            attempt_number=1, verdict='for_redefense', verdict_remarks='Repeat the field evaluation.',
            revision_deadline=date(2099, 5, 22))
        TeamGrade.objects.filter(pk=grade.pk).update(schedule=None, verdict='approved', status='published', final_grade=80)
        DefenseSchedule.objects.filter(pk=self.capstone_schedule.pk).update(status='archived')
        self.client.force_authenticate(self.admin)
        response = self.client.get('/api/defense/board/', {'scope': 'capstone'})
        record = response.data['schedules'][0]
        self.assertEqual(record['display_status'], 'archived')
        self.assertEqual(record['assessment']['verdict'], 'for_redefense')
        self.assertEqual(record['assessment']['revision_deadline'], '2099-05-22')
        self.assertIsNone(record['assessment']['grade_status'])
        self.assertIsNone(record['grade_id'])
        self.assertIsNone(record['assessment']['published_result'])

    def test_evaluation_link_does_not_open_another_hearings_grade(self):
        from grading.grades.models import TeamGrade
        from grading.grades.services import GradeContextService
        grade, _, _ = GradeContextService.get_or_create_for_schedule(self.capstone_schedule)
        other = DefenseSchedule.objects.create(
            scope=self.capstone_schedule.scope, semester=self.semester,
            team=self.capstone_team, defense_stage=self.stage,
            scheduled_date='2099-06-15', start_time='08:00',
            slot_duration=60, room='Room 302', created_by=self.admin,
        )
        TeamGrade.all_objects.filter(pk=grade.pk).update(schedule=other)
        self.client.force_authenticate(self.admin)
        response = self.client.get('/api/defense/board/', {'scope': 'capstone'})
        self.assertEqual(response.status_code, 200)
        records = {row['id']: row for row in response.data['schedules']}
        self.assertIsNone(records[self.capstone_schedule.pk]['grade_id'])
        self.assertEqual(records[other.pk]['grade_id'], grade.pk)

    def test_board_attempt_numbers_belong_to_each_hearing_after_redefense_import(self):
        from django.utils import timezone
        from grading.grades.models import TeamGrade
        from grading.grades.services import GradeContextService
        grade, _, _ = GradeContextService.get_or_create_for_schedule(self.capstone_schedule)
        TeamGrade.objects.filter(pk=grade.pk).update(verdict='for_redefense', verdict_at=timezone.now())
        DefenseSchedule.objects.filter(pk=self.capstone_schedule.pk).update(status='done')
        repeat = DefenseSchedule.objects.create(team=self.capstone_team, semester=self.semester,
            defense_stage=self.stage, scheduled_date='2099-05-16', start_time='10:00',
            slot_duration=60, room='Room 301', created_by=self.admin)
        GradeContextService.get_or_create_for_schedule(repeat)
        response = self.client.get('/api/defense/board/', {'scope': 'capstone'})
        self.assertEqual(response.status_code, 200, response.data)
        records = {row['id']: row for row in response.data['schedules']}
        self.assertEqual(records[self.capstone_schedule.pk]['assessment']['attempt_count'], 1)
        self.assertEqual(records[self.capstone_schedule.pk]['assessment']['verdict'], 'for_redefense')
        self.assertEqual(records[repeat.pk]['assessment']['attempt_count'], 2)
        self.assertEqual(records[repeat.pk]['assessment']['verdict'], '')
        self.assertTrue(records[repeat.pk]['created_at'])

    def test_board_lists_schedules_with_counts_and_stage_options(self):
        response = self.client.get('/api/defense/board/')

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['counts']['all'], 2)
        self.assertEqual(response.data['counts']['scheduled'], 1)
        self.assertEqual(response.data['counts']['done'], 0)
        self.assertEqual(response.data['counts']['assessed'], 1)
        self.assertIn('Project Proposal', response.data['stage_options'])
        self.assertIn('PIT Expo', response.data['stage_options'])

    def test_board_filters_by_stage_status_and_search(self):
        response = self.client.get(
            '/api/defense/board/',
            {'stage': 'Project Proposal', 'status': 'scheduled', 'search': 'Vault'},
        )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['counts']['filtered'], 1)
        self.assertEqual(response.data['schedules'][0]['team_name'], 'Team VaultSync')

    def test_program_total_and_stage_options_stay_scoped_when_search_is_empty(self):
        response = self.client.get('/api/defense/board/', {
            'scope': 'capstone', 'search': 'no such team',
        })
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['counts']['all'], 2)
        self.assertEqual(response.data['counts']['scope_total'], 1)
        self.assertEqual(response.data['counts']['filtered'], 0)
        self.assertEqual(response.data['schedules'], [])
        self.assertEqual(response.data['stage_options'], ['Project Proposal'])

    def test_program_total_preserves_pit_lead_visibility(self):
        self.client.force_authenticate(user=self.pit_lead)
        for scope, expected in [('pit', 1), ('capstone', 0)]:
            with self.subTest(scope=scope):
                response = self.client.get('/api/defense/board/', {'scope': scope})
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.data['counts']['scope_total'], expected)
                if not expected:
                    self.assertEqual(response.data['stage_options'], [])
                    self.assertEqual(response.data['advisers'], [])
                    self.assertEqual(response.data['sections'], [])

    def test_pit_lead_only_sees_assigned_year_pit_schedules(self):
        self.client.force_authenticate(user=self.pit_lead)

        response = self.client.get('/api/defense/board/')

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['counts']['all'], 1)
        self.assertEqual(response.data['schedules'][0]['team_name'], 'Team Circuit')

    def test_unguarded_board_detail_endpoint_is_removed(self):
        # Status changes and deletion require a reason and a revision check,
        # which only the operations endpoint enforces.
        self.assertEqual(self.client.patch(f'/api/defense/board/{self.capstone_schedule.id}/',
            {'status': DefenseSchedule.STATUS_CANCELLED}, format='json').status_code, 404)
        self.assertEqual(self.client.delete(f'/api/defense/board/{self.capstone_schedule.id}/').status_code, 404)

    def test_operations_delete_removes_empty_schedule_and_protects_completed(self):
        def delete(schedule):
            schedule.refresh_from_db()
            return self.client.post('/api/defense/board/operations/', {
                'action': 'delete', 'anchor_id': schedule.pk, 'reason': 'Remove unused slot',
                'expected_revisions': {str(schedule.pk): schedule.revision}}, format='json')

        self.pit_schedule.status = DefenseSchedule.STATUS_SCHEDULED
        self.pit_schedule.save()
        removed = delete(self.pit_schedule)
        self.capstone_schedule.status = DefenseSchedule.STATUS_DONE
        self.capstone_schedule.save()
        kept = delete(self.capstone_schedule)

        self.assertEqual(removed.status_code, 200, removed.data)
        self.assertFalse(DefenseSchedule.objects.filter(pk=self.pit_schedule.id).exists())
        self.assertEqual(kept.status_code, 409, kept.data)
        self.assertTrue(DefenseSchedule.objects.filter(pk=self.capstone_schedule.id).exists())

    def test_admin_dashboard_reports_phase_ten(self):
        response = self.client.get('/api/dashboards/admin/')

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['migration']['phase'], 15)

    def test_pit_lead_only_sees_assigned_year_pit_schedules_with_unnormalized_year(self):
        unnormalized_pit_lead = User.objects.create_user(
            username='pit-lead-unnorm',
            password='pass12345',
            role='faculty',
            is_pit_lead=True,
            pit_lead_year=' 2nd Year ',
        )
        self.client.force_authenticate(user=unnormalized_pit_lead)

        response = self.client.get('/api/defense/board/')

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['counts']['all'], 1)
        self.assertEqual(response.data['schedules'][0]['team_name'], 'Team Circuit')

    def test_stage_options_are_deduplicated(self):
        # Create another schedule with the exact same stage as capstone_schedule
        DefenseSchedule.objects.create(
            scope=DefenseSchedule.SCOPE_CAPSTONE,
            semester=self.semester,
            team=self.capstone_team,
            defense_stage=self.stage,
            scheduled_date='2026-05-18',
            start_time='10:00',
            slot_duration=60,
            room='Room 302',
            status=DefenseSchedule.STATUS_SCHEDULED,
            created_by=self.admin,
        )

        response = self.client.get('/api/defense/board/')
        self.assertEqual(response.status_code, 200)
        stage_opts = response.data['stage_options']
        self.assertEqual(len(stage_opts), len(set(stage_opts)))
        self.assertEqual(stage_opts.count('Project Proposal'), 1)
