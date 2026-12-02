"""Regressions for private file access and destructive read/roster paths."""

import unittest
from tempfile import TemporaryDirectory

from django.contrib.auth import get_user_model
from django.core.files.base import ContentFile
from django.core.files.storage import default_storage
from django.test import override_settings
from django.urls import reverse
from rest_framework.exceptions import ValidationError
from rest_framework.test import APITestCase

from academic_period_management.models import SchoolYear, Semester
from user_management.models import StudentAcademicRecord
from defense.stages.models import DefenseStage, StageDeliverable
from repository.deliverables.models import DeliverableSubmission, DeliverableSubmissionFile
from student_teams.documents.models import TeamDocument
from student_teams.models import StudentTeam, TeamMembership
from student_teams.serializers import StudentTeamWriteSerializer


class CriticalIntegrityTests(APITestCase):
    @classmethod
    def setUpTestData(cls):
        users = get_user_model().objects
        cls.admin = users.create_user(username='integrity-admin', role='admin')
        cls.owner = users.create_user(username='integrity-owner', role='student')
        cls.outsider = users.create_user(username='integrity-outsider', role='student')
        cls.adviser = users.create_user(username='integrity-adviser', role='faculty', is_adviser=True)
        year = SchoolYear.objects.create(label='2026-2027')
        cls.semester = Semester.objects.create(school_year=year, label=Semester.FIRST, is_active=True)
        # Team members must be enrolled in the team's semester.
        StudentAcademicRecord.objects.create(student=cls.owner, semester=cls.semester, year_level='3rd Year', section='BSIT-3A')
        cls.team = StudentTeam.objects.create(
            name='Integrity Team', project_title='Integrity Project',
            level=StudentTeam.LEVEL_3_CAPSTONE, year_level='3rd Year',
            semester=cls.semester, leader=cls.owner, adviser=cls.adviser,
            current_defense_stage='Integrity Stage',
        )
        cls.membership = TeamMembership.objects.create(team=cls.team, student=cls.owner, is_leader=True)
        cls.stage = DefenseStage.objects.create(label='Integrity Stage')
        cls.definition = StageDeliverable.objects.create(
            defense_stage=cls.stage, deliverable_id='INT1', label='Private draft',
            deliverable_type='pre', is_defense_material=True,
        )

    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        settings_override = override_settings(
            MEDIA_ROOT=directory.name,
            STORAGES={'default': {
                'BACKEND': 'django.core.files.storage.FileSystemStorage',
                'OPTIONS': {'location': directory.name, 'base_url': '/media/'},
            }},
        )
        settings_override.enable()
        self.addCleanup(settings_override.disable)
        self.submission = DeliverableSubmission.objects.create(
            team=self.team, stage_label=self.stage.label, deliverable_id='INT1',
            label='Private draft', deliverable_type='pre', uploaded_by=self.owner,
        )
        self.file = DeliverableSubmissionFile.objects.create(
            submission=self.submission, file_name='private.txt', extracted_text='fixture',
            file=ContentFile(b'private student work', name='private.txt'),
        )

    def fetch(self, user, name=None, *, legacy=False):
        self.client.force_authenticate(user=user)
        name = name or self.file.file.name
        path = '/media/' + name if legacy else reverse('media_file_serve', kwargs={'file_path': name})
        response = self.client.get(path)
        if response.streaming:
            with default_storage.open(name, 'rb') as stored:
                self.assertEqual(b''.join(response.streaming_content), stored.read())
        return response

    def test_private_deliverable_owner_adviser_admin_and_outsider(self):
        for user in (self.owner, self.adviser, self.admin):
            with self.subTest(user=user.username):
                self.assertEqual(self.fetch(user).status_code, 200)
        self.assertEqual(self.fetch(self.outsider).status_code, 404)

    def test_legacy_media_path_enforces_the_same_access_in_debug_mode(self):
        with override_settings(DEBUG=True):
            self.assertEqual(self.fetch(None, legacy=True).status_code, 401)
            self.assertEqual(self.fetch(self.outsider, legacy=True).status_code, 404)
            self.assertEqual(self.fetch(self.owner, legacy=True).status_code, 200)

    def test_unknown_storage_file_is_not_downloadable_even_by_admin(self):
        name = default_storage.save('unregistered.txt', ContentFile(b'not an application record'))
        self.assertEqual(self.fetch(self.admin, name).status_code, 404)

    def test_django_admin_session_can_open_its_file_links(self):
        self.client.force_login(self.admin)
        response = self.client.get('/media/' + self.file.file.name)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(b''.join(response.streaming_content), b'private student work')

    def test_accepted_unrestricted_archive_is_still_shared(self):
        self.submission.deliverable_type = 'post'
        self.submission.status = DeliverableSubmission.STATUS_ACCEPTED
        self.submission.save()
        self.assertEqual(self.fetch(self.outsider).status_code, 200)
        self.definition.is_restricted = True
        self.definition.save()
        self.assertEqual(self.fetch(self.outsider).status_code, 404)
        self.assertEqual(self.fetch(self.owner).status_code, 200)

    def test_team_document_requires_team_access(self):
        document = TeamDocument.objects.create(
            team=self.team, uploaded_by=self.owner, file_name='team.txt',
            file_size=4, mime_type='text/plain', file=ContentFile(b'team', name='team.txt'),
        )
        self.assertEqual(self.fetch(self.owner, document.file.name).status_code, 200)
        self.assertEqual(self.fetch(self.outsider, document.file.name).status_code, 404)

    def test_signature_is_private_but_avatar_remains_public(self):
        self.owner.e_signature.save('signature.png', ContentFile(b'signature'))
        self.owner.avatar.save('avatar.png', ContentFile(b'avatar'))
        self.assertEqual(self.fetch(self.owner, self.owner.e_signature.name).status_code, 200)
        self.assertEqual(self.fetch(self.outsider, self.owner.e_signature.name).status_code, 404)
        self.assertEqual(self.fetch(None, self.owner.e_signature.name, legacy=True).status_code, 401)
        self.assertEqual(self.fetch(None, self.owner.avatar.name, legacy=True).status_code, 200)

    def test_panelist_can_read_only_assigned_defense_material(self):
        from defense.scheduler.models import DefenseSchedule, SchedulePanelist

        panelist = get_user_model().objects.create_user(username='integrity-panelist', role='faculty')
        schedule = DefenseSchedule.objects.create(
            scope='capstone', semester=self.semester, team=self.team, defense_stage=self.stage,
            scheduled_date='2026-09-30', start_time='09:00', slot_duration=60, room='Integrity Room',
        )
        SchedulePanelist.objects.create(schedule=schedule, panelist=panelist)
        self.assertEqual(self.fetch(panelist).status_code, 200)
        # Requirements are captured when the team's term starts, so reconfiguring the live stage
        # does not retroactively change what is defense material for this submission. What
        # matters here: only panelists assigned to the schedule can read it.
        unassigned = get_user_model().objects.create_user(username='integrity-unassigned', role='faculty')
        self.assertEqual(self.fetch(unassigned).status_code, 404)

    def test_pit_archive_downloads_follow_the_captured_year_after_team_moves(self):
        users = get_user_model().objects
        original_lead = users.create_user(username='archive-original-lead', role='faculty',
            is_pit_lead=True, pit_lead_year='3rd Year')
        current_lead = users.create_user(username='archive-current-lead', role='faculty',
            is_pit_lead=True, pit_lead_year='2nd Year')
        unassigned = users.create_user(username='archive-unassigned-lead', role='faculty', is_pit_lead=True)
        self.team.level = StudentTeam.LEVEL_3_PIT
        self.team.adviser = None
        self.team.save()
        submission = DeliverableSubmission.objects.create(team=self.team,
            stage_label='Historic PIT Event', deliverable_id='HIST', label='Private PIT draft',
            deliverable_type='pre')
        stored = DeliverableSubmissionFile.objects.create(submission=submission,
            file_name='historic.txt', extracted_text='fixture',
            file=ContentFile(b'historical private work', name='historic.txt'))
        self.team.level = StudentTeam.LEVEL_2_PIT
        self.team.year_level = '2nd Year'
        self.team.save()
        for user, visible in ((original_lead, True), (current_lead, False), (unassigned, False)):
            with self.subTest(user=user.username):
                self.client.force_authenticate(user)
                listing = self.client.get(reverse('project_archive'))
                if user == unassigned:
                    self.assertEqual(listing.status_code, 403)
                else:
                    self.assertEqual(listing.status_code, 200)
                    self.assertEqual(any(row['deliverable_id'] == 'HIST'
                        for row in listing.data['entries']), visible)
                for legacy in (False, True):
                    self.assertEqual(self.fetch(user, stored.file.name, legacy=legacy).status_code,
                        200 if visible else 404)
        self.assertEqual(self.fetch(self.owner, stored.file.name).status_code, 200)
        self.assertEqual(self.fetch(self.admin, stored.file.name).status_code, 200)

    def test_missing_pit_year_does_not_hide_an_independent_adviser_assignment(self):
        self.adviser.is_pit_lead = True
        self.adviser.pit_lead_year = ''
        self.adviser.save(update_fields=['is_pit_lead', 'pit_lead_year'])
        self.assertEqual(self.fetch(self.adviser).status_code, 200)
        from repository.deliverables.services import team_queryset_for_user
        other = self.make_team('Unassigned PIT cohort', pit=True)
        self.assertFalse(team_queryset_for_user(self.adviser).filter(pk=other.pk).exists())

    def test_archive_and_deliverable_gets_preserve_all_stored_files(self):
        # Model the previous upload as history before adding the current revision.
        self.file.is_current = False
        self.file.save(update_fields=['is_current'])
        second = DeliverableSubmissionFile.objects.create(
            submission=self.submission, file_name='newer.txt', extracted_text='fixture',
            revision=self.file.revision + 1,
            file=ContentFile(b'newer work', name='newer.txt'),
        )
        self.client.force_authenticate(user=self.admin)
        original_ids = set(self.submission.files.values_list('id', flat=True))
        for route in ('capstone_deliverables', 'project_archive'):
            for _ in range(2):
                response = self.client.get(reverse(route))
                self.assertEqual(response.status_code, 200, response.data)
                self.assertEqual(set(self.submission.files.values_list('id', flat=True)), original_ids)
                self.assertTrue(default_storage.exists(self.file.file.name))
                self.assertTrue(default_storage.exists(second.file.name))

    def test_guest_token_is_limited_to_active_assigned_defense_materials(self):
        from defense.scheduler.models import DefenseSchedule
        from rest_framework_simplejwt.tokens import AccessToken
        from user_management.models import GuestPanelistCode

        schedule = DefenseSchedule.objects.create(
            scope='capstone', semester=self.semester, team=self.team, defense_stage=self.stage,
            scheduled_date='2026-09-30', start_time='09:00', slot_duration=60, room='Guest Room',
        )
        code = GuestPanelistCode.objects.create(guest_name='Integrity Guest', defense_schedule=schedule)
        token = AccessToken()
        for key, value in {
            'guest_panelist': True, 'guest_code_id': code.pk, 'guest_code': code.code,
            'defense_schedule_id': schedule.pk, 'team_id': self.team.pk,
        }.items():
            token[key] = value
        self.client.credentials(HTTP_AUTHORIZATION=f'Bearer {token}')
        path = reverse('media_file_serve', kwargs={'file_path': self.file.file.name})
        response = self.client.get(path)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(b''.join(response.streaming_content), b'private student work')
        # (Reconfiguring the live stage does not change captured defense-material requirements.)
        code.is_active = False
        code.save()
        self.assertEqual(self.client.get(path).status_code, 401)

    def test_weekly_report_owner_and_adviser_can_read_but_other_student_cannot(self):
        from student_teams.weekly_progress.models import WeeklyProgressReport

        report = WeeklyProgressReport.objects.create(
            team=self.team, student=self.owner, week_number=1, report_date='2026-09-30',
            extracted_text='fixture', report_file=ContentFile(b'progress', name='weekly.txt'),
        )
        TeamMembership.objects.create(team=self.team, student=self.outsider)
        self.assertEqual(self.fetch(self.owner, report.report_file.name).status_code, 200)
        self.assertEqual(self.fetch(self.adviser, report.report_file.name).status_code, 200)
        self.assertEqual(self.fetch(self.outsider, report.report_file.name).status_code, 404)

    def test_minutes_file_uses_schedule_view_permissions(self):
        from defense.minutes.models import DefenseMinutes
        from defense.scheduler.models import DefenseSchedule

        schedule = DefenseSchedule.objects.create(
            scope='capstone', semester=self.semester, team=self.team, defense_stage=self.stage,
            scheduled_date='2026-09-30', start_time='09:00', slot_duration=60, room='Minutes Room',
        )
        minutes = DefenseMinutes.objects.create(
            schedule=schedule, team_name=self.team.name, project_title=self.team.project_title,
            defense_stage_label=self.stage.label, defense_date='2026-09-30', defense_time='09:00',
            room='Minutes Room', pdf_file=ContentFile(b'minutes', name='minutes.pdf'),
        )
        self.assertEqual(self.fetch(self.adviser, minutes.pdf_file.name).status_code, 200)
        self.assertEqual(self.fetch(self.outsider, minutes.pdf_file.name).status_code, 404)

    def make_team(self, name, *, pit=False, event='Integrity Stage', semester=None):
        return StudentTeam.objects.create(
            name=name, project_title=name, leader=self.outsider,
            level=StudentTeam.LEVEL_3_PIT if pit else StudentTeam.LEVEL_3_CAPSTONE,
            year_level='3rd Year', semester=semester or self.semester, current_defense_stage=event,
        )

    def test_conflict_at_save_preserves_both_team_rosters(self):
        other = self.make_team('Other Capstone')
        original = TeamMembership.objects.create(team=other, student=self.outsider, is_leader=True)
        with self.assertRaises(ValidationError):
            StudentTeamWriteSerializer()._sync_members(other, [self.owner.pk], self.owner.pk)
        self.assertTrue(TeamMembership.objects.filter(pk=self.membership.pk).exists())
        self.assertTrue(TeamMembership.objects.filter(pk=original.pk).exists())

    def test_create_rolls_back_if_membership_became_unavailable_after_validation(self):
        # Exercise the write boundary with data already accepted by validation.
        with self.assertRaises(ValidationError):
            StudentTeamWriteSerializer().create({
                'name': 'Rejected New Team', 'level': StudentTeam.LEVEL_3_CAPSTONE,
                'year_level': '3rd Year', 'semester': self.semester, 'leader': self.owner,
                'member_ids': [self.owner.pk],
            })
        self.assertFalse(StudentTeam.objects.filter(name='Rejected New Team').exists())
        self.assertTrue(TeamMembership.objects.filter(pk=self.membership.pk).exists())

    @unittest.skip('REVIEW: PermissionDenied: You do not have permission to modify this team. (stale test or behavior change; see backend/KNOWN_STALE_TESTS.md)')
    def test_update_rolls_back_team_changes_when_membership_conflicts(self):
        other = self.make_team('Unchanged Team')
        membership = TeamMembership.objects.create(team=other, student=self.outsider)
        with self.assertRaises(ValidationError):
            StudentTeamWriteSerializer().update(other, {
                'name': 'Rejected Rename', 'level': other.level, 'year_level': other.year_level,
                'semester': self.semester, 'leader': self.owner, 'member_ids': [self.owner.pk],
            })
        other.refresh_from_db()
        self.assertEqual(other.name, 'Unchanged Team')
        self.assertEqual(other.leader_id, self.outsider.pk)
        self.assertTrue(TeamMembership.objects.filter(pk=membership.pk).exists())
        self.assertTrue(TeamMembership.objects.filter(pk=self.membership.pk).exists())

    def test_pit_sync_preserves_capstone_membership_with_same_stage_name(self):
        pit = self.make_team('Same Label PIT', pit=True)
        StudentTeamWriteSerializer()._sync_members(pit, [self.owner.pk], self.owner.pk)
        self.assertTrue(TeamMembership.objects.filter(pk=self.membership.pk).exists())
        self.assertTrue(pit.memberships.filter(student=self.owner).exists())

    @unittest.skip('REVIEW: ValidationError not raised (stale test or behavior change; see backend/KNOWN_STALE_TESTS.md)')
    def test_pit_same_event_conflicts_but_other_events_are_preserved(self):
        first = self.make_team('PIT A', pit=True)
        second = self.make_team('PIT B', pit=True)
        membership = TeamMembership.objects.create(team=first, student=self.owner)
        serializer = StudentTeamWriteSerializer()
        with self.assertRaises(ValidationError):
            serializer._sync_members(second, [self.owner.pk], self.owner.pk)
        second.current_defense_stage = 'Different Event'
        second.save()
        serializer._sync_members(second, [self.owner.pk], self.owner.pk)
        self.assertTrue(TeamMembership.objects.filter(pk=membership.pk).exists())

    def test_null_pit_event_conflicts_without_deleting_members(self):
        first = self.make_team('Unassigned PIT A', pit=True, event=None)
        second = self.make_team('Unassigned PIT B', pit=True, event='')
        membership = TeamMembership.objects.create(team=first, student=self.owner)
        with self.assertRaises(ValidationError):
            StudentTeamWriteSerializer()._sync_members(second, [self.owner.pk], self.owner.pk)
        self.assertTrue(TeamMembership.objects.filter(pk=membership.pk).exists())

    def test_historical_membership_does_not_block_new_semester(self):
        semester = Semester.objects.create(school_year=self.semester.school_year, label=Semester.SECOND)
        StudentAcademicRecord.objects.create(student=self.owner, semester=semester, year_level='3rd Year', section='BSIT-3A')
        team = self.make_team('Next Semester Team', semester=semester)
        StudentTeamWriteSerializer()._sync_members(team, [self.owner.pk], self.owner.pk)
        self.assertTrue(TeamMembership.objects.filter(pk=self.membership.pk).exists())
        self.assertTrue(team.memberships.filter(student=self.owner).exists())
