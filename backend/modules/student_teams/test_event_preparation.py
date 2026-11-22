"""PIT event preparation writes only to Django's isolated test database."""
from unittest.mock import patch

from django.test import override_settings
from rest_framework.test import APITestCase

from . import test_formation as fixtures
from .models import StudentTeam, PITSectionRoster, PITEventRoster, PITRosterTeamDetails
from .pit_rosters import register, pin


@override_settings(DEFENSYS_TITLE_WORKFLOW_VERSION=1)
class EventPreparationTests(APITestCase):
    setUp = fixtures.TeamFormationTests.setUp
    existing = fixtures.TeamFormationTests.existing

    def baseline(self):
        team = self.existing(event='')
        team.current_defense_stage = None
        team.save(update_fields=['current_defense_stage'])
        register([team], self.lead)
        return team

    def preview(self, **fields):
        return self.client.post('/api/teams/rosters/preview/', {
            'year_level': '2nd Year', 'section': 'BSIT-2A', 'workspace': 'instructor',
            'operation': 'prepare_event', 'event_id': self.event.pk, 'choice': 'current', **fields,
        }, format='json')

    def apply(self, preview, **fields):
        self.assertEqual(preview.status_code, 200, preview.data)
        return self.client.post('/api/teams/rosters/apply/', {
            'preview_token': preview.data['preview_token'], **fields,
        }, format='json')

    def test_preview_is_read_only_and_keep_opens_concept_tasks_without_copying(self):
        team = self.baseline()
        preview = self.preview()
        self.assertEqual(preview.status_code, 200, preview.data)
        self.assertFalse(PITEventRoster.objects.exists())
        self.assertFalse(PITRosterTeamDetails.objects.exists())
        result = self.apply(preview)
        self.assertEqual(result.status_code, 201, result.data)
        self.assertEqual(result.data['created_count'], 0)
        self.assertEqual(result.data['team_ids'], [team.pk])
        self.assertEqual(StudentTeam.objects.count(), 1)
        self.assertIsNotNone(PITEventRoster.objects.get(event=self.event).started_at)
        self.client.force_authenticate(team.leader)
        tasks = self.client.get('/api/teams/my-setup/').data
        self.assertEqual(tasks['event_teams'][0]['event_id'], self.event.pk)
        self.assertEqual(tasks['event_teams'][0]['concept_tasks'][0]['required_count'], 3)
        self.assertEqual(tasks['teams'], [])

    def test_replacement_updates_current_and_selected_event_with_same_teams(self):
        original = self.baseline()
        preview = self.preview(choice='replace', replacement_operation='generate', group_size=4, method='random')
        self.assertEqual(StudentTeam.objects.count(), 1)
        result = self.apply(preview)
        self.assertEqual(result.status_code, 201, result.data)
        current = PITSectionRoster.objects.get(section='BSIT-2A')
        event = PITEventRoster.objects.get(event=self.event, section='BSIT-2A')
        self.assertCountEqual(current.teams.values_list('pk', flat=True), result.data['team_ids'])
        self.assertCountEqual(event.teams.values_list('pk', flat=True), result.data['team_ids'])
        self.assertNotIn(original.pk, result.data['team_ids'])
        self.assertEqual(PITRosterTeamDetails.objects.filter(event=self.event, opened_at__isnull=False).count(), 3)
        repeated = self.apply(preview)
        self.assertEqual(repeated.data, result.data)
        self.assertEqual(StudentTeam.objects.count(), 4)
        leader = StudentTeam.objects.get(pk=result.data['team_ids'][0]).leader
        self.client.force_authenticate(leader)
        tasks = self.client.get('/api/teams/my-setup/').data
        self.assertEqual(tasks['teams'], [])
        self.assertEqual(len(tasks['event_teams']), 1)

    def test_replacement_and_task_opening_roll_back_together(self):
        original = self.baseline()
        preview = self.preview(choice='replace', replacement_operation='generate', group_size=4)
        from rest_framework.exceptions import ValidationError
        with patch('student_teams.roster_workspace.apply_event_projects', side_effect=ValidationError('Setup unavailable')):
            result = self.apply(preview)
        self.assertEqual(result.status_code, 400, result.data)
        self.assertEqual(StudentTeam.objects.count(), 1)
        self.assertEqual(list(PITSectionRoster.objects.get().teams.all()), [original])
        self.assertFalse(PITEventRoster.objects.exists())

    def test_started_and_completed_event_rosters_survive_new_current_teams(self):
        original = self.baseline()
        from defense.scheduler.models import PitEventGradingConfig
        prior = PitEventGradingConfig.objects.create(semester=self.term, year_level='2nd Year', event_name='Saved event')
        pin(original, prior)
        preview = self.preview(choice='replace', replacement_operation='generate')
        result = self.apply(preview)
        self.assertEqual(result.status_code, 201, result.data)
        self.assertEqual(list(PITEventRoster.objects.get(event=prior).teams.all()), [original])
        self.assertNotIn(original.pk, result.data['team_ids'])

    def test_stale_enrollment_event_policy_or_setup_rejects_without_writes(self):
        team = self.baseline()
        preview = self.preview()
        pin(team, self.event)
        result = self.apply(preview)
        self.assertEqual(result.status_code, 400, result.data)
        self.assertFalse(PITRosterTeamDetails.objects.exists())
        self.assertEqual(self.preview().status_code, 400)

    def test_current_choice_requires_teams_and_generation_keeps_instructor_permission(self):
        self.assertEqual(self.preview().status_code, 400)
        from user_management.models import SectionInstructorAssignment
        SectionInstructorAssignment.objects.filter(faculty=self.lead).delete()
        denied = self.preview(workspace='operations', choice='replace', replacement_operation='generate')
        self.assertEqual(denied.status_code, 403, denied.data)
        self.assertFalse(StudentTeam.objects.exists())

    def test_generated_leaders_are_checked_against_signed_members(self):
        self.baseline()
        preview = self.preview(choice='replace', replacement_operation='generate', method='alphabetical')
        members = preview.data['teams'][0]['members']
        rejected = self.apply(preview, leader_overrides={'0': self.students[-1].pk})
        self.assertEqual(rejected.status_code, 400, rejected.data)
        result = self.apply(preview, leader_overrides={'0': members[-1]['id']})
        self.assertEqual(result.status_code, 201, result.data)
        self.assertEqual(StudentTeam.objects.get(pk=result.data['team_ids'][0]).leader_id, members[-1]['id'])

    def test_regular_event_preserves_complete_details_without_concept_tasks(self):
        team = self.baseline()
        self.event.concept_config = {'enabled': False}
        self.event.save(update_fields=['concept_config'])
        result = self.apply(self.preview())
        self.assertEqual(result.status_code, 201, result.data)
        detail = PITRosterTeamDetails.objects.get(team=team, event=self.event)
        self.assertIsNotNone(detail.confirmed_at)
        self.client.force_authenticate(team.leader)
        self.assertEqual(self.client.get('/api/teams/my-setup/').data['event_teams'], [])

    def test_imported_titles_seed_concepts_without_transferring_approval(self):
        self.baseline()
        self.event.project_setup_policy = 'new'
        self.event.save(update_fields=['project_setup_policy'])
        preview = self.preview(choice='replace', replacement_operation='import', teams=[{
            'team_name': 'New group', 'project_title': 'Imported proposal',
            'leader_id': self.students[0].username,
            'member_ids': [s.username for s in self.students[:3]], 'section': 'BSIT-2A',
        }])
        result = self.apply(preview)
        self.assertEqual(result.status_code, 201, result.data)
        from .concept_policy import resolve_policy
        from repository.deliverables.models import ConceptRound
        team = StudentTeam.objects.get(pk=result.data['team_ids'][0])
        policy = resolve_policy(team, self.event)
        self.assertEqual(policy['required_count'], 3)
        self.assertEqual(policy.get('seed_title'), 'Imported proposal')
        self.assertFalse(ConceptRound.objects.filter(team=team).exists())

    def test_event_policy_change_invalidates_review_and_read_projection_does_not_prepare(self):
        self.baseline()
        response = self.client.get('/api/teams/rosters/', {
            'year_level': '2nd Year', 'section': 'BSIT-2A', 'workspace': 'instructor'})
        event = next(r for r in response.data['rosters'] if r['id'] == self.event.pk)
        self.assertTrue(event['can_prepare'])
        self.assertEqual(event['preparation_status'], 'unprepared')
        self.assertFalse(PITRosterTeamDetails.objects.exists())
        preview = self.preview()
        self.event.concept_config = {'enabled': True, 'required_count': 2}
        self.event.save(update_fields=['concept_config'])
        self.assertEqual(self.apply(preview).status_code, 400)
        self.assertFalse(PITEventRoster.objects.exists())
        self.assertFalse(PITRosterTeamDetails.objects.exists())

    def test_keep_membership_reviews_new_project_requirement_before_clearing_title(self):
        team = self.baseline()
        self.event.project_setup_policy = 'new'
        self.event.save(update_fields=['project_setup_policy'])
        preview = self.preview()
        self.assertEqual(preview.status_code, 200, preview.data)
        self.assertEqual(preview.data['teams'][0]['project_title'], '')
        self.assertEqual(preview.data['teams'][0]['project_action'], 'Start new project')
        team.refresh_from_db()
        self.assertEqual(team.project_title, 'Existing project')
        result = self.apply(preview)
        self.assertEqual(result.status_code, 201, result.data)
        self.assertEqual(PITRosterTeamDetails.objects.get(team=team, event=self.event).project_title, '')

    def test_other_actor_cannot_apply_preparation(self):
        self.baseline()
        preview = self.preview()
        self.client.force_authenticate(self.students[0])
        self.assertEqual(self.apply(preview).status_code, 403)
        self.client.force_authenticate(self.admin)
        self.assertEqual(self.apply(preview).status_code, 403)
        self.assertFalse(PITEventRoster.objects.exists())

    def test_shared_project_link_protects_its_actual_team_and_module_ownership(self):
        team = self.baseline()
        from repository.section_concepts.models import SectionConceptProject, SectionProjectTeam
        from .models import SectionAssignment
        section = SectionAssignment.objects.create(semester=self.term, year_level='2nd Year', section='BSIT-2A')
        project = SectionConceptProject.objects.create(section=section, pit_event_config=self.event,
            project_manager=team.leader, reviewer=self.lead)
        link = SectionProjectTeam.objects.create(project=project, team=team, project_version=team.project_version)
        response = self.preview(choice='replace', replacement_operation='generate')
        self.assertEqual(response.status_code, 400, response.data)
        self.assertEqual(StudentTeam.objects.count(), 1)
        self.assertEqual(SectionProjectTeam.objects.get().pk, link.pk)
        self.assertFalse(PITRosterTeamDetails.objects.exists())

    def test_first_event_import_without_current_teams_preserves_blank_name_task(self):
        preview = self.preview(choice='replace', replacement_operation='import', teams=[{
            'team_name': '', 'project_title': '', 'section': 'BSIT-2A',
            'member_ids': [s.username for s in self.students[:3]], 'leader_id': self.students[0].username,
        }])
        result = self.apply(preview)
        self.assertEqual(result.status_code, 201, result.data)
        self.client.force_authenticate(self.students[0])
        tasks = self.client.get('/api/teams/my-setup/').data
        self.assertEqual(tasks['teams'], [])
        self.assertTrue(tasks['event_teams'][0]['needs_name'])
        self.assertEqual(tasks['event_teams'][0]['concept_tasks'][0]['required_count'], 3)
