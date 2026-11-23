"""Re-demo minutes preserve the ordinary review/signature flow and original assessment."""
import uuid
from io import BytesIO
from tempfile import TemporaryDirectory

from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import override_settings
from PIL import Image
from rest_framework.test import APITestCase

from defense.scheduler import test_shared_redemo_scheduling as fixtures
from defense.redemo.models import ReDemoAppointment
from defense.redemo.services import outstanding
from .models import DefenseMinutes


def complete_minutes(test, appointment, *, results, remarks=''):
    """Exercise the three real signing actions using only isolated test actors/media."""
    media = TemporaryDirectory()
    test.addCleanup(media.cleanup)
    setting = override_settings(MEDIA_ROOT=media.name)
    setting.enable()
    test.addCleanup(setting.disable)
    documenter = appointment.documenter
    adviser = appointment.source.schedule.team.adviser
    admin = appointment.created_by
    image = BytesIO()
    Image.new('RGB', (120, 30), 'white').save(image, format='PNG')
    for actor in (documenter, adviser, admin):
        actor.e_signature = SimpleUploadedFile(f'sign-{actor.pk}.png', image.getvalue(), content_type='image/png')
        actor.save(update_fields=['e_signature'])
    endpoint = f'/api/defense/minutes/re-demos/{appointment.pk}/'
    test.client.force_authenticate(documenter)
    detail = test.client.get(endpoint).data
    saved = test.client.patch(endpoint, {'decision_draft': {**detail['re_demo_context']['draft'],
        'results': results, 'remarks': remarks}, 'comments': [
            {'id': row['id'], 'comments': 'The panel reviewed the demonstration.'} for row in detail['panelist_comments']]}, format='json')
    test.assertEqual(saved.status_code, 200, saved.data)
    for actor, action in [(documenter, 'submit'), (adviser, 'sign-adviser'), (admin, 'sign-chairman')]:
        test.client.force_authenticate(actor)
        preview = test.client.get(endpoint + 'preview/')
        test.assertEqual(preview.status_code, 200, getattr(preview, 'data', None))
        response = test.client.post(endpoint + action + '/', {'review_token': preview['X-Minutes-Review-Token']}, format='json')
        test.assertEqual(response.status_code, 200, response.data)
    test.client.force_authenticate(documenter)
    appointment.refresh_from_db()
    return test.client.get(f'/api/defense/re-demos/{appointment.pk}/')


