from unittest.mock import patch

from django.contrib.auth import get_user_model
from rest_framework.test import APITestCase

from academic_period_management.models import SchoolYear, Semester
from student_teams.models import StudentTeam, TeamMembership
from user_management.academic_records.models import StudentAcademicRecord as Record

User = get_user_model()
BASE = '/api/users/pit-lead/academic-records/'
ROLLOVER = '/api/dashboards/pit-lead/cohort/'


class PitEnrollmentTests(APITestCase):
    def setUp(self):
        self.lead = User.objects.create_user(username='pit-lead', role='faculty',
                                             is_pit_lead=True, pit_lead_year='2nd Year')
        self.student = User.objects.create_user(username='existing-student', role='student')
        sy = SchoolYear.objects.create(label='2046-2047')
        previous = SchoolYear.objects.create(label='2045-2046')
        self.source = Semester.objects.create(school_year=previous, label=Semester.SECOND)
        self.active = Semester.objects.create(school_year=sy, label=Semester.FIRST, is_active=True)
        self.future = Semester.objects.create(school_year=sy, label=Semester.SECOND)
        self.client.force_authenticate(self.lead)

    def post(self, **changes):
        data = {'student_username': 'new-student', 'first_name': 'New', 'last_name': 'Student',
                'semester_id': self.active.pk, 'year_level': '2nd Year', 'section': 'BSIT-2A'}
        data.update(changes)
        return self.client.post(BASE, data, format='json')

    def source_record(self, **changes):
        data = dict(student=self.student, semester=self.source, year_level='1st Year', section='BSIT-1A')
        data.update(changes)
        return Record.objects.create(**data)

    def preview(self):
        return self.client.get(ROLLOVER + 'rollover-preview/')

    def confirm(self, preview):
        return self.client.post(ROLLOVER + 'rollover/',
                                {'preview_token': preview.data['preview_token']}, format='json')

    def test_single_creates_only_scoped_enrollment_and_preserves_contacts(self):
        response = self.post(email='real@example.com', phone_number='+639171234567')
        self.assertEqual(response.status_code, 201, response.data)
        record = Record.objects.get(student__username='new-student')
        self.assertEqual((record.year_level, record.semester_id), ('2nd Year', self.active.pk))
        self.assertEqual(record.student.email, 'real@example.com')
        self.assertEqual(record.student.phone_number, '+639171234567')

    def test_single_enrolls_existing_student_without_changing_profile_or_password(self):
        password = self.student.password
        response = self.post(student_id=self.student.pk, first_name='Overwritten')
        self.assertEqual(response.status_code, 201, response.data)
        self.student.refresh_from_db()
        self.assertEqual(self.student.first_name, '')
        self.assertEqual(self.student.password, password)

    def test_single_rejects_other_year_and_nonactive_terms_without_creating_accounts(self):
        for changes in ({'year_level': '1st Year'}, {'year_level': '3rd Year'},
                        {'year_level': '4th Year'}, {'semester_id': self.source.pk},
                        {'semester_id': self.future.pk}):
            with self.subTest(changes=changes):
                self.assertEqual(self.post(**changes).status_code, 403)
                self.assertFalse(User.objects.filter(username='new-student').exists())

    def test_invalid_section_rolls_back_account_created_during_validation(self):
        with patch('student_teams.section_years.enrollment_section_issue', return_value='Section belongs to another year.'):
            response = self.post(section='Conflicting section')
        self.assertEqual(response.status_code, 400, response.data)
        self.assertFalse(User.objects.filter(username='new-student').exists())

    def test_single_blocks_staff_inactive_and_conflicting_current_enrollment(self):
        Record.objects.create(student=self.student, semester=self.active, year_level='1st Year')
        for student in (self.student, self.lead):
            self.assertIn(self.post(student_id=student.pk).status_code, (400, 403))
        self.student.academic_records.all().delete()
        self.student.is_active = False
        self.student.save()
        self.assertEqual(self.post(student_id=self.student.pk).status_code, 403)

    def test_single_blocks_other_year_teams_even_without_enrollment(self):
        team = StudentTeam.objects.create(name='Other', level=StudentTeam.LEVEL_1_PIT,
                                         year_level='1st Year', semester=self.active, leader=self.student)
        TeamMembership.objects.create(team=team, student=self.student)
        self.assertEqual(self.post(student_id=self.student.pk).status_code, 403)

    def test_single_rejects_year_and_term_regression(self):
        for semester, year in ((self.source, '3rd Year'), (self.future, '2nd Year')):
            record = self.source_record(semester=semester, year_level=year)
            self.assertEqual(self.post(student_id=self.student.pk).status_code, 403)
            record.delete()

    def test_single_duplicate_is_rejected_without_second_record(self):
        self.assertEqual(self.post(student_id=self.student.pk).status_code, 201)
        self.assertEqual(self.post(student_id=self.student.pk).status_code, 400)
        self.assertEqual(Record.objects.filter(student=self.student).count(), 1)

    def test_options_never_return_another_current_year_or_staff(self):
        own = Record.objects.create(student=self.student, semester=self.active, year_level='2nd Year')
        other = User.objects.create_user(username='other-year', role='student')
        Record.objects.create(student=other, semester=self.active, year_level='1st Year')
        response = self.client.get(BASE, {'year_level': '1st Year', 'term_context': 'history'})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['records'], [])
        response = self.client.get(BASE)
        self.assertEqual([r['id'] for r in response.data['records']], [own.pk])
        self.assertEqual([s['id'] for s in response.data['students']], [self.student.pk])
        self.assertEqual(response.data['counts']['all'], 1)

    def test_section_preview_is_scoped_read_only_and_uses_existing_defaults(self):
        data = {'semester_id': self.active.pk,
                'students': [{'id_number': 'new-student', 'year_level': '2nd Year', 'section': 'BSIT-2A'}]}
        response = self.client.post(BASE + 'section-preview/', data, format='json')
        self.assertEqual(response.status_code, 200, response.data)
        self.assertFalse(response.data['sections'][0]['blocking'])
        self.assertFalse(User.objects.filter(username='new-student').exists())
        data['students'][0]['year_level'] = '1st Year'
        self.assertEqual(self.client.post(BASE + 'section-preview/', data, format='json').status_code, 403)
        data['students'][0]['year_level'] = '2nd Year'
        data['semester_id'] = self.future.pk
        self.assertEqual(self.client.post(BASE + 'section-preview/', data, format='json').status_code, 403)

    def test_batch_rejects_forged_context_and_out_of_scope_rows(self):
        data = {'users': [{'id_number': 'import-student', 'first_name': 'Import', 'last_name': 'Student',
                           'role': 'student', 'year_level': '1st Year'}],
                'student_context': {'semester_id': self.active.pk}}
        response = self.client.post('/api/users/pit-lead/student-import/', data, format='json')
        self.assertEqual(response.data['error_count'], 1)
        self.assertFalse(User.objects.filter(username='import-student').exists())
        data['users'][0]['year_level'] = '2nd Year'
        data['student_context']['semester_id'] = self.future.pk
        self.assertEqual(self.client.post('/api/users/pit-lead/student-import/', data, format='json').status_code, 403)

    def test_batch_and_preview_succeed_for_assigned_year(self):
        data = {'users': [{'id_number': 'import-student', 'first_name': 'Import', 'last_name': 'Student',
                           'role': 'student', 'year_level': '2nd Year', 'section': 'BSIT-2A'}],
                'student_context': {'semester_id': self.active.pk}}
        response = self.client.post('/api/users/pit-lead/student-import/', data, format='json')
        self.assertEqual(response.status_code, 201, response.data)
        self.assertEqual(Record.objects.get(student__username='import-student').year_level, '2nd Year')

    def test_rollover_into_own_year_is_reviewed_idempotent_and_preserves_history(self):
        source = self.source_record()
        preview = self.preview()
        self.assertEqual(preview.status_code, 200, preview.data)
        self.assertEqual(preview.data['target_semester']['id'], self.active.pk)
        self.assertEqual(preview.data['target_year_level'], '2nd Year')
        self.assertEqual(preview.data['counts']['will_create'], 1)
        self.assertEqual(Record.objects.count(), 1)
        response = self.confirm(preview)
        self.assertEqual(response.status_code, 201, response.data)
        target = Record.objects.get(student=self.student, semester=self.active)
        self.assertEqual(target.rolled_from_id, source.pk)
        self.assertEqual(target.year_level, '2nd Year')
        self.assertEqual(target.section, '')  # Never carry a 1st Year section into 2nd Year.
        self.assertEqual(self.confirm(preview).data['skipped_count'], 1)
        self.assertEqual(Record.objects.count(), 2)

    def test_rollover_excludes_students_destined_for_another_year(self):
        self.source_record(year_level='2nd Year')
        preview = self.preview()
        self.assertEqual(preview.data['rows'], [])
        self.assertEqual(self.confirm(preview).data['created_count'], 0)
        self.assertEqual(Record.objects.count(), 1)

    def test_rollover_rejects_missing_tampered_expired_or_another_actors_preview(self):
        self.source_record()
        preview = self.preview()
        self.assertEqual(self.client.post(ROLLOVER + 'rollover/', {}, format='json').status_code, 400)
        for malformed in ([], {}, 123):
            self.assertEqual(self.client.post(ROLLOVER + 'rollover/', {'preview_token': malformed}, format='json').status_code, 400)
        original = preview.data['preview_token']
        preview.data['preview_token'] += 'tampered'
        self.assertEqual(self.confirm(preview).status_code, 400)
        preview.data['preview_token'] = original
        with patch('django.core.signing.time.time', return_value=10**12):
            self.assertEqual(self.confirm(preview).status_code, 400)
        other_lead = User.objects.create_user(username='other-lead', role='faculty', is_pit_lead=True, pit_lead_year='2nd Year')
        self.client.force_authenticate(other_lead)
        self.assertEqual(self.confirm(preview).status_code, 403)
        self.assertEqual(Record.objects.count(), 1)

    def test_rollover_rechecks_active_term_assignment_and_latest_history(self):
        self.source_record()
        preview = self.preview()
        self.lead.pit_lead_year = '1st Year'
        self.lead.save()
        self.assertEqual(self.confirm(preview).status_code, 403)
        self.lead.pit_lead_year = '2nd Year'
        self.lead.save()
        Record.objects.create(student=self.student, semester=self.future, year_level='3rd Year')
        self.assertEqual(self.confirm(preview).status_code, 403)
        self.assertFalse(Record.objects.filter(semester=self.active).exists())

    def test_rollover_rejects_preview_after_active_term_changes(self):
        self.source_record()
        preview = self.preview()
        self.active.is_active = False
        self.active.save()
        self.future.is_active = True
        self.future.save()
        self.assertEqual(self.confirm(preview).status_code, 403)
        self.assertEqual(Record.objects.count(), 1)

    def test_rollover_within_assigned_year_keeps_its_section(self):
        self.active.is_active = False
        self.active.save()
        self.future.is_active = True
        self.future.save()
        source = self.source_record(semester=self.active, year_level='2nd Year', section='BSIT-2A')
        preview = self.preview()
        self.assertEqual(preview.data['counts']['will_create'], 1)
        self.assertEqual(self.confirm(preview).status_code, 201)
        target = Record.objects.get(student=self.student, semester=self.future)
        self.assertEqual((target.section, target.rolled_from_id), ('BSIT-2A', source.pk))

    def test_rollover_rejects_changed_source_and_writes_no_partial_batch(self):
        source = self.source_record()
        second = User.objects.create_user(username='second-source', role='student')
        Record.objects.create(student=second, semester=self.source, year_level='1st Year')
        preview = self.preview()
        source.section = 'Changed after preview'
        source.save()
        self.assertEqual(self.confirm(preview).status_code, 400)
        self.assertFalse(Record.objects.filter(semester=self.active).exists())

    def test_capstone_destinations_are_admin_only_for_every_pit_action(self):
        self.lead.pit_lead_year = '3rd Year'
        self.lead.save()
        self.active.is_active = False
        self.active.save()
        self.future.is_active = True
        self.future.save()
        for url, data in ((BASE, None), (BASE, {'year_level': '3rd Year', 'semester_id': self.future.pk}),
                          (BASE + 'section-preview/', {'semester_id': self.future.pk, 'students': []}),
                          (ROLLOVER + 'rollover-preview/', None), (ROLLOVER + 'rollover/', {}),
                          ('/api/users/pit-lead/student-import/', {'users': []})):
            with self.subTest(url=url):
                response = self.client.get(url) if data is None else self.client.post(url, data, format='json')
                self.assertEqual(response.status_code, 403, response.data)

    def test_ordinary_faculty_and_unassigned_leads_cannot_use_pit_endpoints(self):
        for flag, year in ((False, '2nd Year'), (True, '')):
            self.lead.is_pit_lead, self.lead.pit_lead_year = flag, year
            self.lead.save()
            self.assertEqual(self.client.get(BASE).status_code, 403)
            self.assertEqual(self.post().status_code, 403)
            self.assertEqual(self.preview().status_code, 403)

    def test_no_active_term_blocks_enrollment_without_orphan_accounts(self):
        self.active.is_active = False
        self.active.save()
        self.assertEqual(self.client.get(BASE).status_code, 403)
        self.assertEqual(self.post().status_code, 403)
        self.assertEqual(self.preview().status_code, 403)
        self.assertFalse(User.objects.filter(username='new-student').exists())

    def test_admin_endpoints_remain_closed_to_pit_leads(self):
        self.assertEqual(self.client.get('/api/users/').status_code, 403)
        self.assertEqual(self.client.get('/api/users/academic-records/').status_code, 403)
        self.assertEqual(self.client.post('/api/users/bulk-import/', {'users': []}, format='json').status_code, 403)
