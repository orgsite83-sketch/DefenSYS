"""Shared scheduling must never turn verification into a graded attempt."""
import uuid
from datetime import date
from unittest.mock import patch

from django.test import override_settings
from rest_framework.test import APITestCase

from grading.grades.models import TeamGrade, GradeAttemptHistory
from grading.grades.outcome_models import DefenseOutcome
from . import test_capstone_planning as fixtures
from .models import DefenseSchedule, SchedulePanelist, CapstonePlanningBatch
from defense.redemo.models import ReDemoAppointment


@override_settings(PASSWORD_HASHERS=['django.contrib.auth.hashers.MD5PasswordHasher'])
class SharedReDemoSchedulingTests(APITestCase):
    make_team = fixtures.CapstoneWorkspaceTests.make_team
    save_people = fixtures.CapstoneWorkspaceTests.save_people
    inputs = fixtures.CapstoneWorkspaceTests.inputs
    url = fixtures.CapstoneWorkspaceTests.url

    def setUp(self):
        fixtures.CapstoneWorkspaceTests.setUp(self)
        self.original = DefenseSchedule.objects.create(team=self.team, semester=self.term,
            defense_stage=self.stage, scope='capstone', rubric=self.config.panel_rubric,
            scheduled_date=date(2026, 11, 14), start_time='08:00', room='301', documenter=self.documenter)
        SchedulePanelist.objects.create(schedule=self.original, panelist=self.people[0], is_chair=True)
        SchedulePanelist.objects.create(schedule=self.original, panelist=self.people[1])
        self.grade = TeamGrade.objects.create(team=self.team, semester=self.term, scope='capstone',
            defense_stage=self.stage, schedule=self.original, project_version=self.team.project_version,
            panel_score=82, verdict='approved_with_revisions')
        self.source = DefenseOutcome.objects.create(schedule=self.original, grade=self.grade,
            project_version=self.team.project_version, verdict=self.grade.verdict,
            decision_source='panel_deliberation', recorded_by=self.documenter,
            request_id=uuid.uuid4(), request_digest='fixture',
            demo_requirements=[{'id': 'ocr', 'text': 'Demonstrate the corrected OCR.'}])

    def preview(self, **extra):
        result = self.client.post(self.url + 'generate-plan/', self.inputs(**extra), format='json')
        self.assertEqual(result.status_code, 200, result.data)
        return result.data

    def confirm(self, preview, key=None):
        return self.client.post(self.url + 'confirm-plan/', {'planning_mode': 'adviser_auto',
            'preview_token': preview['preview_token'], 'idempotency_key': str(key or uuid.uuid4())}, format='json')

    def test_pending_demo_enters_shared_scheduler_without_continuing_assignment(self):
        response = self.client.get(self.url + 'capstone-workspace/')
        self.assertEqual(response.status_code, 200)
        row = next(t for t in response.data['teams'] if t['id'] == self.team.pk)
        readiness = row['stage_readiness'][str(self.stage.pk)]
        self.assertTrue(readiness['can_schedule'])
        self.assertEqual(readiness['activity_type'], 're_demo')
        self.assertIn(self.stage.pk, row['ready_stage_ids'])
        self.assertEqual(row['re_demo_rosters'][str(self.stage.pk)]['documenter_id'], self.documenter.pk)

    def test_redemo_defaults_to_saved_adviser_people_in_workspace_preview_and_booking(self):
        self.assertEqual(self.save_people().status_code, 200)
        # Simulate a legacy hearing that predates the required documenter.
        DefenseSchedule.objects.filter(pk=self.original.pk).update(documenter=None)
        self.original.refresh_from_db()
        context = self.client.get(self.url + 'capstone-workspace/')
        row = next(team for team in context.data['teams'] if team['id'] == self.team.pk)
        self.assertEqual(row['re_demo_rosters'][str(self.stage.pk)], self.roster)
        preview = self.preview()
        self.assertEqual(preview['slots'][0]['roster'], self.roster)
        result = self.confirm(preview)
        self.assertEqual(result.status_code, 201, result.data)
        appointment = ReDemoAppointment.objects.get()
        self.assertEqual(appointment.documenter_id, self.documenter.pk)
        self.assertEqual(set(appointment.panelists.values_list('pk', flat=True)), set(self.roster['panelist_ids']))

    def test_direct_booking_defaults_to_same_saved_adviser_people(self):
        from defense.redemo.services import book
        self.assertEqual(self.save_people().status_code, 200)
        # Simulate a legacy hearing that predates the required documenter.
        DefenseSchedule.objects.filter(pk=self.original.pk).update(documenter=None)
        self.original.refresh_from_db()
        appointment = book(self.source, actor=self.admin, data={
            'request_id': str(uuid.uuid4()), 'source_revision': self.source.revision,
            'scheduled_date': '2026-11-16', 'start_time': '08:00', 'room': '301',
        })
        self.assertEqual(appointment.chair_id, self.roster['chair_panelist_id'])
        self.assertEqual(appointment.documenter_id, self.roster['documenter_id'])
        self.assertEqual(set(appointment.panelists.values_list('pk', flat=True)), set(self.roster['panelist_ids']))

    def assert_scheduling_attention(self, expected):
        response = self.client.get('/api/dashboards/admin/')
        self.assertEqual(response.status_code, 200, response.data)
        payload = response.data
        self.assertEqual(payload['team_pipeline']['ready_for_defense'], expected)
        overview = payload['overview']
        self.assertEqual(overview['totals']['capstone']['ready'], expected)
        self.assertEqual(overview['action_counts'].get('defenseBoardReadiness', 0), int(expected > 0))
        actions = [item for item in overview['action_items'] if item['id'] == 'unscheduled_ready_teams']
        self.assertEqual(len(actions), int(expected > 0))
        if expected:
            self.assertEqual(actions[0]['affected_count'], expected)

    def test_dashboard_demo_attention_tracks_booking_cancellation_and_verification(self):
        from defense.redemo.services import operate, token, verify
        self.assert_scheduling_attention(1)
        self.confirm(self.preview())
        self.assert_scheduling_attention(0)
        appointment = ReDemoAppointment.objects.get()
        operate(appointment, actor=self.admin, data={'revision': appointment.revision,
            'action': 'cancel', 'reason': 'Panel requested a later date.'})
        self.assert_scheduling_attention(1)
        self.confirm(self.preview())
        appointment = ReDemoAppointment.objects.get(status='scheduled')
        from defense.minutes.test_redemo_minutes import complete_minutes
        complete_minutes(self, appointment, results=[{'requirement_id': 'ocr', 'status': 'needs_work'}],
            remarks='OCR needs another correction.')
        self.client.force_authenticate(self.admin)
        self.assert_scheduling_attention(1)
        self.confirm(self.preview())
        appointment = ReDemoAppointment.objects.get(status='scheduled')
        complete_minutes(self, appointment, results=[{'requirement_id': 'ocr', 'status': 'satisfied'}])
        self.client.force_authenticate(self.admin)
        self.assert_scheduling_attention(0)

    def test_demo_and_assessed_defense_share_one_scheduling_action(self):
        self.make_team(2, self.adviser)
        self.assert_scheduling_attention(2)

    def test_closed_or_officially_completed_demo_has_no_scheduling_attention(self):
        self.grade.outcome_metadata = {'closure': {'failed': True}}
        self.grade.save(update_fields=['outcome_metadata'])
        self.assert_scheduling_attention(0)
        self.grade.outcome_metadata = {}
        self.grade.save(update_fields=['outcome_metadata'])
        self.config.is_officially_complete = True
        self.config.save(update_fields=['is_officially_complete'])
        self.assert_scheduling_attention(0)

    def test_demo_preview_and_confirmation_preserve_grades_and_are_idempotent(self):
        before = (DefenseSchedule.objects.count(), TeamGrade.objects.count(), GradeAttemptHistory.objects.count())
        preview = self.preview()
        self.assertEqual(preview['slots'][0]['activity_type'], 're_demo')
        self.assertEqual(ReDemoAppointment.objects.count(), 0)
        key = uuid.uuid4()
        result = self.confirm(preview, key)
        self.assertEqual(result.status_code, 201, result.data)
        self.assertEqual(result.data['schedule_ids'], [])
        self.assertEqual(result.data['created_count'], 1)
        self.assertEqual(self.confirm(preview, key).data['activity_ids'], result.data['activity_ids'])
        self.assertEqual(ReDemoAppointment.objects.count(), 1)
        self.assertEqual(before, (DefenseSchedule.objects.count(), TeamGrade.objects.count(), GradeAttemptHistory.objects.count()))
        self.grade.refresh_from_db()
        self.assertEqual(self.grade.panel_score, 82)
        self.assertEqual(self.grade.attempt_count, 1)
        self.assertEqual(self.grade.verdict, 'approved_with_revisions')

    def test_mixed_batch_creates_typed_activities_and_uses_one_conflict_calendar(self):
        another = self.make_team(2, self.adviser)
        self.assertEqual(self.save_people([another]).status_code, 200)
        preview = self.preview(team_ids=[self.team.pk, another.pk])
        self.assertEqual([s['activity_type'] for s in preview['slots']], ['re_demo', 'defense'])
        self.assertEqual(preview['slots'][1]['start_time'], '08:20:00')
        result = self.confirm(preview)
        self.assertEqual(result.status_code, 201, result.data)
        self.assertEqual(len(result.data['schedule_ids']), 1)
        self.assertEqual(len(result.data['re_demo_ids']), 1)
        self.assertEqual(result.data['created_count'], 2)

    def test_stale_requirement_preview_is_rejected_without_partial_booking(self):
        preview = self.preview()
        self.source.revision += 1
        self.source.save(update_fields=['revision'])
        result = self.confirm(preview)
        self.assertEqual(result.status_code, 409, result.data)
        self.assertFalse(ReDemoAppointment.objects.exists())
        self.assertFalse(CapstonePlanningBatch.objects.exists())

    def test_scheduled_demo_is_an_assigned_team_for_each_member_and_not_other_faculty(self):
        result = self.confirm(self.preview())
        self.assertEqual(result.status_code, 201, result.data)
        for person in self.people[:2]:
            self.client.force_authenticate(person)
            response = self.client.get(self.url + 'panelist-assignments/')
            self.assertEqual(response.status_code, 200, response.data)
            row = next(t for t in response.data['teams'] if t.get('activity_type') == 're_demo')
            self.assertTrue(row['schedule_id'].startswith('redemo:'))
            self.assertEqual(row['source_schedule_id'], self.original.pk)
            self.assertFalse(row['grading_available'])
            self.assertNotIn('panel_rubric', row)
            self.assertFalse(row['re_demo']['can_verify'])
            self.assertFalse(row['re_demo']['can_record'])
        self.client.force_authenticate(self.people[2])
        self.assertFalse(any(t.get('activity_type') == 're_demo' for t in
            self.client.get(self.url + 'panelist-assignments/').data['teams']))

    def test_demo_is_listed_in_operations_and_not_rescheduled_as_another_defense(self):
        self.confirm(self.preview())
        response = self.client.get('/api/defense/board/', {'workspace': 'operations'})
        self.assertEqual(response.status_code, 200, response.data)
        demo = next(s for s in response.data['schedules'] if s.get('activity_type') == 're_demo')
        self.assertEqual(demo['source_schedule_id'], self.original.pk)
        self.assertEqual(demo['re_demo_id'], ReDemoAppointment.objects.get().pk)
        self.assertTrue(all(p['name'] for p in demo['panelists']))
        self.assertIsNone(demo.get('grade_id'))
        self.assertTrue(demo['minutes_required'])
        self.assertIsNone(demo['minutes_status'])
        original = next(row for row in response.data['schedules'] if row['id'] == self.original.pk)
        self.assertEqual(original['display_status'], 're_demo_required')
        self.assertEqual(demo['display_status'], 're_demo_scheduled')
        for status, expected_id in [('re_demo_required', self.original.pk), ('re_demo_scheduled', demo['id'])]:
            filtered = self.client.get('/api/defense/board/', {'workspace': 'operations', 'status': status})
            self.assertEqual([row['id'] for row in filtered.data['schedules']], [expected_id])
        result = self.client.post(self.url + 'generate-plan/', self.inputs(), format='json')
        self.assertEqual(result.status_code, 400, result.data)

    def test_replacement_panel_sees_its_verification_without_receiving_original_grading_access(self):
        roster = {'chair_panelist_id': self.people[2].pk,
            'panelist_ids': [self.people[2].pk], 'external_evaluator_ids': [], 'documenter_id': self.documenter.pk}
        result = self.confirm(self.preview(overrides={str(self.team.pk): roster}))
        self.assertEqual(result.status_code, 201, result.data)
        self.client.force_authenticate(self.people[2])
        response = self.client.get(self.url + 'panelist-assignments/')
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(len(response.data['teams']), 1)
        row = response.data['teams'][0]
        self.assertEqual(row['activity_type'], 're_demo')
        self.assertTrue(row['is_chair'])
        self.assertNotIn('original_assessment', row['re_demo'])

    def test_operation_filters_keep_activity_counts_and_source_grade_links_separate(self):
        self.confirm(self.preview())
        result = self.client.get('/api/defense/board/', {'workspace': 'operations', 'search': 'no matching team'})
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.data['schedules'], [])
        self.assertEqual(result.data['counts']['all'], 2)
        self.assertEqual(result.data['counts']['filtered'], 0)

    def test_cancelled_demo_returns_to_the_existing_scheduling_queue(self):
        self.confirm(self.preview())
        appointment = ReDemoAppointment.objects.get()
        from defense.redemo.services import operate
        operate(appointment, actor=self.admin, data={'revision': appointment.revision,
            'action': 'cancel', 'reason': 'Panel requested a later date.'})
        self.assertEqual(self.preview()['slots'][0]['activity_type'], 're_demo')

    def test_guest_identity_collision_never_exposes_chair_verification_controls(self):
        from types import SimpleNamespace
        from defense.redemo.services import serialize
        self.confirm(self.preview())
        appointment = ReDemoAppointment.objects.get()
        guest = SimpleNamespace(pk=self.people[0].pk, role='guest_panelist', is_active=True,
            is_guest_panelist=True, is_panelist=True)
        self.assertFalse(serialize(appointment, guest)['can_verify'])

    def test_batch_failure_rolls_back_both_activity_types(self):
        another = self.make_team(2, self.adviser)
        self.save_people([another])
        preview = self.preview(team_ids=[self.team.pk, another.pk])
        before = DefenseSchedule.objects.count()
        with patch('defense.scheduler.serializers.DefenseScheduleWriteSerializer._sync_grade_row', side_effect=RuntimeError('test failure')):
            with self.assertRaises(RuntimeError):
                self.confirm(preview)
        self.assertFalse(ReDemoAppointment.objects.exists())
        self.assertFalse(CapstonePlanningBatch.objects.exists())
        self.assertEqual(DefenseSchedule.objects.count(), before)

    def test_documenter_records_partial_results_then_only_outstanding_items_repeat(self):
        from defense.redemo.services import token
        from defense.minutes.models import DefenseMinutes
        self.source.demo_requirements.append({'id': 'export', 'text': 'Demonstrate report export.'})
        self.source.save(update_fields=['demo_requirements'])
        minutes = DefenseMinutes.objects.create(schedule=self.original, status='completed',
            defense_date=self.original.scheduled_date, defense_time=self.original.start_time,
            outcome_snapshot={'verdict': 'approved_with_revisions', 'demo_requirements': self.source.demo_requirements})
        snapshot = minutes.outcome_snapshot
        self.confirm(self.preview())
        first = ReDemoAppointment.objects.get()
        self.assertEqual(first.documenter_id, self.documenter.pk)
        self.client.force_authenticate(self.documenter)
        detail = self.client.get(f'/api/defense/re-demos/{first.pk}/')
        self.assertTrue(detail.data['appointment']['can_record'])
        self.assertFalse(detail.data['appointment']['can_verify'])
        desk = self.client.get('/api/defense/minutes/my-assignments/')
        self.assertTrue(any(row.get('activity_type') == 're_demo' and row['id'] == first.pk for row in desk.data))
        payload = {'request_id': str(uuid.uuid4()), 'review_token': token(first), 'results': [
            {'requirement_id': 'ocr', 'status': 'satisfied'},
            {'requirement_id': 'export', 'status': 'needs_work'}], 'remarks': 'Report export still omits a page.'}
        from defense.minutes.test_redemo_minutes import complete_minutes
        recorded = complete_minutes(self, first, results=payload['results'], remarks=payload['remarks'])
        self.assertEqual(recorded.status_code, 200, recorded.data)
        self.assertEqual(recorded.data['appointment']['recorded_by_id'], self.documenter.pk)
        self.assertEqual(recorded.data['appointment']['progress']['outstanding_count'], 1)
        self.assertEqual(self.client.post(f'/api/defense/re-demos/{first.pk}/verify/', payload,
            format='json').status_code, 400)
        first.refresh_from_db()
        self.assertIsNone(first.verified_by_id)
        self.assertEqual(first.recorded_by_id, self.documenter.pk)
        first_results = first.results
        self.client.force_authenticate(self.admin)
        next_preview = self.preview()
        self.assertEqual([item['id'] for item in next_preview['slots'][0]['requirements']], ['export'])
        self.confirm(next_preview)
        second = ReDemoAppointment.objects.get(status='scheduled')
        self.client.force_authenticate(self.documenter)
        response = complete_minutes(self, second, results=[{'requirement_id': 'export', 'status': 'satisfied'}])
        self.assertEqual(response.status_code, 200, response.data)
        history = self.client.get('/api/defense/re-demos/', {'source_schedule_id': self.original.pk})
        self.assertEqual(history.data['progress']['state'], 'verified')
        self.assertEqual(len(history.data['appointments']), 2)
        first.refresh_from_db()
        self.assertEqual(first.results, first_results)
        self.source.refresh_from_db()
        self.assertEqual(self.source.verdict, 'approved_with_revisions')
        self.assertEqual(self.source.revision, 1)
        minutes.refresh_from_db()
        self.assertEqual(minutes.outcome_snapshot, snapshot)
        self.assertEqual(minutes.status, 'completed')
        self.assertEqual(DefenseSchedule.objects.count(), 1)
        self.assertEqual(TeamGrade.objects.count(), 1)
        self.grade.refresh_from_db()
        self.assertEqual(self.grade.attempt_count, 1)
        self.assertEqual(self.grade.panel_score, 82)
        self.assertIsNone(self.grade.revisions_cleared_at)

    def test_documenter_authority_and_replacement_do_not_grant_original_hearing_access(self):
        from defense.redemo.services import token, operate
        self.confirm(self.preview())
        appointment = ReDemoAppointment.objects.get()
        self.client.force_authenticate(self.people[0])
        result = self.client.post(f'/api/defense/re-demos/{appointment.pk}/verify/', {
            'request_id': str(uuid.uuid4()), 'review_token': token(appointment),
            'results': [{'requirement_id': 'ocr', 'status': 'satisfied'}], 'remarks': ''}, format='json')
        self.assertEqual(result.status_code, 403)
        self.client.force_authenticate(self.people[3])
        self.assertEqual(self.client.get(f'/api/defense/re-demos/{appointment.pk}/').status_code, 404)
        old_token = token(appointment)
        replacement = self.people[4]
        appointment = operate(appointment, actor=self.admin, data={
            'revision': appointment.revision, 'action': 'reschedule', 'reason': 'Replace absent documenter.',
            'scheduled_date': '2026-11-16', 'start_time': '08:00', 'room': '301',
            'documenter_id': replacement.pk})
        self.assertNotEqual(token(appointment), old_token)
        replacement.refresh_from_db()
        self.assertTrue(replacement.is_documenter)
        self.client.force_authenticate(replacement)
        detail = self.client.get(f'/api/defense/re-demos/{appointment.pk}/')
        self.assertTrue(detail.data['appointment']['can_record'])
        self.assertNotIn('original_assessment', detail.data['appointment'])
        desk = self.client.get('/api/defense/minutes/my-assignments/')
        self.assertEqual(len(desk.data), 1)
        self.assertEqual(desk.data[0]['activity_type'], 're_demo')
        self.client.force_authenticate(self.documenter)
        detail = self.client.get(f'/api/defense/re-demos/{appointment.pk}/')
        self.assertFalse(detail.data['appointment']['can_record'])

    def test_redemo_requires_separate_documenter_and_includes_them_in_conflicts(self):
        roster = {'chair_panelist_id': self.people[0].pk,
            'panelist_ids': [self.people[0].pk], 'external_evaluator_ids': [], 'documenter_id': None}
        for doc in [None, self.people[0].pk, self.adviser.pk]:
            response = self.client.post(self.url + 'generate-plan/',
                self.inputs(overrides={str(self.team.pk): {**roster, 'documenter_id': doc}}), format='json')
            self.assertEqual(response.status_code, 400, response.data)
        self.confirm(self.preview())
        from defense.redemo.services import reservations
        self.assertIn(self.documenter.pk, reservations({date(2026, 11, 16)})[0]['people'])

    def test_legacy_booking_retains_chair_verification_and_guest_cannot_record(self):
        from types import SimpleNamespace
        from defense.redemo.services import serialize, verify, token
        self.confirm(self.preview())
        appointment = ReDemoAppointment.objects.get()
        guest = SimpleNamespace(pk=self.documenter.pk, role='guest_panelist', is_active=True,
            is_guest_panelist=True, is_documenter=True)
        self.assertFalse(serialize(appointment, guest)['can_record'])
        # Simulate an appointment saved before documenter assignments existed.
        appointment.documenter = None
        appointment.save(update_fields=['documenter'])
        self.assertTrue(serialize(appointment, self.people[0])['can_verify'])
        result = verify(appointment, actor=self.people[0], data={
            'request_id': str(uuid.uuid4()), 'review_token': token(appointment),
            'results': [{'requirement_id': 'ocr', 'status': 'satisfied'}], 'remarks': ''})
        self.assertEqual(result.verified_by_id, self.people[0].pk)
        self.assertIsNone(result.recorded_by_id)