@override_settings(PASSWORD_HASHERS=['django.contrib.auth.hashers.MD5PasswordHasher'])
class ReDemoMinutesTests(APITestCase):
    make_team = fixtures.SharedReDemoSchedulingTests.make_team
    save_people = fixtures.SharedReDemoSchedulingTests.save_people
    inputs = fixtures.SharedReDemoSchedulingTests.inputs
    url = fixtures.SharedReDemoSchedulingTests.url

    def setUp(self):
        fixtures.SharedReDemoSchedulingTests.setUp(self)
        media = TemporaryDirectory()
        self.addCleanup(media.cleanup)
        settings = override_settings(MEDIA_ROOT=media.name)
        settings.enable()
        self.addCleanup(settings.disable)
        self.demo = ReDemoAppointment.objects.create(source=self.source, source_revision=self.source.revision,
            requirements=self.source.demo_requirements, scheduled_date=self.original.scheduled_date,
            start_time='09:00', room='302', chair=self.people[0], documenter=self.documenter,
            created_by=self.admin, request_id=uuid.uuid4(), request_digest='fixture')
        self.demo.panelists.set(self.people[:2])
        image = BytesIO()
        Image.new('RGB', (120, 30), 'white').save(image, format='PNG')
        for actor in (self.documenter, self.adviser, self.admin):
            actor.e_signature = SimpleUploadedFile(f'sign-{actor.pk}.png', image.getvalue(), content_type='image/png')
            actor.save(update_fields=['e_signature'])
        self.endpoint = f'/api/defense/minutes/re-demos/{self.demo.pk}/'
        self.client.force_authenticate(self.documenter)
        self.detail = self.client.get(self.endpoint).data

    def save_draft(self, status='satisfied', *, remarks='Panel reviewed the OCR demonstration.'):
        draft = {**self.detail['re_demo_context']['draft'],
            'results': [{'requirement_id': 'ocr', 'status': status}], 'remarks': remarks}
        return self.client.patch(self.endpoint, {'decision_draft': draft,
            'comments': [{'id': row['id'], 'comments': 'The panel reviewed the corrected OCR.'}
                         for row in self.detail['panelist_comments']]}, format='json')

    def sign(self, actor, action, token=None):
        self.client.force_authenticate(actor)
        if token is None:
            preview = self.client.get(self.endpoint + 'preview/')
            self.assertEqual(preview.status_code, 200, getattr(preview, 'data', None))
            token = preview['X-Minutes-Review-Token']
        return self.client.post(self.endpoint + action + '/', {'review_token': token}, format='json')

    def test_only_fully_signed_minutes_apply_results_and_store_pdf(self):
        original_grade = self.grade.panel_score
        self.assertEqual(self.save_draft().status_code, 200)
        self.demo.refresh_from_db()
        self.assertEqual(self.demo.results, [])
        for actor, action, state in [(self.documenter, 'submit', 'submitted'),
                                    (self.adviser, 'sign-adviser', 'adviser_signed')]:
            response = self.sign(actor, action)
            self.assertEqual(response.status_code, 200, response.data)
            self.assertEqual(response.data['status'], state)
            self.demo.refresh_from_db()
            self.assertEqual(self.demo.status, 'scheduled')
            self.assertEqual(len(outstanding(self.source)), 1)
        response = self.sign(self.admin, 'sign-chairman')
        self.assertEqual(response.status_code, 200, response.data)
        self.demo.refresh_from_db()
        self.assertEqual(self.demo.status, 'done')
        self.assertEqual(self.demo.recorded_by_id, self.documenter.pk)
        self.assertEqual(outstanding(self.source), [])
        self.grade.refresh_from_db()
        self.assertEqual(self.grade.panel_score, original_grade)
        self.assertEqual(self.grade.verdict, 'approved_with_revisions')
        self.assertFalse(DefenseMinutes.objects.filter(schedule=self.original).exists())
        pdf = self.client.get(self.endpoint + 'pdf/')
        self.assertEqual(pdf.status_code, 200)
        import pdfplumber
        with pdfplumber.open(BytesIO(pdf.content)) as document:
            text = '\n'.join(page.extract_text() or '' for page in document.pages)
        self.assertIn('Satisfied', text)
        self.assertIn('OCR', text)
        self.assertIn('PANELIST COMMENTS', text)
        saved_pdf = pdf.content
        self.assertEqual(self.client.get(self.endpoint + 'preview/').content, saved_pdf)
        from .requirements import signed_minutes_archive_entries
        archived = next(row for row in signed_minutes_archive_entries() if row['source_id'] == self.detail['id'])
        self.assertEqual(archived['file_url'], self.endpoint + 'pdf/')
        self.assertIn('Re-demo', archived['deliverable_label'])

    def test_needs_work_with_minutes_comments_and_no_extra_remarks_returns_to_scheduling(self):
        response = self.save_draft('needs_work', remarks='')
        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(response.data['re_demo_context']['draft_ready'])
        for actor, action in [(self.documenter, 'submit'), (self.adviser, 'sign-adviser'), (self.admin, 'sign-chairman')]:
            response = self.sign(actor, action)
            self.assertEqual(response.status_code, 200, response.data)
        from defense.redemo.services import team_progress
        self.assertEqual(team_progress(self.source)['outstanding_count'], 1)
        self.assertTrue(team_progress(self.source)['can_schedule'])

    def test_direct_verification_and_panel_edits_cannot_bypass_minutes(self):
        response = self.client.post(f'/api/defense/re-demos/{self.demo.pk}/verify/', {
            'request_id': str(uuid.uuid4()), 'results': [{'requirement_id': 'ocr', 'status': 'satisfied'}]}, format='json')
        self.assertEqual(response.status_code, 400)
        self.client.force_authenticate(self.people[0])
        self.assertEqual(self.client.get(self.endpoint).status_code, 403)
        self.assertEqual(self.client.get(self.endpoint + 'preview/').status_code, 403)
        self.assertEqual(self.save_draft().status_code, 403)
        self.assertEqual(self.sign(self.people[0], 'submit', 'unused').status_code, 403)

    def test_stale_preview_or_changed_appointment_rejects_signatures(self):
        self.assertEqual(self.save_draft().status_code, 200)
        token = self.client.get(self.endpoint + 'preview/')['X-Minutes-Review-Token']
        self.assertEqual(self.save_draft('needs_work').status_code, 200)
        self.assertEqual(self.sign(self.documenter, 'submit', token).status_code, 400)
        self.demo.revision += 1
        self.demo.save(update_fields=['revision'])
        self.assertEqual(self.sign(self.documenter, 'submit').status_code, 400)
        self.assertEqual(DefenseMinutes.objects.get(re_demo=self.demo).status, 'draft')

    def test_incomplete_decision_cannot_be_submitted(self):
        self.assertEqual(self.sign(self.documenter, 'submit').status_code, 400)
        self.assertEqual(self.client.get(self.endpoint + 'pdf/').status_code, 400)

    def test_unsigned_records_are_independent_and_assignment_feed_uses_minutes(self):
        self.assertEqual(self.save_draft().status_code, 200)
        response = self.client.get('/api/defense/minutes/my-assignments/')
        row = next(row for row in response.data if row.get('activity_type') == 're_demo')
        self.assertEqual(row['minutes_status'], 'draft')
        self.assertTrue(row['minutes_has_comments'])
        self.assertTrue(row['uses_minutes'])
        self.assertNotEqual(self.detail['schedule']['activity_type'], 'defense')

    def test_external_participants_keep_distinct_identities_even_with_the_same_name(self):
        from user_management.models import ExternalEvaluator
        guests = [ExternalEvaluator.objects.create(name='External Reviewer') for _ in range(2)]
        self.demo.external_ids = [row.pk for row in guests]
        self.demo.revision += 1
        self.demo.save(update_fields=['external_ids', 'revision'])
        response = self.client.get(self.endpoint)
        rows = [row for row in response.data['panelist_comments'] if row['external_evaluator']]
        self.assertEqual({row['external_evaluator'] for row in rows}, {row.pk for row in guests})
        self.assertEqual(len(rows), 2)
        self.assertEqual(len(self.client.get(self.endpoint).data['panelist_comments']), 4)

    def test_signed_minutes_lock_booking_operations(self):
        from defense.redemo.services import operate
        from django.core.exceptions import ValidationError
        self.assertEqual(self.save_draft().status_code, 200)
        self.assertEqual(self.sign(self.documenter, 'submit').status_code, 200)
        with self.assertRaisesMessage(ValidationError, 'signed minutes'):
            operate(self.demo, actor=self.admin, data={'revision': self.demo.revision,
                'action': 'cancel', 'reason': 'Attempt to replace the reviewed appointment.'})

    def test_optional_panel_feedback_is_private_until_shared_with_minutes(self):
        endpoint = f'/api/defense/re-demos/{self.demo.pk}/'
        self.assertEqual(self.save_draft().status_code, 200)
        preview_token = self.client.get(self.endpoint + 'preview/')['X-Minutes-Review-Token']
        self.client.force_authenticate(self.people[0])
        panel = self.client.get(endpoint).data['appointment']
        self.assertTrue(panel['can_comment'])
        self.assertEqual(panel['my_comment'], '')
        self.assertEqual(panel['results'], [])
        comment = {'review_token': panel['review_token'], 'comment': 'OCR matched all sample labels.'}
        self.assertEqual(self.client.patch(endpoint + 'comment/', comment, format='json').status_code, 200)
        self.assertEqual(self.client.get(endpoint).data['appointment']['my_comment'], comment['comment'])
        self.client.force_authenticate(self.people[1])
        self.assertEqual(self.client.get(endpoint).data['appointment']['my_comment'], '')
        self.client.force_authenticate(self.documenter)
        self.assertEqual(self.client.patch(endpoint + 'comment/', comment, format='json').status_code, 403)
        minutes = self.client.get(self.endpoint).data
        self.assertEqual(minutes['re_demo_context']['panel_feedback'][0]['comment'], comment['comment'])
        self.assertEqual(minutes['re_demo_context']['draft']['results'][0]['status'], 'satisfied')
        self.assertEqual(self.sign(self.documenter, 'submit', preview_token).status_code, 400)
        self.assertEqual(self.sign(self.documenter, 'submit').status_code, 200)
        self.client.force_authenticate(self.people[0])
        self.assertFalse(self.client.get(endpoint).data['appointment']['can_comment'])
        self.assertEqual(self.client.patch(endpoint + 'comment/', comment, format='json').status_code, 400)
        self.demo.refresh_from_db()
        self.assertEqual(self.demo.results, [])

    def test_documenter_must_record_each_panelist_before_signing(self):
        draft = {**self.detail['re_demo_context']['draft'],
            'results': [{'requirement_id': 'ocr', 'status': 'satisfied'}]}
        self.assertEqual(self.client.patch(self.endpoint, {'decision_draft': draft}, format='json').status_code, 200)
        response = self.sign(self.documenter, 'submit')
        self.assertEqual(response.status_code, 400)
        self.assertIn('All panelist comments', response.data['detail'])
        first, second = self.detail['panelist_comments']
        self.assertEqual(self.client.patch(self.endpoint, {
            'comments': [{'id': first['id'], 'comments': 'The panel chair reviewed the demonstration.'},
                         {'id': second['id'], 'comments': '  '}],
        }, format='json').status_code, 200)
        self.assertEqual(self.sign(self.documenter, 'submit').status_code, 400)
        self.assertEqual(self.client.patch(self.endpoint, {
            'comments': [{'id': second['id'], 'comments': 'No further comments from this panelist.'}],
        }, format='json').status_code, 200)
        self.assertEqual(self.sign(self.documenter, 'submit').status_code, 200)

    def test_review_persists_for_each_panelist_without_changing_minutes_or_outcome(self):
        endpoint = f'/api/defense/re-demos/{self.demo.pk}/'
        self.assertEqual(self.save_draft().status_code, 200)
        documenter_token = self.client.get(self.endpoint + 'preview/')['X-Minutes-Review-Token']
        self.client.force_authenticate(self.people[0])
        detail = self.client.get(endpoint).data['appointment']
        self.assertTrue(detail['can_finish_review'])
        request = {'review_token': detail['review_token'], 'comment': ''}
        finished = self.client.post(endpoint + 'review/', request, format='json')
        self.assertEqual(finished.status_code, 200, finished.data)
        reviewed_at = finished.data['appointment']['reviewed_at']
        self.assertIsNotNone(reviewed_at)
        self.assertEqual(self.client.post(endpoint + 'review/', request, format='json')
            .data['appointment']['reviewed_at'], reviewed_at)
        assignments = self.client.get('/api/defense/schedules/panelist-assignments/').data['teams']
        self.assertEqual(next(row for row in assignments if row.get('re_demo_id') == self.demo.pk)
            ['re_demo']['reviewed_at'], reviewed_at)

        self.client.force_authenticate(self.people[1])
        self.assertIsNone(self.client.get(endpoint).data['appointment']['reviewed_at'])
        self.assertEqual(self.client.post(endpoint + 'review/', {'review_token': 'stale'}, format='json').status_code, 400)
        self.assertIsNone(self.client.get(endpoint).data['appointment']['reviewed_at'])
        self.demo.refresh_from_db()
        self.assertEqual(self.demo.panel_feedback, {})
        self.assertEqual(self.demo.results, [])
        self.assertEqual(self.demo.status, 'scheduled')
        self.assertEqual(self.sign(self.documenter, 'submit', documenter_token).status_code, 200)

        self.client.force_authenticate(self.people[1])
        closed = self.client.get(endpoint).data['appointment']
        self.assertTrue(closed['can_finish_review'])
        self.assertFalse(closed['can_comment'])
        self.assertEqual(self.client.post(endpoint + 'review/', {
            'review_token': closed['review_token'], 'comment': 'A late comment',
        }, format='json').status_code, 400)
        self.assertEqual(self.client.post(endpoint + 'review/', {
            'review_token': closed['review_token'],
        }, format='json').status_code, 200)

    def test_review_saves_comment_once_and_requires_an_assigned_panelist(self):
        endpoint = f'/api/defense/re-demos/{self.demo.pk}/'
        self.assertEqual(self.client.post(endpoint + 'review/', {}, format='json').status_code, 403)
        self.client.force_authenticate(self.people[0])
        token = self.client.get(endpoint).data['appointment']['review_token']
        response = self.client.post(endpoint + 'review/', {
            'review_token': token, 'comment': '  The OCR matched the sample.  ',
        }, format='json')
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data['appointment']['my_comment'], 'The OCR matched the sample.')
        self.assertFalse(response.data['appointment']['can_comment'])
        self.assertEqual(self.client.patch(endpoint + 'comment/', {
            'review_token': token, 'comment': 'Different comment',
        }, format='json').status_code, 400)
        self.client.force_authenticate(self.documenter)
        feedback = self.client.get(self.endpoint).data['re_demo_context']['panel_feedback']
        self.assertEqual([row['comment'] for row in feedback], ['The OCR matched the sample.'])

    def test_replacement_panelist_can_open_original_signed_minutes_only(self):
        replacement = self.people[3]
        self.demo.panelists.add(replacement)
        endpoint = f'/api/defense/re-demos/{self.demo.pk}/'
        self.client.force_authenticate(replacement)
        self.assertEqual(self.client.get(endpoint + 'original-minutes/').status_code, 404)
        original = DefenseMinutes.objects.create(schedule=self.original, status='completed',
            defense_date=self.original.scheduled_date, defense_time=self.original.start_time)
        original.pdf_file.save('signed-original.pdf', SimpleUploadedFile('original.pdf', b'%PDF signed original'))
        detail = self.client.get(endpoint).data['appointment']
        self.assertFalse(detail['can_view_minutes'])
        self.assertTrue(detail['can_view_original_signed_minutes'])
        response = self.client.get(endpoint + 'original-minutes/')
        self.assertEqual(response.status_code, 200)
        self.assertEqual(b''.join(response.streaming_content), b'%PDF signed original')
        self.client.force_authenticate(self.documenter)
        self.assertEqual(self.client.get(endpoint + 'original-minutes/').status_code, 403)
