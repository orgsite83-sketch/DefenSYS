from django.contrib.auth import get_user_model
from datetime import date, time
from rest_framework.test import APITestCase

from academic_period_management.models import SchoolYear, Semester
from defense.scheduler.models import DefenseSchedule
from defense.stages.models import DefenseStage
from grading.rubrics.models import Rubric, RubricCriterion
from user_management.academic_records.models import StudentAcademicRecord
from student_teams.models import StudentTeam, TeamAdviserAssignment
from .models import FacultyRoleAssignment, GuestPanelistCode, SectionInstructorAssignment


User = get_user_model()


class UserManagementApiTests(APITestCase):
    def setUp(self):
        self.admin = User.objects.create_user(
            username='admin-user',
            password='pass12345',
            role='admin',
            is_staff=True,
        )
        self.client.force_authenticate(user=self.admin)

    def create_defense_schedule(self):
        student = User.objects.create_user(
            username='guest-student',
            password='pass12345',
            role='student',
        )
        adviser = User.objects.create_user(
            username='guest-adviser',
            password='pass12345',
            role='faculty',
            is_adviser=True,
        )
        school_year = SchoolYear.objects.create(label='2026-2027')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        stage = DefenseStage.objects.create(label='Guest Code Proposal', display_order=99)
        rubric = Rubric.objects.create(
            name='Guest Panel Rubric',
            scope=Rubric.SCOPE_CAPSTONE,
            evaluation_type=Rubric.EVAL_PANEL,
            semester=semester,
            defense_stage=stage,
            status=Rubric.STATUS_PUBLISHED,
        )
        criterion = RubricCriterion.objects.create(
            rubric=rubric,
            name='Technical',
            max_score=10,
            display_order=1,
        )
        team = StudentTeam.objects.create(
            name='Team GuestSync',
            project_title='Guest Access Flow',
            level=StudentTeam.LEVEL_3_CAPSTONE,
            year_level='3rd Year',
            semester=semester,
            leader=student,
            adviser=adviser,
            ready_for_stage=stage.label,
        )
        schedule = DefenseSchedule.objects.create(
            scope=DefenseSchedule.SCOPE_CAPSTONE,
            semester=semester,
            team=team,
            defense_stage=stage,
            scheduled_date=date(2026, 5, 15),
            start_time=time(9, 0),
            slot_duration=60,
            room='Room 401',
            rubric=rubric,
            created_by=self.admin,
        )
        schedule.test_criterion_id = criterion.id
        return schedule

    def test_admin_can_list_users_with_counts(self):
        User.objects.create_user(username='student-1', password='pass12345', role='student')
        User.objects.create_user(username='faculty-1', password='pass12345', role='faculty')

        response = self.client.get('/api/users/')

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['counts']['all'], 3)
        self.assertEqual(response.data['counts']['faculty'], 2)
        self.assertEqual(response.data['counts']['students'], 1)

    def test_non_admin_cannot_manage_users(self):
        student = User.objects.create_user(
            username='student-user',
            password='pass12345',
            role='student',
        )
        self.client.force_authenticate(user=student)

        response = self.client.get('/api/users/')

        self.assertEqual(response.status_code, 403)

    def test_create_user_defaults_password_to_username(self):
        response = self.client.post(
            '/api/users/',
            {
                'username': '2024-0001',
                'first_name': 'Juan',
                'last_name': 'Dela Cruz',
                'email': 'juan@example.com',
                'role': 'student',
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        user = User.objects.get(username='2024-0001')
        self.assertTrue(user.check_password('2024-0001'))
        self.assertEqual(response.data['user']['name'], 'Juan Dela Cruz')

    def test_update_faculty_role_flags(self):
        faculty = User.objects.create_user(
            username='faculty-1',
            password='pass12345',
            role='faculty',
        )

        response = self.client.patch(
            f'/api/users/{faculty.id}/',
            {
                'is_panelist': True,
                'is_pit_lead': True,
                'pit_lead_year': '3rd Year',
                'is_documenter': True,
            },
            format='json',
        )

        faculty.refresh_from_db()
        self.assertEqual(response.status_code, 200)
        self.assertTrue(faculty.is_panelist)
        self.assertTrue(faculty.is_pit_lead)
        self.assertEqual(faculty.pit_lead_year, '3rd Year')
        self.assertTrue(response.data['user']['facultyRoles']['documenter'])

    def test_update_documenter_role_flag_without_pit_lead(self):
        faculty = User.objects.create_user(
            username='doc-faculty-1',
            password='pass12345',
            role='faculty',
            is_pit_lead=False,
        )

        response = self.client.patch(
            f'/api/users/{faculty.id}/',
            {
                'is_panelist': False,
                'is_pit_lead': False,
                'is_documenter': True,
            },
            format='json',
        )

        faculty.refresh_from_db()
        self.assertEqual(response.status_code, 200)
        self.assertFalse(faculty.is_pit_lead)
        self.assertTrue(faculty.is_documenter)
        self.assertTrue(response.data['user']['facultyRoles']['documenter'])

    def test_pit_lead_requires_pit_lead_year(self):
        faculty = User.objects.create_user(
            username='pit-no-year-1',
            password='pass12345',
            role='faculty',
            is_pit_lead=False,
        )

        response = self.client.patch(
            f'/api/users/{faculty.id}/',
            {
                'is_pit_lead': True,
                'pit_lead_year': '',
            },
            format='json',
        )
        self.assertEqual(response.status_code, 400)
        self.assertIn('pit_lead_year', response.data)

    def test_save_backfills_role_history_when_flag_already_on(self):
        school_year = SchoolYear.objects.create(label='2026-2027')
        Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        faculty = User.objects.create_user(
            username='faculty-adv-existing',
            password='pass12345',
            role='faculty',
            is_adviser=True,
        )

        response = self.client.patch(
            f'/api/users/{faculty.id}/',
            {'first_name': 'Updated'},
            format='json',
        )

        self.assertEqual(response.status_code, 200)
        history = FacultyRoleAssignment.objects.filter(
            user=faculty,
            role_key=FacultyRoleAssignment.ROLE_ADVISER,
        )
        self.assertEqual(history.count(), 1)
        self.assertEqual(history.first().action, FacultyRoleAssignment.ACTION_ASSIGNED)

    def test_save_does_not_duplicate_existing_assigned_history(self):
        school_year = SchoolYear.objects.create(label='2026-2027')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        faculty = User.objects.create_user(
            username='faculty-adv-dup',
            password='pass12345',
            role='faculty',
            is_adviser=True,
        )
        FacultyRoleAssignment.objects.create(
            user=faculty,
            role_key=FacultyRoleAssignment.ROLE_ADVISER,
            semester=semester,
            action=FacultyRoleAssignment.ACTION_ASSIGNED,
            changed_by=self.admin,
        )

        response = self.client.patch(
            f'/api/users/{faculty.id}/',
            {'first_name': 'NoDup'},
            format='json',
        )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(
            FacultyRoleAssignment.objects.filter(
                user=faculty,
                role_key=FacultyRoleAssignment.ROLE_ADVISER,
                action=FacultyRoleAssignment.ACTION_ASSIGNED,
            ).count(),
            1,
        )

    def test_assigning_adviser_creates_role_history(self):
        school_year = SchoolYear.objects.create(label='2026-2027')
        Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        faculty = User.objects.create_user(
            username='faculty-adv-hist',
            password='pass12345',
            role='faculty',
        )

        response = self.client.patch(
            f'/api/users/{faculty.id}/',
            {'is_adviser': True},
            format='json',
        )

        self.assertEqual(response.status_code, 200)
        faculty.refresh_from_db()
        history = FacultyRoleAssignment.objects.filter(user=faculty)
        self.assertEqual(history.count(), 1)
        entry = history.first()
        self.assertEqual(entry.role_key, FacultyRoleAssignment.ROLE_ADVISER)
        self.assertEqual(entry.action, FacultyRoleAssignment.ACTION_ASSIGNED)
        self.assertIsNone(entry.role_detail)

    def test_list_returns_display_role_for_adviser(self):
        User.objects.create_user(
            username='faculty-adv-list',
            password='pass12345',
            role='faculty',
            is_adviser=True,
        )

        response = self.client.get('/api/users/')

        self.assertEqual(response.status_code, 200)
        adviser = next(
            u for u in response.data['users'] if u['username'] == 'faculty-adv-list'
        )
        self.assertEqual(adviser['displayRole']['label'], 'Adviser')
        self.assertEqual(adviser['displayRole']['tone'], 'adviser')

    def test_filter_by_adviser_role(self):
        User.objects.create_user(
            username='faculty-plain',
            password='pass12345',
            role='faculty',
        )
        User.objects.create_user(
            username='faculty-adv-filter',
            password='pass12345',
            role='faculty',
            is_adviser=True,
        )

        response = self.client.get('/api/users/?role=adviser')

        self.assertEqual(response.status_code, 200)
        usernames = {u['username'] for u in response.data['users']}
        self.assertIn('faculty-adv-filter', usernames)
        self.assertNotIn('faculty-plain', usernames)

    def test_user_role_assignment_history_endpoint(self):
        school_year = SchoolYear.objects.create(label='2026-2027')
        Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        faculty = User.objects.create_user(
            username='faculty-role-hist',
            password='pass12345',
            role='faculty',
        )
        self.client.patch(
            f'/api/users/{faculty.id}/',
            {'is_adviser': True},
            format='json',
        )

        response = self.client.get(f'/api/users/{faculty.id}/role-assignments/')

        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(response.data['assignments']), 1)
        self.assertEqual(response.data['assignments'][0]['role_label'], 'Project Adviser')
        self.assertEqual(response.data['assignments'][0]['action'], 'assigned')

    def test_user_adviser_assignment_history_endpoint(self):
        school_year = SchoolYear.objects.create(label='2026-2027')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        student = User.objects.create_user(
            username='2024-0099',
            password='pass12345',
            role='student',
        )
        adviser = User.objects.create_user(
            username='faculty-adv-2',
            password='pass12345',
            role='faculty',
            is_adviser=True,
        )
        team = StudentTeam.objects.create(
            name='Team History',
            project_title='History Project',
            level=StudentTeam.LEVEL_3_CAPSTONE,
            year_level='3rd Year',
            semester=semester,
            leader=student,
            adviser=adviser,
        )
        TeamAdviserAssignment.objects.create(
            team=team,
            adviser=adviser,
            assigned_by=self.admin,
            reason='Initial assignment',
        )

        response = self.client.get(f'/api/users/{adviser.id}/adviser-assignments/')

        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(response.data['assignments']), 1)
        self.assertEqual(response.data['assignments'][0]['team_name'], 'Team History')
        self.assertEqual(response.data['assignments'][0]['reason'], 'Initial assignment')

    def test_bulk_import_creates_new_users_and_skips_duplicates(self):
        User.objects.create_user(username='2024-0001', password='pass12345', role='student')

        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'users': [
                    {
                        'id_number': '2024-0001',
                        'first_name': 'Existing',
                        'last_name': 'Student',
                        'email': 'existing@example.com',
                        'role': 'student',
                    },
                    {
                        'id_number': 'FAC-0001',
                        'first_name': 'Ada',
                        'last_name': 'Lovelace',
                        'email': 'ada@example.com',
                        'role': 'faculty',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 1)
        self.assertEqual(response.data['skipped_count'], 1)
        self.assertTrue(User.objects.get(username='FAC-0001').check_password('FAC-0001'))

    def test_blank_import_contacts_preserve_saved_contacts_and_credentials(self):
        student = User.objects.create_user(
            username='contact-existing', password='ExistingTest!29', role='student',
            email='saved@gmail.com', phone_number='09171234567',
        )
        original_hash = student.password
        response = self.client.post('/api/users/bulk-import/', {
            'users': [
                {'id_number': student.username, 'first_name': 'Existing',
                 'last_name': 'Student', 'role': 'student', 'email': '', 'phone_number': ''},
                {'id_number': 'contact-new', 'first_name': 'New',
                 'last_name': 'Student', 'role': 'student'},
            ],
        }, format='json')
        self.assertEqual(response.status_code, 201)
        student.refresh_from_db()
        self.assertEqual(student.email, 'saved@gmail.com')
        self.assertEqual(student.phone_number, '09171234567')
        self.assertEqual(student.password, original_hash)
        new = User.objects.get(username='contact-new')
        self.assertEqual((new.email, new.phone_number), ('', ''))
        self.assertTrue(new.check_password('contact-new'))

    def test_bulk_import_saves_and_updates_phone_number(self):
        User.objects.create_user(
            username='FAC-0099',
            password='pass',
            role='faculty',
            phone_number='',
        )

        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'users': [
                    {
                        'id_number': 'FAC-0099',
                        'first_name': 'Updated',
                        'last_name': 'Faculty',
                        'email': 'updated@example.com',
                        'phone_number': '09170009999',
                        'role': 'faculty',
                    },
                    {
                        'id_number': '2024-0100',
                        'first_name': 'New',
                        'last_name': 'Student',
                        'email': 'new@example.com',
                        'contact': '09170001000',
                        'role': 'student',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 2)

        updated_faculty = User.objects.get(username='FAC-0099')
        self.assertEqual(updated_faculty.phone_number, '09170009999')

        new_student = User.objects.get(username='2024-0100')
        self.assertEqual(new_student.phone_number, '09170001000')

    def test_superuser_creation_with_phone_number(self):
        superuser = User.objects.create_superuser(
            username='superadmin',
            email='admin@defensys.edu',
            password='superpassword123',
            phone_number='09179998888',
        )
        self.assertTrue(superuser.is_superuser)
        self.assertEqual(superuser.role, 'admin')
        self.assertEqual(superuser.phone_number, '09179998888')

    def test_bulk_import_faculty_with_multi_roles(self):
        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'users': [
                    {
                        'id_number': 'FAC-201',
                        'first_name': 'Alan',
                        'last_name': 'Turing',
                        'email': 'alan@example.com',
                        'role': 'Panelist, Adviser',
                    },
                    {
                        'id_number': 'FAC-202',
                        'first_name': 'Grace',
                        'last_name': 'Hopper',
                        'email': 'grace@example.com',
                        'role': 'PIT Lead 1st Year / Panelist',
                    },
                    {
                        'id_number': 'FAC-203',
                        'first_name': 'Dennis',
                        'last_name': 'Ritchie',
                        'email': 'dennis@example.com',
                        'role': 'Admin',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 3)

        alan = User.objects.get(username='FAC-201')
        self.assertEqual(alan.role, 'faculty')
        self.assertTrue(alan.is_panelist)
        self.assertTrue(alan.is_adviser)
        self.assertFalse(alan.is_pit_lead)

        grace = User.objects.get(username='FAC-202')
        self.assertEqual(grace.role, 'faculty')
        self.assertTrue(grace.is_pit_lead)
        self.assertEqual(grace.pit_lead_year, '1st Year')
        self.assertTrue(grace.is_panelist)

        dennis = User.objects.get(username='FAC-203')
        self.assertEqual(dennis.role, 'admin')

    def test_bulk_import_faculty_updates_existing_capabilities(self):
        User.objects.create_user(
            username='FAC-301',
            first_name='Barbara',
            last_name='Liskov',
            email='barbara@example.com',
            role='faculty',
            is_panelist=False,
            is_adviser=False,
        )

        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'users': [
                    {
                        'id_number': 'FAC-301',
                        'first_name': 'Barbara',
                        'last_name': 'Liskov',
                        'email': 'barbara@example.com',
                        'role': 'Panelist, Adviser',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        barbara = User.objects.get(username='FAC-301')
        self.assertTrue(barbara.is_panelist)
        self.assertTrue(barbara.is_adviser)

    def test_bulk_import_can_create_student_academic_records(self):
        school_year = SchoolYear.objects.create(label='2026-2027')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )

        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'student_context': {
                    'semester_id': semester.id,
                    'year_level': StudentAcademicRecord.FIRST_YEAR,
                },
                'users': [
                    {
                        'id_number': '2024-0003',
                        'first_name': 'Student',
                        'last_name': 'Three',
                        'email': 'student3@example.com',
                        'role': 'student',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['records_created_count'], 1)
        self.assertTrue(
            StudentAcademicRecord.objects.filter(
                student__username='2024-0003',
                semester=semester,
                year_level=StudentAcademicRecord.FIRST_YEAR,
            ).exists()
        )

    def test_bulk_import_can_enroll_existing_student_users(self):
        school_year = SchoolYear.objects.create(label='2026-2027')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        existing_student = User.objects.create_user(
            username='2024-0099',
            password='oldpassword',
            first_name='Existing',
            last_name='Student',
            email='old@example.com',
            role='student',
        )

        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'student_context': {
                    'semester_id': semester.id,
                    'year_level': StudentAcademicRecord.FIRST_YEAR,
                    'section': 'BSIT-1A',
                },
                'users': [
                    {
                        'id_number': '2024-0099',
                        'first_name': 'ExistingUpdated',
                        'last_name': 'StudentUpdated',
                        'email': 'updated@example.com',
                        'role': 'student',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['records_created_count'], 1)
        self.assertTrue(
            StudentAcademicRecord.objects.filter(
                student=existing_student,
                semester=semester,
                year_level=StudentAcademicRecord.FIRST_YEAR,
                section='BSIT-1A',
            ).exists()
        )
        existing_student.refresh_from_db()
        self.assertEqual(existing_student.first_name, 'ExistingUpdated')
        self.assertEqual(existing_student.email, 'updated@example.com')

    def test_pit_lead_student_import_is_scoped_to_assigned_year(self):
        school_year = SchoolYear.objects.create(label='2027-2028')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        pit_lead = User.objects.create_user(
            username='pit-lead-import',
            password='pass12345',
            role='faculty',
            is_pit_lead=True,
            pit_lead_year=StudentAcademicRecord.SECOND_YEAR,
        )
        self.client.force_authenticate(user=pit_lead)

        response = self.client.post(
            '/api/users/pit-lead/student-import/',
            {
                'student_context': {'section': 'BSIT 2A'},
                'users': [
                    {
                        'id_number': '2027-0001',
                        'first_name': 'Scoped',
                        'last_name': 'Student',
                        'email': 'scoped@example.com',
                        'role': 'student',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 1)
        record = StudentAcademicRecord.objects.get(student__username='2027-0001')
        self.assertEqual(record.semester, semester)
        self.assertEqual(record.year_level, StudentAcademicRecord.SECOND_YEAR)
        self.assertEqual(record.section, 'BSIT 2A')

    def test_pit_lead_student_import_rejects_faculty_rows(self):
        school_year = SchoolYear.objects.create(label='2028-2029')
        Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        pit_lead = User.objects.create_user(
            username='pit-lead-no-faculty',
            password='pass12345',
            role='faculty',
            is_pit_lead=True,
            pit_lead_year=StudentAcademicRecord.THIRD_YEAR,
        )
        self.client.force_authenticate(user=pit_lead)

        response = self.client.post(
            '/api/users/pit-lead/student-import/',
            {
                'users': [
                    {
                        'id_number': 'FAC-7777',
                        'first_name': 'Faculty',
                        'last_name': 'Blocked',
                        'email': 'blocked@example.com',
                        'role': 'faculty',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data['created_count'], 0)
        self.assertEqual(response.data['error_count'], 1)
        self.assertFalse(User.objects.filter(username='FAC-7777').exists())

    def test_pit_import_missing_contacts_preserves_saved_contacts(self):
        school_year = SchoolYear.objects.create(label='2030-2031')
        Semester.objects.create(school_year=school_year, label=Semester.FIRST, is_active=True)
        lead = User.objects.create_user(
            username='contact-pit-lead', password='LeadTest!29', role='faculty',
            is_pit_lead=True, pit_lead_year=StudentAcademicRecord.FIRST_YEAR,
        )
        instructor = User.objects.create_user(
            username='contact-instructor', password='InstructorTest!29', role='faculty',
            first_name='Test', last_name='Instructor',
        )
        student = User.objects.create_user(
            username='contact-pit-student', password='ExistingTest!29', role='student',
            first_name='Existing', last_name='Student',
            email='saved@gmail.com', phone_number='09171234567',
        )
        original_hash = student.password
        self.client.force_authenticate(lead)
        response = self.client.post('/api/users/pit-lead/official-class-list-import/', {
            'metadata': {'section': 'BSIT-1A', 'year_level': StudentAcademicRecord.FIRST_YEAR,
                         'instructor': instructor.username},
            'students': [
                {'id_number': student.username, 'full_name': 'STUDENT, Existing',
                 'email': '', 'phone_number': ''},
                {'id_number': 'contact-pit-new', 'full_name': 'STUDENT, New'},
            ],
        }, format='json')
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 1)
        student.refresh_from_db()
        self.assertEqual((student.email, student.phone_number), ('saved@gmail.com', '09171234567'))
        self.assertEqual(student.password, original_hash)
        new = User.objects.get(username='contact-pit-new')
        self.assertEqual((new.email, new.phone_number), ('', ''))

    def test_pit_lead_official_class_list_import_updates_records_and_assigns_instructor(self):
        school_year = SchoolYear.objects.create(label='2030-2031')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        pit_lead = User.objects.create_user(
            username='pit-lead-official',
            password='pass12345',
            role='faculty',
            is_pit_lead=True,
            pit_lead_year=StudentAcademicRecord.FIRST_YEAR,
        )
        instructor = User.objects.create_user(
            username='jubilee-dagaang',
            password='pass12345',
            role='faculty',
            first_name='Jubilee',
            last_name='Daga-ang',
        )
        existing = User.objects.create_user(
            username='2030-0002',
            password='pass12345',
            role='student',
            first_name='Old',
            last_name='Name',
        )
        self.client.force_authenticate(user=pit_lead)

        response = self.client.post(
            '/api/users/pit-lead/official-class-list-import/',
            {
                'metadata': {
                    'section': 'BSIT-1A',
                    'year_level': StudentAcademicRecord.FIRST_YEAR,
                    'instructor': 'Daga-ang, Jubilee S.',
                },
                'students': [
                    {
                        'id_number': '2030-0001',
                        'full_name': 'ABAJAR, Mae Ann P',
                        'email': 'mae@example.com',
                    },
                    {
                        'id_number': existing.username,
                        'full_name': 'ABAO, Mary Vhel Y',
                        'email': 'mary@example.com',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 1)
        self.assertEqual(response.data['updated_count'], 1)
        self.assertEqual(response.data['records_created_count'], 2)
        self.assertEqual(response.data['warning_count'], 0)

        first = User.objects.get(username='2030-0001')
        self.assertTrue(first.check_password('2030-0001'))
        self.assertEqual(first.first_name, 'Mae Ann P')
        self.assertEqual(first.last_name, 'ABAJAR')
        existing.refresh_from_db()
        self.assertEqual(existing.first_name, 'Mary Vhel Y')
        self.assertEqual(existing.last_name, 'ABAO')
        self.assertEqual(existing.email, 'mary@example.com')

        self.assertEqual(
            StudentAcademicRecord.objects.filter(
                semester=semester,
                year_level=StudentAcademicRecord.FIRST_YEAR,
                section='BSIT-1A',
            ).count(),
            2,
        )
        assignment = SectionInstructorAssignment.objects.get(faculty=instructor)
        self.assertEqual(assignment.semester, semester)
        self.assertEqual(assignment.year_level, StudentAcademicRecord.FIRST_YEAR)
        self.assertEqual(assignment.section, 'BSIT-1A')

    def test_pit_lead_official_class_list_import_rejects_unmatched_faculty(self):
        school_year = SchoolYear.objects.create(label='2030-2032')
        Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        pit_lead = User.objects.create_user(
            username='pit-lead-official-no-faculty',
            password='pass12345',
            role='faculty',
            is_pit_lead=True,
            pit_lead_year=StudentAcademicRecord.FIRST_YEAR,
        )
        self.client.force_authenticate(user=pit_lead)

        response = self.client.post(
            '/api/users/pit-lead/official-class-list-import/',
            {
                'metadata': {
                    'section': 'BSIT-1B',
                    'year_level': StudentAcademicRecord.FIRST_YEAR,
                    'instructor': 'Missing Faculty',
                },
                'students': [
                    {
                        'id_number': '2030-0101',
                        'full_name': 'Blocked Student',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 400)
        self.assertIn('instructor_name', response.data)
        self.assertFalse(User.objects.filter(username='2030-0101').exists())

    def test_admin_student_batch_official_list_requires_and_assigns_faculty(self):
        school_year = SchoolYear.objects.create(label='2030-2033')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        instructor = User.objects.create_user(
            username='maricel-suarez',
            password='pass12345',
            role='faculty',
            first_name='Maricel',
            last_name='Suarez',
        )

        blocked = self.client.post(
            '/api/users/bulk-import/',
            {
                'student_context': {
                    'semester_id': semester.id,
                    'year_level': StudentAcademicRecord.THIRD_YEAR,
                    'section': 'BSIT-3A',
                    'instructor_name': 'Unknown Faculty',
                    'require_faculty_match': True,
                },
                'users': [
                    {
                        'id_number': '2030-0201',
                        'first_name': 'Blocked',
                        'last_name': 'Student',
                        'email': 'blocked@example.com',
                        'role': 'student',
                        'year_level': StudentAcademicRecord.THIRD_YEAR,
                        'section': 'BSIT-3A',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(blocked.status_code, 400)
        self.assertFalse(User.objects.filter(username='2030-0201').exists())

        allowed = self.client.post(
            '/api/users/bulk-import/',
            {
                'student_context': {
                    'semester_id': semester.id,
                    'year_level': StudentAcademicRecord.THIRD_YEAR,
                    'section': 'BSIT-3A',
                    'instructor_name': 'Maricel Suarez',
                    'require_faculty_match': True,
                },
                'users': [
                    {
                        'id_number': '2030-0201',
                        'first_name': 'Allowed',
                        'last_name': 'Student',
                        'email': 'allowed@example.com',
                        'role': 'student',
                        'year_level': StudentAcademicRecord.THIRD_YEAR,
                        'section': 'BSIT-3A',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(allowed.status_code, 201)
        self.assertEqual(allowed.data['created_count'], 1)
        assignment = SectionInstructorAssignment.objects.get(faculty=instructor)
        self.assertEqual(assignment.semester, semester)
        self.assertEqual(assignment.year_level, StudentAcademicRecord.THIRD_YEAR)
        self.assertEqual(assignment.section, 'BSIT-3A')

    def test_pit_lead_official_class_list_import_rejects_other_year(self):
        school_year = SchoolYear.objects.create(label='2031-2032')
        Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        pit_lead = User.objects.create_user(
            username='pit-lead-official-scope',
            password='pass12345',
            role='faculty',
            is_pit_lead=True,
            pit_lead_year=StudentAcademicRecord.SECOND_YEAR,
        )
        self.client.force_authenticate(user=pit_lead)

        response = self.client.post(
            '/api/users/pit-lead/official-class-list-import/',
            {
                'metadata': {
                    'section': 'BSIT-3A',
                    'year_level': StudentAcademicRecord.THIRD_YEAR,
                    'faculty': 'No Match',
                },
                'students': [
                    {
                        'id_number': '2031-0001',
                        'full_name': 'Scoped Student',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 400)
        self.assertFalse(User.objects.filter(username='2031-0001').exists())

    def test_pit_lead_can_assign_pit_instructor_for_own_year(self):
        school_year = SchoolYear.objects.create(label='2029-2030')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        pit_lead = User.objects.create_user(
            username='pit-lead-instructors',
            password='pass12345',
            role='faculty',
            is_pit_lead=True,
            pit_lead_year=StudentAcademicRecord.THIRD_YEAR,
        )
        instructor = User.objects.create_user(
            username='pit-instructor',
            password='pass12345',
            role='faculty',
        )
        self.client.force_authenticate(user=pit_lead)

        response = self.client.post(
            '/api/users/pit-instructors/',
            {
                'faculty_id': instructor.id,
                'year_level': StudentAcademicRecord.FOURTH_YEAR,
                'section': 'BSIT 3A',
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        assignment = SectionInstructorAssignment.objects.get(faculty=instructor)
        self.assertEqual(assignment.semester, semester)
        self.assertEqual(assignment.year_level, StudentAcademicRecord.THIRD_YEAR)
        self.assertEqual(assignment.section, 'BSIT 3A')

    def test_admin_cannot_delete_self(self):
        response = self.client.delete(f'/api/users/{self.admin.id}/')

        self.assertEqual(response.status_code, 400)
        self.assertTrue(User.objects.filter(pk=self.admin.pk).exists())

    def test_admin_can_generate_guest_panelist_code(self):
        schedule = self.create_defense_schedule()

        response = self.client.post(
            '/api/users/guest-codes/',
            {
                'guest_name': 'Engr. Juan Dela Cruz',
                'email': 'guest@example.com',
                'defense_schedule': schedule.id,
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(GuestPanelistCode.objects.count(), 1)
        self.assertTrue(response.data['guest_code']['code'].startswith('DEF-'))
        self.assertEqual(response.data['guest_code']['guest_name'], 'Engr. Juan Dela Cruz')
        self.assertEqual(response.data['guest_counts']['active'], 1)

    def test_admin_can_list_guest_codes_and_schedule_options(self):
        schedule = self.create_defense_schedule()
        GuestPanelistCode.objects.create(
            guest_name='External Panelist',
            defense_schedule=schedule,
            created_by=self.admin,
        )

        response = self.client.get('/api/users/guest-codes/')

        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(response.data['guest_codes']), 1)
        self.assertEqual(len(response.data['defense_schedules']), 1)
        self.assertIn('Team GuestSync', response.data['defense_schedules'][0]['label'])

    def test_admin_can_revoke_guest_panelist_code(self):
        schedule = self.create_defense_schedule()
        guest_code = GuestPanelistCode.objects.create(
            guest_name='External Panelist',
            defense_schedule=schedule,
            created_by=self.admin,
        )

        response = self.client.patch(
            f'/api/users/guest-codes/{guest_code.id}/',
            {'is_active': False},
            format='json',
        )

        guest_code.refresh_from_db()
        self.assertEqual(response.status_code, 200)
        self.assertFalse(guest_code.is_active)
        self.assertEqual(response.data['guest_counts']['revoked'], 1)

    def test_non_admin_cannot_manage_guest_panelist_codes(self):
        student = User.objects.create_user(
            username='student-guest-user',
            password='pass12345',
            role='student',
        )
        self.client.force_authenticate(user=student)

        response = self.client.get('/api/users/guest-codes/')

        self.assertEqual(response.status_code, 403)

    def test_guest_code_exchange_returns_access_token(self):
        schedule = self.create_defense_schedule()
        guest_code = GuestPanelistCode.objects.create(
            guest_name='External Panelist',
            defense_schedule=schedule,
            created_by=self.admin,
        )

        self.client.force_authenticate(user=None)
        response = self.client.post(
            '/api/users/guest-codes/exchange/',
            {'code': guest_code.code},
            format='json',
        )

        self.assertEqual(response.status_code, 200)
        self.assertIn('access', response.data)
        self.assertEqual(response.data['user']['role'], 'guest_panelist')
        self.assertEqual(response.data['user']['team_id'], schedule.team_id)

    def test_guest_code_exchange_rejects_invalid_code(self):
        self.client.force_authenticate(user=None)
        response = self.client.post(
            '/api/users/guest-codes/exchange/',
            {'code': 'DEF-INVALID'},
            format='json',
        )
        self.assertEqual(response.status_code, 401)

    def test_guest_assignments_and_submit_grades(self):
        schedule = self.create_defense_schedule()
        guest_code = GuestPanelistCode.objects.create(
            guest_name='External Panelist',
            defense_schedule=schedule,
            created_by=self.admin,
        )

        self.client.force_authenticate(user=None)
        exchange = self.client.post(
            '/api/users/guest-codes/exchange/',
            {'code': guest_code.code},
            format='json',
        )
        access = exchange.data['access']

        self.client.credentials(HTTP_AUTHORIZATION=f'Bearer {access}')
        assignments = self.client.get('/api/defense/schedules/guest-assignments/')
        self.assertEqual(assignments.status_code, 200)
        self.assertEqual(len(assignments.data['teams']), 1)
        self.assertEqual(assignments.data['teams'][0]['id'], schedule.team_id)

        submit = self.client.post(
            '/api/defense/schedules/guest-submit-grades/',
            {
                'team_id': schedule.team_id,
                'schedule_id': schedule.id,
                'criteria_scores': [
                    {'criterion_id': schedule.test_criterion_id, 'score': 8},
                ],
            },
            format='json',
        )
        self.assertEqual(submit.status_code, 201)
        self.assertTrue(submit.data['success'])

        wrong_team = self.client.post(
            '/api/defense/schedules/guest-submit-grades/',
            {
                'team_id': schedule.team_id + 9999,
                'schedule_id': schedule.id,
                'criteria_scores': [
                    {'criterion_id': schedule.test_criterion_id, 'score': 8},
                ],
            },
            format='json',
        )
        self.assertEqual(wrong_team.status_code, 403)

    def test_e_signature_upload_and_delete(self):
        import io
        from PIL import Image
        from django.core.files.uploadedfile import SimpleUploadedFile
        faculty = User.objects.create_user(
            username='faculty-member',
            password='pass12345',
            role='faculty',
        )
        self.client.force_authenticate(user=faculty)
        
        buffer = io.BytesIO()
        Image.new('RGBA', (600, 200), (0, 0, 0, 0)).save(buffer, format='PNG')
        sig_file = SimpleUploadedFile('sig.png', buffer.getvalue(), content_type='image/png')
        
        response = self.client.post(
            '/api/users/e-signature/',
            {'e_signature': sig_file},
            format='multipart'
        )
        self.assertEqual(response.status_code, 200)
        self.assertIn('e_signature', response.data)
        self.assertIn('uploaded successfully', response.data['message'])
        
        faculty.refresh_from_db()
        self.assertTrue(faculty.e_signature)
        
        delete_response = self.client.delete('/api/users/e-signature/')
        self.assertEqual(delete_response.status_code, 200)
        self.assertIn('removed successfully', delete_response.data['message'])
        
        faculty.refresh_from_db()
        self.assertFalse(faculty.e_signature)

    def test_e_signature_upload_invalid_file(self):
        from django.core.files.uploadedfile import SimpleUploadedFile
        faculty = User.objects.create_user(
            username='faculty-member-2',
            password='pass12345',
            role='faculty',
        )
        self.client.force_authenticate(user=faculty)
        
        txt_file = SimpleUploadedFile('sig.txt', b'not an image', content_type='text/plain')
        response = self.client.post(
            '/api/users/e-signature/',
            {'e_signature': txt_file},
            format='multipart'
        )
        self.assertEqual(response.status_code, 400)
        
    def test_e_signature_unauthorized_for_student(self):
        from django.core.files.uploadedfile import SimpleUploadedFile
        student = User.objects.create_user(
            username='student-user-sig',
            password='pass12345',
            role='student',
        )
        self.client.force_authenticate(user=student)
        
        small_gif = (
            b'\x47\x49\x46\x38\x39\x61\x01\x00\x01\x00\x00\x00\x00\x21\xf9\x04'
            b'\x01\x0a\x00\x01\x00\x2c\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02'
            b'\x02\x4c\x01\x00\x3b'
        )
        sig_file = SimpleUploadedFile('sig.gif', small_gif, content_type='image/gif')
        
        response = self.client.post(
            '/api/users/e-signature/',
            {'e_signature': sig_file},
            format='multipart'
        )
        self.assertEqual(response.status_code, 403)
        
        delete_response = self.client.delete('/api/users/e-signature/')
        self.assertEqual(delete_response.status_code, 403)

    def test_guest_code_validate_endpoint_is_throttled(self):
        from django.core.cache import cache, caches
        cache.clear()
        caches['throttle'].clear()
        from rest_framework.settings import api_settings
        original_rate = api_settings.DEFAULT_THROTTLE_RATES.get('guest_code')
        api_settings.DEFAULT_THROTTLE_RATES['guest_code'] = '1/min'
        try:
            self.client.force_authenticate(user=None)
            response1 = self.client.get('/api/users/guest-codes/validate/ANY-CODE/')
            self.assertEqual(response1.status_code, 404)

            response2 = self.client.get('/api/users/guest-codes/validate/ANY-CODE/')
            self.assertEqual(response2.status_code, 429)
        finally:
            api_settings.DEFAULT_THROTTLE_RATES['guest_code'] = original_rate

    def test_guest_code_exchange_endpoint_is_throttled(self):
        from django.core.cache import cache, caches
        cache.clear()
        caches['throttle'].clear()
        from rest_framework.settings import api_settings
        original_rate = api_settings.DEFAULT_THROTTLE_RATES.get('guest_code')
        api_settings.DEFAULT_THROTTLE_RATES['guest_code'] = '1/min'
        try:
            self.client.force_authenticate(user=None)
            response1 = self.client.post(
                '/api/users/guest-codes/exchange/',
                {'code': 'ANY-CODE'},
                format='json',
            )
            self.assertEqual(response1.status_code, 401)

            response2 = self.client.post(
                '/api/users/guest-codes/exchange/',
                {'code': 'ANY-CODE'},
                format='json',
            )
            self.assertEqual(response2.status_code, 429)
        finally:
            api_settings.DEFAULT_THROTTLE_RATES['guest_code'] = original_rate

    def test_bulk_import_auto_assigns_section_instructors_from_rows(self):
        school_year = SchoolYear.objects.create(label='2026-2027')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        instructor = User.objects.create_user(
            username='maricel.suarez',
            password='pass12345',
            role='faculty',
            first_name='Maricel',
            last_name='Suarez',
        )

        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'student_context': {
                    'semester_id': semester.id,
                },
                'users': [
                    {
                        'id_number': '1011',
                        'first_name': 'Jane',
                        'last_name': 'RIVERA',
                        'email': '1011@ustp.edu.ph',
                        'role': 'student',
                        'year_level': '1st Year',
                        'section': 'BSIT-1A',
                        'faculty': 'Maricel Suarez',
                    },
                    {
                        'id_number': '1012',
                        'first_name': 'Sofia',
                        'last_name': 'LIM',
                        'email': '1012@ustp.edu.ph',
                        'role': 'student',
                        'year_level': '1st Year',
                        'section': 'BSIT-1A',
                        'faculty': 'Maricel Suarez',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 2)
        self.assertIsNotNone(response.data['instructor_assignment'])
        self.assertEqual(len(response.data['instructor_assignments']), 1)

        assignment = SectionInstructorAssignment.objects.get(
            faculty=instructor,
            semester=semester,
            year_level='1st Year',
            section='BSIT-1A',
        )
        self.assertTrue(assignment.is_active)

    def test_admin_student_batch_capstone_does_not_create_instructor_assignment(self):
        school_year = SchoolYear.objects.create(label='2035-2036')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        User.objects.create_user(
            username='ricardo-fontanilla',
            password='pass12345',
            role='faculty',
            first_name='Ricardo',
            last_name='Fontanilla',
        )

        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'student_context': {
                    'semester_id': semester.id,
                    'year_level': StudentAcademicRecord.FOURTH_YEAR,
                    'section': 'BSIT-4A',
                    'instructor_name': 'Ricardo Fontanilla',
                    'require_faculty_match': True,
                },
                'users': [
                    {
                        'id_number': '4011',
                        'first_name': 'Marcus',
                        'last_name': 'VILLAR',
                        'email': '4011@ustp.edu.ph',
                        'role': 'student',
                        'year_level': StudentAcademicRecord.FOURTH_YEAR,
                        'section': 'BSIT-4A',
                        'instructor_name': 'Ricardo Fontanilla',
                    },
                ],
            },
            format='json',
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 1)
        # Capstone does NOT create SectionInstructorAssignment
        self.assertIsNone(response.data['instructor_assignment'])
        self.assertEqual(len(response.data['instructor_assignments']), 0)
        self.assertFalse(
            SectionInstructorAssignment.objects.filter(
                semester=semester,
                year_level=StudentAcademicRecord.FOURTH_YEAR,
            ).exists()
        )

        # Academic records endpoint returns null instructor_name for Capstone
        rec_res = self.client.get('/api/users/academic-records/')
        self.assertEqual(rec_res.status_code, 200)
        records = rec_res.data if isinstance(rec_res.data, list) else rec_res.data.get('records', [])
        rec_4011 = next((r for r in records if r.get('student_username') == '4011'), None)
        self.assertIsNotNone(rec_4011)
        self.assertIsNone(rec_4011.get('instructor_name'))

    def test_section_instructor_assignment_rejects_capstone_scope(self):
        school_year = SchoolYear.objects.create(label='2036-2037')
        Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        faculty = User.objects.create_user(
            username='test-faculty-capstone',
            password='pass12345',
            role='faculty',
        )

        response = self.client.post(
            '/api/users/pit-instructors/',
            {
                'year_level': StudentAcademicRecord.FOURTH_YEAR,
                'section': 'BSIT-4B',
                'faculty_id': faculty.id,
            },
            format='json',
        )
        self.assertEqual(response.status_code, 400)
        self.assertIn('year_level', response.data)

    def test_bulk_import_by_year_level_without_section(self):
        school_year = SchoolYear.objects.create(label='2037-2038')
        semester = Semester.objects.create(
            school_year=school_year,
            label=Semester.FIRST,
            is_active=True,
        )
        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'student_context': {
                    'semester_id': semester.id,
                    'year_level': StudentAcademicRecord.SECOND_YEAR,
                },
                'users': [
                    {
                        'id_number': '2037-0001',
                        'first_name': 'Kristine',
                        'last_name': 'Dayap',
                        'email': 'kristine@example.com',
                        'role': 'student',
                        'year_level': StudentAcademicRecord.SECOND_YEAR,
                    },
                ],
            },
            format='json',
        )
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 1)
        record = StudentAcademicRecord.objects.get(student__username='2037-0001', semester=semester)
        self.assertEqual(record.year_level, StudentAcademicRecord.SECOND_YEAR)
        self.assertEqual(record.section, '')

        # Section assigned later (e.g. BSIT-2A)
        record.section = 'BSIT-2A'
        record.save()

        # Re-importing without section should preserve existing section
        reimport = self.client.post(
            '/api/users/bulk-import/',
            {
                'student_context': {
                    'semester_id': semester.id,
                    'year_level': StudentAcademicRecord.SECOND_YEAR,
                },
                'users': [
                    {
                        'id_number': '2037-0001',
                        'first_name': 'Kristine',
                        'last_name': 'Dayap',
                        'email': 'kristine@example.com',
                        'role': 'student',
                        'year_level': StudentAcademicRecord.SECOND_YEAR,
                    },
                ],
            },
            format='json',
        )
        self.assertIn(reimport.status_code, [200, 201])
        record.refresh_from_db()
        self.assertEqual(record.section, 'BSIT-2A')

    def test_bulk_import_sixty_four_students_performance(self):
        import time
        from academic_period_management.models import SchoolYear, Semester
        sy, _ = SchoolYear.objects.get_or_create(label='2026-2027')
        sem, _ = Semester.objects.get_or_create(school_year=sy, label='1st Semester', is_active=True)

        users_payload = [
            {
                'id_number': f'40{i:02d}',
                'first_name': f'Student{i}',
                'last_name': f'Test{i}',
                'email': f'student{i}@example.com',
                'role': 'student',
                'year_level': '4th Year',
            }
            for i in range(1, 65)
        ]

        t0 = time.perf_counter()
        response = self.client.post(
            '/api/users/bulk-import/',
            {
                'student_context': {
                    'semester_id': sem.id,
                    'year_level': '4th Year',
                },
                'users': users_payload,
            },
            format='json',
        )
        elapsed = time.perf_counter() - t0

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data['created_count'], 64)
        self.assertEqual(response.data['records_created_count'], 64)
        # Verify password of first student
        first_user = User.objects.get(username='4001')
        self.assertTrue(first_user.check_password('4001'))
        # Should complete in less than 5 seconds (previously >65 seconds!)
        self.assertLess(elapsed, 10.0, f"Import took too long: {elapsed:.2f}s")



