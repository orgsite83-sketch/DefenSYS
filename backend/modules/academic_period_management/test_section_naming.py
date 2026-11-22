from unittest.mock import patch

from django.contrib.auth import get_user_model
from rest_framework.exceptions import ValidationError
from rest_framework.test import APITestCase

from .models import SchoolYear, Semester, SectionNamingPattern
from .section_naming import SectionResolver, DEFAULT_PATTERN, normalize_import_sections
from student_teams.models import SectionAssignment
from user_management.models import SectionInstructorAssignment
from user_management.academic_records.models import StudentAcademicRecord

User = get_user_model()


class SectionNamingTests(APITestCase):
    @classmethod
    def setUpTestData(cls):
        cls.admin = User.objects.create_user(username='naming-admin', role='admin')
        cls.lead = User.objects.create_user(username='naming-lead', role='faculty',
            is_pit_lead=True, pit_lead_year='1st Year')
        cls.instructor = User.objects.create_user(username='naming-instructor', role='faculty')
        cls.student = User.objects.create_user(username='naming-student', role='student',
            first_name='Ana', last_name='Reyes')
        year = SchoolYear.objects.create(label='2026-2027')
        cls.term = Semester.objects.create(school_year=year, label=Semester.FIRST, is_active=True)
        cls.history = Semester.objects.create(school_year=year, label=Semester.SECOND)

    def setUp(self):
        self.client.force_authenticate(self.admin)

    def url(self, year='1st Year', **params):
        from urllib.parse import urlencode
        return '/api/academic-periods/section-naming/?' + urlencode({'year_level': year, **params})

    def save(self, pattern='IT-{year}-{section}', scope='year', expected=None, **extra):
        return self.client.patch(self.url(), {'pattern': pattern, 'scope': scope,
            'expected_pattern': expected, 'semester_id': self.term.pk, **extra}, format='json')

    def test_default_is_read_only_and_year_is_derived_for_every_scope(self):
        for year, number in [('1st Year', 1), ('2nd Year', 2), ('3rd Year', 3), ('4th Year', 4)]:
            response = self.client.get(self.url(year))
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.data['default_section'], f'BSIT-{number}A')
            self.assertEqual(response.data['pattern'], DEFAULT_PATTERN)
        self.assertFalse(SectionNamingPattern.objects.exists())
        self.assertFalse(SectionAssignment.objects.exists())
        self.assertFalse(SectionInstructorAssignment.objects.exists())

    def test_existing_unassigned_sections_are_preferred_and_occupied_names_are_not_generated(self):
        SectionAssignment.objects.create(semester=self.term, year_level='1st Year', section='BSIT-1B')
        SectionInstructorAssignment.objects.create(faculty=self.instructor, semester=self.term,
            year_level='1st Year', section='BSIT-1A')
        data = self.client.get(self.url()).data
        self.assertEqual(data['default_section'], 'BSIT-1B')
        self.assertEqual(data['assigned_sections'], ['BSIT-1A'])
        self.assertNotIn('BSIT-1A', data['generated_sections'])
        self.assertNotIn('BSIT-1B', data['generated_sections'])

    def test_suffix_continues_after_z(self):
        SectionAssignment.objects.bulk_create([SectionAssignment(semester=self.term,
            year_level='1st Year', section=f'BSIT-1{chr(65 + i)}') for i in range(26)])
        self.assertEqual(self.client.get(self.url()).data['generated_sections'], ['BSIT-1AA'])

    def test_scoped_override_school_default_and_reset_preserve_existing_sections(self):
        official = SectionAssignment.objects.create(semester=self.term, year_level='1st Year', section='BSIT-1A')
        self.client.force_authenticate(self.lead)
        response = self.save('it-{year}-{section}')
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data['preview'], ['IT-1-A', 'IT-1-B', 'IT-1-C'])
        official.refresh_from_db()
        self.assertEqual(official.section, 'BSIT-1A')
        self.assertEqual(self.save(scope='school', expected=DEFAULT_PATTERN).status_code, 403)
        self.assertEqual(self.client.patch(self.url('2nd Year'), {'pattern': DEFAULT_PATTERN}, format='json').status_code, 403)
        self.client.force_authenticate(self.admin)
        self.assertEqual(self.save('CS{year}{section}', scope='school', expected=DEFAULT_PATTERN).status_code, 200)
        self.assertEqual(self.client.get(self.url('4th Year')).data['preview'][0], 'CS4A')
        self.assertEqual(self.client.get(self.url()).data['pattern'], 'IT-{year}-{section}')
        self.assertEqual(self.save(expected='IT-{year}-{section}', reset=True).status_code, 200)
        self.assertEqual(self.client.get(self.url()).data['pattern'], 'CS{year}{section}')

    def test_invalid_and_stale_patterns_do_not_write(self):
        for pattern in ['BSIT-1A', '{year}{section}{section}', '{bad}{year}{section}', '<b>{year}{section}', 'X' * 80 + '{year}{section}']:
            self.assertEqual(self.save(pattern).status_code, 400)
        self.assertFalse(SectionNamingPattern.objects.exists())
        self.assertEqual(self.save().status_code, 200)
        self.assertEqual(self.save(expected='stale').status_code, 400)
        self.assertEqual(self.save(expected='IT-{year}-{section}', semester_id=self.history.pk).status_code, 400)

    def test_history_and_instructor_scope_and_student_denial(self):
        self.assertFalse(self.client.get(self.url(semester_id=self.history.pk)).data['can_edit'])
        self.client.force_authenticate(self.student)
        self.assertEqual(self.client.get(self.url()).status_code, 403)
        self.assertEqual(self.save().status_code, 403)
        self.client.force_authenticate(self.instructor)
        self.assertEqual(self.client.get(self.url()).status_code, 403)
        SectionInstructorAssignment.objects.create(faculty=self.instructor, semester=self.term,
            year_level='1st Year', section='Official A')
        data = self.client.get(self.url()).data
        self.assertEqual(data['existing_sections'], ['Official A'])
        self.assertEqual(data['generated_sections'], [])
        self.assertFalse(data['can_edit'])

    def test_audit_failure_rolls_back_pattern(self):
        with patch('academic_period_management.section_naming_views.log_high_impact_action', side_effect=RuntimeError('audit unavailable')):
            self.client.raise_request_exception = False
            self.assertEqual(self.save().status_code, 500)
        self.assertFalse(SectionNamingPattern.objects.exists())

    def test_case_spacing_and_unicode_hyphens_match_existing_official_spelling(self):
        SectionAssignment.objects.create(semester=self.term, year_level='1st Year', section='BSIT 1a')
        resolver = SectionResolver(self.term.pk)
        for label in ['bsit-1a', ' BSIT - 1 A ', 'bsit\u20111a', 'bsit\u00a0 1a']:
            self.assertEqual(resolver.resolve(label, '1st Year'), 'BSIT 1a')
        self.assertEqual(resolver.resolve('bsit-1b', '1st Year'), 'BSIT-1B')
        self.assertEqual(resolver.resolve('Official / Evening', '1st Year'), 'Official / Evening')
        self.assertEqual(resolver.resolve('official / evening', '1st Year'), 'Official / Evening')
        self.assertEqual(resolver.resolve('BSIT-1C', '1st Year'), 'BSIT-1C')

    def test_ambiguous_labels_are_not_silently_merged(self):
        for label in ['BSIT-1A', 'BSIT 1a']:
            SectionAssignment.objects.create(semester=self.term, year_level='1st Year', section=label)
        resolver = SectionResolver(self.term.pk)
        with self.assertRaises(ValidationError):
            resolver.resolve('bsit - 1 a', '1st Year')
        self.assertEqual(resolver.resolve('BSIT-1A', '1st Year'), 'BSIT-1A')

    def test_manual_assignment_accepts_formats_and_blocks_duplicate_owner_and_arbitrary_new_name(self):
        self.client.force_authenticate(self.lead)
        payload = {'faculty_id': self.instructor.pk, 'section': 'bsit - 1 a'}
        url = '/api/users/pit-instructors/'
        response = self.client.post(url, payload, format='json')
        self.assertEqual(response.status_code, 201, response.data)
        self.assertEqual(response.data['assignment']['section'], 'BSIT-1A')
        response = self.client.post(url, {**payload, 'faculty_id': self.admin.pk}, format='json')
        self.assertEqual(response.status_code, 400)
        self.assertEqual(SectionInstructorAssignment.objects.filter(is_active=True).count(), 1)
        self.assertEqual(self.client.post(url, {**payload, 'section': 'Whatever'}, format='json').status_code, 400)

    def test_custom_pattern_matching_and_import_metadata_grouping(self):
        SectionNamingPattern.objects.create(year_level='1st Year', pattern='IT-{year}-{section}')
        resolver = SectionResolver(self.term.pk)
        self.assertEqual(resolver.resolve('it - 1 - a', '1st Year', require_pattern=True), 'IT-1-A')
        with self.assertRaises(ValidationError):
            resolver.resolve('IT-2-A', '1st Year', require_pattern=True)
        rows, section = normalize_import_sections([{'section': 'bsit 1a', 'year_level': '1st Year'},
            {'section': 'BSIT-1A', 'year_level': '1st Year'}], self.term, section='bsit - 1 a', year='1st Year')
        self.assertEqual(section, 'BSIT-1A')
        self.assertEqual([r['section'] for r in rows], ['BSIT-1A', 'BSIT-1A'])

    def test_enrollment_preview_and_commit_match_existing_official_section(self):
        StudentAcademicRecord.objects.create(student=self.student, semester=self.term,
            year_level='1st Year', section='BSIT 1a')
        row = {'id_number': self.student.username, 'first_name': 'Ana', 'last_name': 'Reyes',
            'year_level': '1st Year', 'section': 'bsit-1a', 'role': 'student'}
        response = self.client.post('/api/users/academic-records/section-preview/', {
            'semester_id': self.term.pk, 'unified_enrollment': True, 'students': [row]}, format='json')
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data['sections'][0]['section'], 'BSIT 1a')
        self.assertEqual(response.data['sections'][0]['status_code'], 'already_enrolled')
        response = self.client.post('/api/users/bulk-import/', {'users': [row], 'student_context': {
            'semester_id': self.term.pk, 'unified_enrollment': True}}, format='json')
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(StudentAcademicRecord.objects.get(student=self.student, semester=self.term).section, 'BSIT 1a')

    def test_custom_pattern_carries_suffix_into_the_target_year(self):
        from student_teams.continuation_sections import progressed_section
        SectionNamingPattern.objects.create(year_level='', pattern='IT-{year}-{section}')
        self.assertEqual(progressed_section('IT-3-AA', '3rd Year'), 'IT-4-AA')
        self.assertEqual(progressed_section('BSIT-3B', '3rd Year'), 'IT-4-B')
        self.assertEqual(progressed_section('IT-2-A', '3rd Year'), '')

    def test_prepared_team_import_keeps_canonical_section_and_setup_keys_through_commit(self):
        from student_teams.formation_workspace import open_preview
        from student_teams.models import StudentTeam
        StudentAcademicRecord.objects.create(student=self.student, semester=self.term,
            year_level='1st Year', section='BSIT 1a')
        data = {'level': '1st Year PIT', 'section': 'bsit - 1 a',
            'teams': [{'team_name': 'Naming import', 'section': 'bsit-1a',
                'member_ids': [self.student.username], 'leader_id': self.student.username}],
            'project_setups': {'bsit-1a': {'architecture': 'independent'}}}
        response = self.client.post('/api/teams/generation/import/', data, format='json')
        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(response.data['ready'], response.data)
        token = response.data['preview_token']
        sealed = open_preview(self.admin, token, 'teams')
        self.assertEqual(list(sealed['data']['project_setups']), ['BSIT 1a'])
        response = self.client.post('/api/teams/generation/import/create/', {'preview_token': token}, format='json')
        self.assertEqual(response.status_code, 201, response.data)
        self.assertEqual(StudentTeam.objects.get(name='Naming import').section, 'BSIT 1a')
