import logging
from authentication_access_control.signature_images import SignatureImageField
import re

from django.contrib.auth import get_user_model
from django.db import transaction
from django.db.models import Count, Prefetch, ProtectedError, Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers, status
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView
from defensys_backend.throttling import SharedAnonRateThrottle
from authentication_access_control.token_revocation import revoke_refresh_tokens

from academic_period_management.models import Semester
from defense.scheduler.models import DefenseSchedule
from user_management.academic_records.models import StudentAcademicRecord
from authentication_access_control.audit import log_high_impact_action
from authentication_access_control.guest_tokens import (
    create_guest_access_token,
    get_guest_code_or_none,
    guest_user_payload,
)
from authentication_access_control.models import SystemAuditLog
from .models import FacultyRoleAssignment, GuestPanelistCode, SectionInstructorAssignment
from .permissions import IsFacultyRole, IsPitLead, IsPitLeadOrAdmin, IsSystemAdmin
from .pit_import_scope import require_pit_import_scope, locked_student_for_pit_import
from rest_framework.exceptions import PermissionDenied, ValidationError
from student_teams.models import TeamAdviserAssignment
from student_teams.serializers import TeamAdviserAssignmentSerializer

from .serializers import (
    BulkUserRowSerializer,
    DefenseScheduleOptionSerializer,
    FacultyRoleAssignmentSerializer,
    GuestPanelistCodeCreateSerializer,
    GuestPanelistCodeSerializer,
    ManagedUserSerializer,
    OfficialClassListStudentSerializer,
    SectionInstructorAssignmentSerializer,
)


logger = logging.getLogger(__name__)
User = get_user_model()


def user_counts():
    return User.objects.aggregate(
        all=Count('pk'),
        admins=Count('pk', filter=Q(role='admin')),
        faculty=Count('pk', filter=Q(role__in=['faculty', 'admin'])),
        students=Count('pk', filter=Q(role='student')),
        active=Count('pk', filter=Q(is_active=True)),
        advisers=Count('pk', filter=Q(role__in=['faculty', 'admin'], is_adviser=True)),
        panelists=Count('pk', filter=Q(role__in=['faculty', 'admin'], is_panelist=True)),
    )


def guest_code_counts():
    return {
        'total': GuestPanelistCode.objects.count(),
        'active': GuestPanelistCode.objects.filter(is_active=True).count(),
        'revoked': GuestPanelistCode.objects.filter(is_active=False).count(),
    }


def guest_codes_queryset():
    return GuestPanelistCode.objects.select_related(
        'defense_schedule',
        'defense_schedule__semester',
        'defense_schedule__semester__school_year',
        'defense_schedule__team',
        'defense_schedule__defense_stage',
        'created_by',
    )


def guest_schedule_options_queryset():
    return (
        DefenseSchedule.objects.select_related(
            'semester',
            'semester__school_year',
            'team',
            'defense_stage',
        )
        .exclude(status__in=[DefenseSchedule.STATUS_CANCELLED, DefenseSchedule.STATUS_ARCHIVED])
        .order_by('-scheduled_date', '-start_time', 'team__name')
    )


def guest_codes_payload():
    codes = guest_codes_queryset()
    schedules = guest_schedule_options_queryset()
    return {
        'guest_codes': GuestPanelistCodeSerializer(codes, many=True).data,
        'defense_schedules': DefenseScheduleOptionSerializer(schedules, many=True).data,
        'guest_counts': guest_code_counts(),
    }


class UserListCreateView(APIView):
    permission_classes = [IsSystemAdmin]

    def get(self, request):
        users = User.objects.all().order_by('username')
        search = request.query_params.get('search', '').strip()
        role = request.query_params.get('role', '').strip()

        if search:
            users = users.filter(
                Q(username__icontains=search)
                | Q(first_name__icontains=search)
                | Q(last_name__icontains=search)
                | Q(email__icontains=search)
            )

        if role == 'faculty':
            users = users.filter(role__in=['faculty', 'admin'])
        elif role == 'panelist':
            users = users.filter(role__in=['faculty', 'admin'], is_panelist=True)
        elif role == 'pit_lead':
            users = users.filter(role__in=['faculty', 'admin'], is_pit_lead=True)
        elif role == 'adviser':
            users = users.filter(role__in=['faculty', 'admin'], is_adviser=True)
        elif role == 'documenter':
            users = users.filter(role__in=['faculty', 'admin'], is_documenter=True)
        elif role == 'pit_instructor':
            active_sem = _active_semester()
            instructor_qs = SectionInstructorAssignment.objects.filter(is_active=True)
            if active_sem:
                instructor_qs = instructor_qs.filter(semester=active_sem)
            instructor_ids = instructor_qs.values_list('faculty_id', flat=True)
        elif role in dict(User.ROLE_CHOICES):
            users = users.filter(role=role)

        users = users.prefetch_related(
            'team_memberships',
            'academic_records',
            'academic_records__semester',
            'academic_records__semester__school_year',
            Prefetch(
                'section_instructor_assignments',
                queryset=SectionInstructorAssignment.objects.filter(is_active=True)
                .select_related('semester__school_year'),
            ),
        )

        return Response({
            'users': ManagedUserSerializer(
                users, many=True, context={'request': request}
            ).data,
            'counts': user_counts(),
        })

    def post(self, request):
        serializer = ManagedUserSerializer(
            data=request.data, context={'request': request}
        )
        serializer.is_valid(raise_exception=True)
        user = serializer.save()

        return Response(
            {'user': ManagedUserSerializer(user).data, 'counts': user_counts()},
            status=status.HTTP_201_CREATED,
        )


class UserDetailView(APIView):
    permission_classes = [IsSystemAdmin]

    def get_object(self, user_id):
        return get_object_or_404(User, pk=user_id)

    def get(self, request, user_id):
        user = self.get_object(user_id)
        return Response({
            'user': ManagedUserSerializer(user, context={'request': request}).data,
        })

    def patch(self, request, user_id):
        user = self.get_object(user_id)
        serializer = ManagedUserSerializer(
            user, data=request.data, partial=True, context={'request': request}
        )
        serializer.is_valid(raise_exception=True)
        user = serializer.save()

        return Response({
            'user': ManagedUserSerializer(user, context={'request': request}).data,
            'counts': user_counts(),
        })

    def delete(self, request, user_id):
        user = self.get_object(user_id)
        if user.pk == request.user.pk:
            return Response(
                {'detail': 'You cannot delete your own administrator account.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        username = user.username
        full_name = user.get_full_name() or username

        try:
            with transaction.atomic():
                log_high_impact_action(
                    category=SystemAuditLog.CATEGORY_USER_MANAGEMENT,
                    action='user.delete',
                    target=user,
                    target_type='User',
                    target_id=str(user.pk),
                    reason=f"Deleted user account {username} ({full_name})",
                    old_values={'username': username, 'role': user.role, 'email': user.email},
                    request=request,
                )
                user.delete()
        except ProtectedError:
            from student_teams.models import StudentTeam
            led_teams = list(StudentTeam.objects.filter(leader_id=user_id).values_list('name', flat=True))
            if led_teams:
                teams_str = ', '.join(led_teams[:3])
                return Response(
                    {
                        'detail': f'Cannot delete user "{username}" because they are currently designated as the Team Leader for: {teams_str}. Please reassign team leadership or remove the team before deleting this account.'
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )
            return Response(
                {
                    'detail': f'Cannot delete user "{username}" because they are linked to active protected records in the system.'
                },
                status=status.HTTP_400_BAD_REQUEST,
            )
        except Exception as e:
            logger.exception("Failed to delete user %s", user_id)
            return Response(
                {'detail': f'Failed to delete user: {str(e)}'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        return Response(
            {
                'detail': f'User account {username} deleted successfully.',
                'counts': user_counts(),
            },
            status=status.HTTP_200_OK,
        )


class UserAdviserAssignmentHistoryView(APIView):
    permission_classes = [IsSystemAdmin]

    def get(self, request, user_id):
        user = get_object_or_404(User, pk=user_id)
        assignments = (
            TeamAdviserAssignment.objects.filter(adviser=user)
            .select_related('adviser', 'assigned_by', 'team', 'team__semester')
            .order_by('-assigned_at', '-id')
        )
        return Response({
            'assignments': TeamAdviserAssignmentSerializer(assignments, many=True).data,
        })


class UserRoleAssignmentHistoryView(APIView):
    permission_classes = [IsSystemAdmin]

    def get(self, request, user_id):
        user = get_object_or_404(User, pk=user_id)
        assignments = (
            FacultyRoleAssignment.objects.filter(user=user)
            .select_related('semester', 'semester__school_year', 'changed_by')
            .order_by('-changed_at', '-id')
        )
        return Response({
            'assignments': FacultyRoleAssignmentSerializer(assignments, many=True).data,
        })


def _active_semester():
    from academic_period_management.services import active_semester
    return active_semester()


def _is_admin(user):
    return bool(user and (getattr(user, 'role', None) == 'admin' or user.is_superuser))


def _pit_instructor_scope_for(user, requested_year=''):
    if _is_admin(user):
        return (requested_year or '').strip()
    return (getattr(user, 'pit_lead_year', None) or '').strip()


def _clean_spaces(value):
    return ' '.join((value or '').strip().split())


def _split_official_full_name(full_name):
    from defensys_backend.person_names import split_official_person_name
    return split_official_person_name(full_name)


def _normalize_person_name(value):
    value = (value or '').lower()
    value = re.sub(r'\b(prof|professor|engr|eng|dr|mr|mrs|ms)\.?\b', ' ', value)
    value = re.sub(r'[^a-z0-9]+', ' ', value)
    return _clean_spaces(value)


def _normalize_year_level(value):
    value = _clean_spaces(value)
    normalized = value.lower()
    if '1' in normalized:
        return StudentAcademicRecord.FIRST_YEAR
    if '2' in normalized:
        return StudentAcademicRecord.SECOND_YEAR
    if '3' in normalized:
        return StudentAcademicRecord.THIRD_YEAR
    if '4' in normalized:
        return StudentAcademicRecord.FOURTH_YEAR
    return value


def _faculty_match_keys(user):
    first = _normalize_person_name(user.first_name)
    last = _normalize_person_name(user.last_name)
    username = _normalize_person_name(user.username)
    email = _normalize_person_name(user.email.split('@')[0] if user.email else '')
    keys = {key for key in [username, email] if key}
    if first and last:
        keys.add(f'{first} {last}')
        keys.add(f'{last} {first}')
    elif first or last:
        keys.add(first or last)
    return keys


def _match_faculty_by_name(faculty_name):
    normalized = _normalize_person_name(faculty_name)
    if not normalized:
        return None, 'missing'

    matches = []
    for faculty in User.objects.filter(role__in=['faculty', 'admin'], is_active=True):
        for key in _faculty_match_keys(faculty):
            if normalized == key or normalized.startswith(f'{key} ') or key.startswith(f'{normalized} '):
                matches.append(faculty)
                break

    unique = {faculty.pk: faculty for faculty in matches}
    if len(unique) == 1:
        return next(iter(unique.values())), 'matched'
    if len(unique) > 1:
        return None, 'ambiguous'
    return None, 'not_found'


class SectionInstructorAssignmentView(APIView):
    permission_classes = [IsPitLeadOrAdmin]

    def get(self, request):
        active = _active_semester()
        year_level = _pit_instructor_scope_for(
            request.user,
            request.query_params.get('year_level', ''),
        )
        assignments = SectionInstructorAssignment.objects.select_related(
            'faculty',
            'semester',
            'semester__school_year',
            'assigned_by',
        )
        if active:
            assignments = assignments.filter(semester=active)
        if year_level:
            assignments = assignments.filter(year_level=year_level)

        faculty = (
            User.objects.filter(role__in=['faculty', 'admin'], is_active=True)
            .order_by('last_name', 'first_name', 'username')
        )

        return Response({
            'assignments': SectionInstructorAssignmentSerializer(assignments, many=True).data,
            'faculty': ManagedUserSerializer(faculty, many=True, context={'request': request}).data,
            'active_semester': active.display_name if active else None,
            'year_level': year_level,
        })

    def post(self, request):
        active = _active_semester()
        if active is None:
            return Response({'detail': 'No active semester is configured.'}, status=status.HTTP_400_BAD_REQUEST)

        year_level = _pit_instructor_scope_for(request.user, request.data.get('year_level', ''))
        raw_section = request.data.get('section')
        if not isinstance(raw_section, str):
            return Response({'section': ['Section is required.']}, status=status.HTTP_400_BAD_REQUEST)
        section = ' '.join(raw_section.strip().split())
        faculty_id = request.data.get('faculty_id') or request.data.get('faculty')

        if not year_level:
            return Response({'year_level': ['PIT Lead year level is required.']}, status=status.HTTP_400_BAD_REQUEST)
        if not section:
            return Response({'section': ['Section is required.']}, status=status.HTTP_400_BAD_REQUEST)

        from student_teams.team_levels import is_capstone_scope
        if is_capstone_scope(year_level, active):
            return Response(
                {'year_level': ['Section Instructors are only assigned for PIT scope (1st Year, 2nd Year, 3rd Year 1st Sem). Capstone scope assigns Project Advisers to teams directly.']},
                status=status.HTTP_400_BAD_REQUEST,
            )

        from .instructor_assignments import assign_instructor
        assignment = assign_instructor(request.user, faculty_id, year_level, section, request=request)
        return Response(
            {'assignment': SectionInstructorAssignmentSerializer(assignment).data},
            status=status.HTTP_201_CREATED,
        )


class SectionInstructorAssignmentDetailView(APIView):
    permission_classes = [IsPitLeadOrAdmin]

    def patch(self, request, assignment_id):
        from .instructor_assignments import update_instructor_assignment
        assignment, replaced = update_instructor_assignment(
            request.user, assignment_id, request.data, request=request)
        return Response({'assignment': SectionInstructorAssignmentSerializer(assignment).data,
            'replaced_assignment': SectionInstructorAssignmentSerializer(replaced).data if replaced else None})


class BulkImportUsersMixin:
    force_student_only = False
    force_pit_lead_context = False

    def post(self, request):
        rows = request.data.get('users', [])
        if not isinstance(rows, list):
            return Response({'detail': 'users must be a list.'}, status=status.HTTP_400_BAD_REQUEST)

        student_context = request.data.get('student_context') or {}
        if not isinstance(student_context, dict):
            return Response({'detail': 'student_context must be an object.'}, status=400)
        unified = student_context.get('unified_enrollment') is True and not self.force_pit_lead_context
        is_student_import = self.force_student_only or bool(request.data.get('student_context'))
        if self.force_pit_lead_context:
            context_semester = _active_semester()
            context_year_level = (getattr(request.user, 'pit_lead_year', None) or '').strip()
            if context_semester is None:
                return Response({'detail': 'No active semester is configured.'}, status=status.HTTP_400_BAD_REQUEST)
            if not context_year_level:
                return Response({'detail': 'Your PIT Lead account has no assigned year level.'}, status=status.HTTP_400_BAD_REQUEST)
            require_pit_import_scope(request.user, context_semester)
            if student_context.get('semester_id', context_semester.pk) != context_semester.pk:
                raise PermissionDenied('PIT enrollment requires the active semester. Refresh and review again.')
            if student_context.get('year_level', context_year_level) != context_year_level:
                raise PermissionDenied(f'PIT enrollment is limited to {context_year_level}.')
        else:
            context_semester = self._resolve_context_semester(student_context)
            context_year_level = _normalize_year_level(student_context.get('year_level') or '')

        if is_student_import and context_semester is None:
            return Response(
                {'detail': 'An active academic semester is required to import and enroll students. Please configure an active semester first.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if unified and (not context_semester.is_active or student_context.get('semester_id') != context_semester.pk):
            return Response({'detail': 'The active semester changed. Refresh the enrollment preview.'}, status=400)

        if is_student_import and context_semester is not None:
            meta_candidates = [student_context] + [
                row['_fileMetadata']
                for row in rows
                if isinstance(row, dict) and isinstance(row.get('_fileMetadata'), dict)
            ]
            for meta in meta_candidates:
                meta_sy = _clean_spaces(meta.get('school_year'))
                meta_sem = _clean_spaces(meta.get('semester'))
                if (meta_sy and meta_sy != context_semester.school_year.label) or (
                    meta_sem and meta_sem != context_semester.label
                ):
                    file_term = f'{meta_sem}, A.Y. {meta_sy}'.strip(', ')
                    return Response(
                        {
                            'detail': (
                                f'Academic term mismatch: The uploaded file is for {file_term}, '
                                f'but the target active semester is {context_semester.display_name}.'
                            )
                        },
                        status=status.HTTP_400_BAD_REQUEST,
                    )
        from academic_period_management.section_naming import SectionResolver
        section_resolver = SectionResolver(context_semester.pk if context_semester else None)
        context_section = section_resolver.resolve(student_context.get('section') or '', context_year_level)
        faculty_name = _clean_spaces(
            student_context.get('instructor_name')
            or student_context.get('instructor')
            or student_context.get('faculty_name')
            or student_context.get('faculty')
        )
        from student_teams.team_levels import is_capstone_scope
        if is_capstone_scope(context_year_level, context_semester):
            require_faculty_match = False
        else:
            require_faculty_match = student_context.get('require_faculty_match') is True

        instructor_assignment = None
        faculty_match_status = None
        if require_faculty_match:
            if context_semester is None:
                return Response({'semester_id': ['A target semester is required before assigning a PIT Instructor.']}, status=status.HTTP_400_BAD_REQUEST)
            if not context_year_level:
                return Response({'year_level': ['Year level is required before assigning a PIT Instructor.']}, status=status.HTTP_400_BAD_REQUEST)
            if not context_section:
                return Response({'section': ['Class section is required before assigning a PIT Instructor.']}, status=status.HTTP_400_BAD_REQUEST)
            if not faculty_name:
                return Response({'instructor_name': ['Instructor is required in the official class list before importing students.']}, status=status.HTTP_400_BAD_REQUEST)

            faculty, faculty_match_status = _match_faculty_by_name(faculty_name)
            if faculty is None:
                detail = (
                    'Instructor name matched multiple accounts. Resolve the faculty account before importing students.'
                    if faculty_match_status == 'ambiguous'
                    else 'Instructor could not be matched to an active faculty account. Import faculty first or correct the class list instructor name.'
                )
                return Response({'instructor_name': [detail]}, status=status.HTTP_400_BAD_REQUEST)

        created = []
        records_created = []
        skipped = []
        errors = []
        section_instructors = {}
        if faculty_name and context_year_level and context_section and not is_capstone_scope(context_year_level, context_semester):
            section_instructors[(context_year_level, context_section)] = faculty_name

        validated_rows = []
        usernames_to_check = set()
        seen_in_batch = {}
        seen_enrollment_names = {}
        conflicting_usernames = set()

        for index, row in enumerate(rows, start=1):
            if unified and isinstance(row, dict) and row.get('_client_validation_error'):
                errors.append({'row': index, 'errors': {'detail': [str(row['_client_validation_error'])]}})
                continue
            serializer = BulkUserRowSerializer(data=row)
            if not serializer.is_valid():
                errors.append({'row': index, 'errors': serializer.errors})
                continue

            data = serializer.validated_data
            username = data['id_number'].strip()
            role = data.get('role', 'student')
            if self.force_student_only and role != 'student':
                errors.append({
                    'row': index,
                    'id_number': username,
                    'errors': {'role': ['PIT Leads can import student users only.']},
                })
                continue
            if is_student_import and role != 'student':
                errors.append({
                    'row': index,
                    'id_number': username,
                    'errors': {'role': ['Student enrollment import accepts student rows only.']},
                })
                continue

            year_level = _normalize_year_level(data.get('year_level') or context_year_level or '')
            if (is_student_import or role == 'student') and context_semester is not None and not year_level:
                errors.append({
                    'row': index,
                    'id_number': username,
                    'errors': {'year_level': ['Year level is required to enroll a student in the active semester.']},
                })
                continue

            if self.force_pit_lead_context:
                row_year = (data.get('year_level') or '').strip()
                if row_year and row_year != context_year_level:
                    errors.append({
                        'row': index,
                        'id_number': username,
                        'errors': {'year_level': [f'PIT Lead import is limited to {context_year_level}.']},
                    })
                    continue
                year_level = context_year_level
            try:
                section = section_resolver.resolve(data.get('section') or context_section or '', year_level)
            except ValidationError as exc:
                errors.append({'row': index, 'id_number': username, 'errors': exc.detail})
                continue

            if username in seen_in_batch:
                from user_management.academic_records.enrollment import enrollment_names_agree
                identity_conflict = unified and not enrollment_names_agree(data, seen_enrollment_names[username])
                if seen_in_batch[username] != (year_level, section) or identity_conflict:
                    conflicting_usernames.add(username)
                    errors.append({
                        'row': index,
                        'id_number': username,
                        'errors': {'id_number': [f"Conflicting duplicate rows for '{username}' in batch."]},
                    })
                    continue
                else:
                    continue
            seen_in_batch[username] = (year_level, section)
            seen_enrollment_names[username] = data

            from student_teams.section_years import enrollment_section_issue
            section_issue = enrollment_section_issue(section, year_level, context_semester) if role == 'student' else ''
            if section_issue:
                errors.append({'row': index, 'id_number': username, 'errors': {'section': [section_issue]}})
                continue

            row_instr = _clean_spaces(
                data.get('instructor')
                or data.get('instructor_name')
                or data.get('faculty')
                or row.get('instructor')
                or row.get('instructor_name')
                or row.get('faculty')
                or ''
            )
            if row_instr and year_level and section and not is_capstone_scope(year_level, context_semester):
                section_instructors[(year_level, section)] = row_instr

            validated_rows.append((index, username, data, role, year_level, section))
            usernames_to_check.add(username)

        if conflicting_usernames:
            validated_rows = [
                item for item in validated_rows if item[1] not in conflicting_usernames
            ]
            usernames_to_check -= conflicting_usernames

        if unified and errors:
            return Response({'detail': 'Resolve the enrollment issues before confirming.',
                             'errors': errors, 'error_count': len(errors)}, status=400)

        # Batch lookup all existing users in a single query
        existing_users_map = {
            u.username: u
            for u in User.objects.filter(username__in=usernames_to_check)
        }

        # Identify new usernames and pre-hash default passwords in parallel across CPU cores
        new_usernames = [
            uname for (_, uname, _, _, _, _) in validated_rows
            if uname not in existing_users_map
        ]
        hashed_passwords = {}
        if new_usernames:
            import os
            from concurrent.futures import ThreadPoolExecutor
            from django.contrib.auth.hashers import make_password

            unique_new_usernames = list(set(new_usernames))
            max_workers = min(8, max(2, (os.cpu_count() or 4)))
            with ThreadPoolExecutor(max_workers=max_workers) as executor:
                hashes = list(executor.map(make_password, unique_new_usernames))
                hashed_passwords = dict(zip(unique_new_usernames, hashes))

        with transaction.atomic():
            # Serialize against semester activation and roster edits using the
            # same period -> student -> team order as enrollment rollover.
            list(Semester.objects.select_for_update().order_by('pk'))
            if context_semester:
                context_semester.refresh_from_db()
            if unified and not context_semester.is_active:
                return Response({'detail': 'The active semester changed. Refresh the enrollment preview.'}, status=400)
            locked_users = User.objects.select_for_update().filter(
                username__in=usernames_to_check).order_by('pk')
            existing_users_map = {u.username: u for u in locked_users}
            from user_management.academic_records.rollover import (
                latest_records_by_student, next_academic_step, semester_key, YEAR_LEVELS,
            )
            year_rank = {yr: i for i, yr in enumerate(YEAR_LEVELS, start=1)}
            student_user_ids = [u.pk for u in existing_users_map.values() if u.role == 'student']
            latest_by_student = {r.student_id: r for r in latest_records_by_student(student_user_ids)} if context_semester else {}
            active_by_student = (
                {r.student_id: r for r in StudentAcademicRecord.objects.filter(student_id__in=student_user_ids, semester=context_semester)}
                if context_semester else {}
            )
            from student_teams.continuation_sections import section_decisions, reconcile_sections
            section_defaults = section_decisions(context_semester,
                {existing_users_map[username].pk: year for _, username, _, role, year, _ in validated_rows
                 if username in existing_users_map and role == 'student' and year},
                {existing_users_map[username].pk: section for _, username, _, role, _, section in validated_rows
                 if username in existing_users_map and role == 'student'}) if context_semester and not self.force_pit_lead_context else {}
            for index, username, _, _, _, _ in validated_rows:
                expected = rows[index - 1].get('_section_resolution')
                user = existing_users_map.get(username)
                actual = section_defaults.get(user.pk) if user else None
                if expected is not None and not isinstance(expected, dict):
                    return Response({'detail': 'Invalid section preview. Refresh the enrollment preview.'}, status=400)
                if expected and actual and any(expected.get(key) != actual.get(key)
                        for key in ('section', 'source', 'team_id')):
                    return Response({'detail': 'Section assignments changed. Refresh the enrollment preview before importing.'}, status=400)
            if self.force_pit_lead_context:
                require_pit_import_scope(request.user, context_semester)
            for index, username, data, role, year_level, section in validated_rows:
                existing_user = existing_users_map.get(username)
                if self.force_pit_lead_context and existing_user:
                    try:
                        existing_user = locked_student_for_pit_import(request.user, existing_user, context_semester)
                    except PermissionDenied as exc:
                        errors.append({'row': index, 'id_number': username, 'errors': {'year_level': [str(exc.detail)]}})
                        continue

                if existing_user:
                    if unified:
                        from user_management.academic_records.enrollment import existing_student_issue
                        issue = existing_student_issue(existing_user, data)
                        if issue:
                            errors.append({'row': index, 'id_number': username, 'errors': {'student': [issue]}})
                            continue
                    if (is_student_import or role == 'student') and existing_user.role != 'student':
                        errors.append({
                            'row': index,
                            'id_number': username,
                            'errors': {'id_number': [f"ID '{username}' belongs to an existing {existing_user.role} account."]},
                        })
                        continue

                    if existing_user.role == 'student' and context_semester is not None and year_level:
                        active_rec = active_by_student.get(existing_user.pk)
                        latest_rec = latest_by_student.get(existing_user.pk)
                        if active_rec is not None and active_rec.year_level != year_level:
                            errors.append({
                                'row': index,
                                'id_number': username,
                                'errors': {'year_level': [f'Already enrolled in {context_semester.display_name} as {active_rec.year_level}.']},
                            })
                            continue
                        if active_rec is None and latest_rec is not None:
                            if semester_key(context_semester) < semester_key(latest_rec.semester):
                                errors.append({
                                    'row': index,
                                    'id_number': username,
                                    'errors': {'semester': [f'Student already has a record in a later term ({latest_rec.semester.display_name}).']},
                                })
                                continue
                            if year_rank.get(year_level, 0) < year_rank.get(latest_rec.year_level, 0):
                                errors.append({
                                    'row': index,
                                    'id_number': username,
                                    'errors': {'year_level': [f'Year level cannot regress from {latest_rec.year_level} to {year_level}.']},
                                })
                                continue
                            expected_year, _ = next_academic_step(latest_rec.year_level, latest_rec.semester.label)
                            if (
                                not unified
                                and
                                latest_rec.semester.label == Semester.SECOND
                                and context_semester.label == Semester.FIRST
                                and year_level == latest_rec.year_level
                                and expected_year != year_level
                            ):
                                errors.append({
                                    'row': index,
                                    'id_number': username,
                                    'errors': {'year_level': [f'Expected {expected_year} after {latest_rec.year_level} {latest_rec.semester.display_name} (use Semester Rollover to retain).']},
                                })
                                continue

                        decision = section_defaults.get(existing_user.pk)
                        if decision:
                            section = decision['section']
                        section_issue = enrollment_section_issue(section, year_level, context_semester)
                        if section_issue:
                            errors.append({'row': index, 'id_number': username,
                                'errors': {'section': [section_issue]}})
                            continue
                        if unified and active_rec is not None and (not section or section == active_rec.section):
                            skipped.append({'row': index, 'id_number': username, 'reason': 'already_enrolled'})
                            continue
                        update_defaults = {'year_level': year_level}
                        if section:
                            update_defaults['section'] = section
                        record, _ = StudentAcademicRecord.objects.update_or_create(
                            student=existing_user,
                            semester=context_semester,
                            defaults=update_defaults,
                        )
                        records_created.append(record)
                        if unified:
                            if active_rec is None and latest_rec is not None:
                                record.rolled_from = latest_rec
                                record.action = (StudentAcademicRecord.ACTION_RETAIN
                                    if latest_rec.semester.label == Semester.SECOND
                                    and context_semester.label == Semester.FIRST
                                    and latest_rec.year_level == year_level
                                    else StudentAcademicRecord.ACTION_PROMOTE)
                                record.save(update_fields=['rolled_from', 'action'])
                            continue
                        updated_fields = []
                        if data.get('first_name') and existing_user.first_name != data['first_name']:
                            existing_user.first_name = data['first_name']
                            updated_fields.append('first_name')
                        if data.get('last_name') and existing_user.last_name != data['last_name']:
                            existing_user.last_name = data['last_name']
                            updated_fields.append('last_name')
                        if data.get('email') and existing_user.email != data['email']:
                            existing_user.email = data['email']
                            updated_fields.append('email')
                        if data.get('phone_number') and existing_user.phone_number != data['phone_number']:
                            existing_user.phone_number = data['phone_number']
                            updated_fields.append('phone_number')
                        if updated_fields:
                            existing_user.save(update_fields=updated_fields)
                    elif existing_user.role == 'faculty' and not self.force_student_only:
                        from .role_assignments import record_role_changes, snapshot_role_flags
                        before_flags = snapshot_role_flags(existing_user)
                        updated_fields = []
                        if data.get('first_name') and existing_user.first_name != data['first_name']:
                            existing_user.first_name = data['first_name']
                            updated_fields.append('first_name')
                        if data.get('last_name') and existing_user.last_name != data['last_name']:
                            existing_user.last_name = data['last_name']
                            updated_fields.append('last_name')
                        if data.get('email') and existing_user.email != data['email']:
                            existing_user.email = data['email']
                            updated_fields.append('email')
                        if data.get('phone_number') and existing_user.phone_number != data['phone_number']:
                            existing_user.phone_number = data['phone_number']
                            updated_fields.append('phone_number')
                        if 'is_panelist' in data and existing_user.is_panelist != data['is_panelist']:
                            existing_user.is_panelist = data['is_panelist']
                            updated_fields.append('is_panelist')
                        if 'is_adviser' in data and existing_user.is_adviser != data['is_adviser']:
                            existing_user.is_adviser = data['is_adviser']
                            updated_fields.append('is_adviser')
                        if 'is_pit_lead' in data and existing_user.is_pit_lead != data['is_pit_lead']:
                            existing_user.is_pit_lead = data['is_pit_lead']
                            updated_fields.append('is_pit_lead')
                        if 'pit_lead_year' in data and existing_user.pit_lead_year != data['pit_lead_year']:
                            existing_user.pit_lead_year = data['pit_lead_year']
                            updated_fields.append('pit_lead_year')
                        if 'is_documenter' in data and existing_user.is_documenter != data['is_documenter']:
                            existing_user.is_documenter = data['is_documenter']
                            updated_fields.append('is_documenter')
                        if 'is_uploader' in data and existing_user.is_uploader != data['is_uploader']:
                            existing_user.is_uploader = data['is_uploader']
                            updated_fields.append('is_uploader')
                        if updated_fields:
                            existing_user.save(update_fields=updated_fields)
                            record_role_changes(existing_user, before_flags, changed_by=request.user)
                            created.append(existing_user)
                        else:
                            skipped.append({'row': index, 'id_number': username, 'reason': 'duplicate'})
                        if existing_user.is_panelist:
                            from .panelist_eligibility import resolve_approved_requests
                            resolve_approved_requests(existing_user, request.user)
                    else:
                        skipped.append({'row': index, 'id_number': username, 'reason': 'duplicate'})
                    continue

                user = User(
                    username=username,
                    password=hashed_passwords.get(username, ''),
                    first_name=data.get('first_name', ''),
                    last_name=data.get('last_name', ''),
                    email=data.get('email', ''),
                    phone_number=data.get('phone_number', '').strip(),
                    role='student' if self.force_student_only else role,
                    is_panelist=False if self.force_student_only else data.get('is_panelist', False),
                    is_adviser=False if self.force_student_only else data.get('is_adviser', False),
                    is_pit_lead=False if self.force_student_only else data.get('is_pit_lead', False),
                    pit_lead_year=None if self.force_student_only else data.get('pit_lead_year'),
                    is_documenter=False if self.force_student_only else data.get('is_documenter', False),
                    is_uploader=False if self.force_student_only else data.get('is_uploader', False),
                )
                user.save()
                if user.role in ('faculty', 'admin'):
                    from .role_assignments import ensure_active_role_history
                    ensure_active_role_history(user, changed_by=request.user)
                created.append(user)
                if user.role == 'student' and context_semester is not None and year_level:
                    records_created.append(StudentAcademicRecord.objects.create(
                        student=user,
                        semester=context_semester,
                        year_level=year_level,
                        section=section,
                    ))

            if unified and errors:
                transaction.set_rollback(True)
                return Response({'detail': 'Resolve the enrollment issues before confirming. No students were enrolled.',
                                 'errors': errors, 'error_count': len(errors)}, status=400)

            if context_semester and not self.force_pit_lead_context:
                reconcile_sections(context_semester, {r.student_id for r in records_created}, actor=request.user,
                    applied_defaults={sid: d['section'] for sid, d in section_defaults.items()
                        if d['source'] == 'inferred'})

            instructor_warnings = []
            assigned_instructors = []
            from .instructor_assignments import assign_section_instructor
            if (created or records_created) and require_faculty_match and faculty is not None and not is_capstone_scope(context_year_level, context_semester):
                instructor_assignment, _assignment_created = assign_section_instructor(
                    request.user, faculty, context_semester, context_year_level, context_section, request=request)
                assigned_instructors.append(instructor_assignment)
            elif (created or records_created) and context_semester is not None and section_instructors:
                for (sec_year, sec_name), instr_name in section_instructors.items():
                    if not any(r.year_level == sec_year and r.section == sec_name for r in records_created):
                        continue
                    if is_capstone_scope(sec_year, context_semester):
                        continue
                    matched_faculty, match_status = _match_faculty_by_name(instr_name)
                    if matched_faculty is not None:
                        assignment, _assignment_created = assign_section_instructor(
                            request.user, matched_faculty, context_semester, sec_year, sec_name, request=request)
                        assigned_instructors.append(assignment)
                        if instructor_assignment is None:
                            instructor_assignment = assignment
                            faculty_match_status = match_status
                    else:
                        instructor_warnings.append(
                            f"Instructor '{instr_name}' for section '{sec_name}' could not be matched to an active faculty account."
                        )

        return Response({
            'created': [
                {
                    'id': u.id,
                    'username': u.username,
                    'first_name': u.first_name,
                    'last_name': u.last_name,
                    'name': f'{u.first_name} {u.last_name}'.strip() or u.username,
                    'email': u.email,
                    'phone_number': u.phone_number,
                    'role': u.role,
                    'is_active': u.is_active,
                    'is_panelist': u.is_panelist,
                    'is_pit_lead': u.is_pit_lead,
                    'pit_lead_year': u.pit_lead_year,
                    'is_adviser': u.is_adviser,
                    'is_documenter': u.is_documenter,
                    'is_uploader': u.is_uploader,
                }
                for u in created
            ],
            'created_count': len(created),
            'records_created_count': len(records_created),
            'section_resolutions': [{'student_id': sid, **decision} for sid, decision in section_defaults.items()],
            'skipped': skipped,
            'skipped_count': len(skipped),
            'errors': errors,
            'error_count': len(errors),
            'faculty_match_status': faculty_match_status,
            'instructor_assignment': (
                SectionInstructorAssignmentSerializer(instructor_assignment).data
                if instructor_assignment is not None
                else None
            ),
            'instructor_assignments': SectionInstructorAssignmentSerializer(assigned_instructors, many=True).data,
            'instructor_warnings': instructor_warnings,
            'counts': user_counts(),
        }, status=status.HTTP_201_CREATED if (created or records_created) else status.HTTP_200_OK)

    def _resolve_context_semester(self, context):
        if not isinstance(context, dict):
            return _active_semester()

        semester_id = context.get('semester_id')
        if semester_id:
            return Semester.objects.filter(pk=semester_id).first()

        if context.get('use_active_semester') or not context:
            return _active_semester()

        return _active_semester()


class BulkImportUsersView(BulkImportUsersMixin, APIView):
    permission_classes = [IsSystemAdmin]


class PitLeadStudentImportView(BulkImportUsersMixin, APIView):
    permission_classes = [IsPitLead]
    force_student_only = True
    force_pit_lead_context = True


class PitLeadOfficialClassListImportView(APIView):
    permission_classes = [IsPitLead]

    def post(self, request):
        active = _active_semester()
        if active is None:
            return Response({'detail': 'No active semester is configured.'}, status=status.HTTP_400_BAD_REQUEST)

        pit_year = _normalize_year_level(getattr(request.user, 'pit_lead_year', None))
        if not pit_year:
            return Response({'detail': 'Your PIT Lead account has no assigned year level.'}, status=status.HTTP_400_BAD_REQUEST)

        from student_teams.team_levels import is_capstone_scope
        if is_capstone_scope(pit_year, active):
            return Response(
                {'detail': 'Student import for this term is handled under Capstone.'},
                status=status.HTTP_400_BAD_REQUEST,
            )
        require_pit_import_scope(request.user, active)

        metadata = request.data.get('metadata') or {}
        if not isinstance(metadata, dict):
            return Response({'metadata': ['metadata must be an object.']}, status=status.HTTP_400_BAD_REQUEST)

        meta_sy = _clean_spaces(metadata.get('school_year') or request.data.get('school_year'))
        meta_sem = _clean_spaces(metadata.get('semester') or request.data.get('semester'))
        if (meta_sy and meta_sy != active.school_year.label) or (meta_sem and meta_sem != active.label):
            file_term = f'{meta_sem}, A.Y. {meta_sy}'.strip(', ')
            return Response(
                {
                    'detail': (
                        f'Academic term mismatch: The uploaded class list is for {file_term}, '
                        f'but the active semester is {active.display_name}.'
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        section = _clean_spaces(
            metadata.get('section')
            or metadata.get('class_section')
            or request.data.get('section')
        )
        imported_year = _normalize_year_level(metadata.get('year_level') or request.data.get('year_level') or pit_year)
        from academic_period_management.section_naming import SectionResolver
        section_resolver = SectionResolver(active.pk)
        section = section_resolver.resolve(section, pit_year)
        faculty_name = _clean_spaces(
            metadata.get('instructor')
            or metadata.get('instructor_name')
            or metadata.get('faculty')
            or metadata.get('faculty_name')
        )
        rows = request.data.get('students') or request.data.get('users') or []

        if not isinstance(rows, list):
            return Response({'students': ['students must be a list.']}, status=status.HTTP_400_BAD_REQUEST)
        if not section:
            return Response({'section': ['Class section is required.']}, status=status.HTTP_400_BAD_REQUEST)
        if imported_year and imported_year != pit_year:
            return Response(
                {'year_level': [f'PIT Lead import is limited to {pit_year}.']},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if not faculty_name:
            return Response(
                {'instructor_name': ['Instructor is required in the official class list before importing students.']},
                status=status.HTTP_400_BAD_REQUEST,
            )

        faculty, faculty_match_status = _match_faculty_by_name(faculty_name)
        if faculty is None:
            detail = (
                'Instructor name matched multiple accounts. Resolve the faculty account before importing students.'
                if faculty_match_status == 'ambiguous'
                else 'Instructor could not be matched to an active faculty account. Import faculty first or correct the class list instructor name.'
            )
            return Response({'instructor_name': [detail]}, status=status.HTTP_400_BAD_REQUEST)

        created = []
        updated = []
        records_created = 0
        records_updated = 0
        errors = []
        warnings = []
        seen_ids = {}

        validated_rows = []
        usernames_to_check = set()

        for index, row in enumerate(rows, start=1):
            serializer = OfficialClassListStudentSerializer(data=row)
            if not serializer.is_valid():
                errors.append({'row': index, 'errors': serializer.errors})
                continue

            data = serializer.validated_data
            username = _clean_spaces(data['id_number'])

            if username in seen_ids:
                warnings.append(
                    f"Student ID '{username}' is duplicated in the class list (Row {index} and Row {seen_ids[username]})."
                )
            else:
                seen_ids[username] = index

            first_name = _clean_spaces(data.get('first_name'))
            last_name = _clean_spaces(data.get('last_name'))
            if not (first_name or last_name):
                first_name, last_name = _split_official_full_name(data.get('full_name'))
            row_section = section_resolver.resolve(data.get('section') or section, pit_year)
            if data.get('section') and row_section != section:
                warnings.append(
                    f"Row {index} ('{username}'): section '{row_section}' differs from metadata section '{section}'."
                )
            row_year = _normalize_year_level(data.get('year_level') or pit_year)

            if row_year != pit_year:
                errors.append({
                    'row': index,
                    'id_number': username,
                    'errors': {'year_level': [f'PIT Lead import is limited to {pit_year}.']},
                })
                continue

            phone_number = _clean_spaces(data.get('phone_number') or data.get('contact') or '')
            validated_rows.append((index, username, first_name, last_name, row_section, phone_number, data))
            usernames_to_check.add(username)

        # Batch lookup all existing users in a single query
        existing_users_map = {
            u.username: u
            for u in User.objects.filter(username__in=usernames_to_check)
        }

        # Identify new usernames and pre-hash default passwords in parallel across CPU cores
        new_usernames = [
            uname for (_, uname, _, _, _, _, _) in validated_rows
            if uname not in existing_users_map
        ]
        hashed_passwords = {}
        if new_usernames:
            import os
            from concurrent.futures import ThreadPoolExecutor
            from django.contrib.auth.hashers import make_password

            unique_new_usernames = list(set(new_usernames))
            max_workers = min(8, max(2, (os.cpu_count() or 4)))
            with ThreadPoolExecutor(max_workers=max_workers) as executor:
                hashes = list(executor.map(make_password, unique_new_usernames))
                hashed_passwords = dict(zip(unique_new_usernames, hashes))

        with transaction.atomic():
            require_pit_import_scope(request.user, active)
            Semester.objects.select_for_update().get(pk=active.pk)
            for index, username, first_name, last_name, row_section, phone_number, data in validated_rows:
                user = existing_users_map.get(username)
                was_created = False
                if user:
                    try:
                        user = locked_student_for_pit_import(request.user, user, active)
                    except PermissionDenied as exc:
                        errors.append({'row': index, 'id_number': username, 'errors': {'year_level': [str(exc.detail)]}})
                        continue

                if user is None:
                    user = User.objects.create(
                        username=username,
                        password=hashed_passwords.get(username, ''),
                        first_name=first_name,
                        last_name=last_name,
                        email=data.get('email', ''),
                        phone_number=phone_number,
                        role='student',
                    )
                    was_created = True
                elif user.role != 'student':
                    errors.append({
                        'row': index,
                        'id_number': username,
                        'errors': {'id_number': ['Existing account is not a student.']},
                    })
                    continue

                if not was_created:
                    changed_fields = []
                    for field, value in {
                        'first_name': first_name,
                        'last_name': last_name,
                        'email': data.get('email', ''),
                        'phone_number': phone_number,
                    }.items():
                        if value and getattr(user, field) != value:
                            setattr(user, field, value)
                            changed_fields.append(field)
                    if changed_fields:
                        user.save(update_fields=changed_fields)

                record, record_created = StudentAcademicRecord.objects.update_or_create(
                    student=user,
                    semester=active,
                    defaults={
                        'year_level': pit_year,
                        'section': row_section,
                    },
                )
                if was_created:
                    created.append(user)
                else:
                    updated.append(user)
                if record_created:
                    records_created += 1
                else:
                    records_updated += 1

            instructor_assignment = None
            if created or updated:
                from .instructor_assignments import assign_section_instructor
                instructor_assignment, _assignment_created = assign_section_instructor(
                    request.user, faculty, active, pit_year, section, request=request)

        return Response({
            'created': [
                {
                    'id': u.id,
                    'username': u.username,
                    'first_name': u.first_name,
                    'last_name': u.last_name,
                    'name': f'{u.first_name} {u.last_name}'.strip() or u.username,
                    'email': u.email,
                    'phone_number': u.phone_number,
                    'role': u.role,
                    'is_active': u.is_active,
                }
                for u in created
            ],
            'created_count': len(created),
            'updated_count': len(updated),
            'records_created_count': records_created,
            'records_updated_count': records_updated,
            'errors': errors,
            'error_count': len(errors),
            'warnings': warnings,
            'warning_count': len(warnings),
            'faculty_match_status': faculty_match_status,
            'instructor_assignment': (
                SectionInstructorAssignmentSerializer(instructor_assignment).data
                if instructor_assignment is not None
                else None
            ),
            'section': section,
            'year_level': pit_year,
            'active_semester': active.display_name,
            'counts': user_counts(),
        }, status=status.HTTP_201_CREATED if created or records_created else status.HTTP_200_OK)


class GuestPanelistCodeListCreateView(APIView):
    permission_classes = [IsSystemAdmin]

    def get(self, request):
        return Response(guest_codes_payload())

    def post(self, request):
        serializer = GuestPanelistCodeCreateSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        code = serializer.save(created_by=request.user)
        code.schedules.add(code.defense_schedule)
        log_high_impact_action(
            category=SystemAuditLog.CATEGORY_GUEST_ACCESS,
            action='guest_code.create',
            target=code,
            old_values={},
            new_values={
                'code_id': code.pk,
                'guest_name': code.guest_name,
                'defense_schedule_id': code.defense_schedule_id,
                'is_active': code.is_active,
            },
            request=request,
        )
        code = guest_codes_queryset().get(pk=code.pk)

        payload = guest_codes_payload()
        payload['guest_code'] = GuestPanelistCodeSerializer(code).data
        return Response(payload, status=status.HTTP_201_CREATED)


class GuestPanelistCodeDetailView(APIView):
    permission_classes = [IsSystemAdmin]

    def get_object(self, code_id):
        return get_object_or_404(GuestPanelistCode, pk=code_id)

    def patch(self, request, code_id):
        code = self.get_object(code_id)
        old_values = {'is_active': code.is_active}

        if 'is_active' in request.data:
            raw_status = request.data.get('is_active')
            if isinstance(raw_status, bool):
                code.is_active = raw_status
            else:
                code.is_active = str(raw_status).strip().lower() in ['1', 'true', 'yes', 'active']
            code.access_version += 1
            code.save(update_fields=['is_active', 'access_version', 'updated_at'])
            log_high_impact_action(
                category=SystemAuditLog.CATEGORY_GUEST_ACCESS,
                action='guest_code.status_change',
                target=code,
                old_values=old_values,
                new_values={'is_active': code.is_active},
                request=request,
            )

        code = guest_codes_queryset().get(pk=code.pk)
        payload = guest_codes_payload()
        payload['guest_code'] = GuestPanelistCodeSerializer(code).data
        return Response(payload)


class GuestCodeThrottle(SharedAnonRateThrottle):
    scope = 'guest_code'


class GuestCodeValidateView(APIView):
    """Public endpoint to validate guest panelist codes"""
    permission_classes = [AllowAny]
    throttle_classes = [GuestCodeThrottle]
    
    def get(self, request, code):
        """Validate a guest code and return guest info if valid"""
        guest_code = get_guest_code_or_none(code)
        if guest_code is None:
            return Response(
                {'error': 'Invalid or expired code'},
                status=status.HTTP_404_NOT_FOUND,
            )

        from .external_evaluators import primary_guest_schedule
        schedule = primary_guest_schedule(guest_code)
        team = schedule.team
        return Response({
            'guestName': guest_code.guest_name,
            'defenseId': schedule.id,
            'defense_schedule_id': schedule.id,
            'team_id': team.id if team else None,
            'guest_code_id': guest_code.id,
            'teamName': team.name if team else 'Unknown',
            'stage': schedule.defense_stage.label if schedule.defense_stage else 'Unknown',
            'code': guest_code.code,
        })


class GuestCodeExchangeView(APIView):
    """Exchange a valid guest code for a short-lived guest panelist access JWT."""

    permission_classes = [AllowAny]
    throttle_classes = [GuestCodeThrottle]

    def post(self, request):
        code = (request.data.get('code') or '').strip().upper()
        if not code:
            return Response(
                {'detail': 'code is required.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        guest_code = get_guest_code_or_none(code)
        if guest_code is None:
            return Response(
                {'detail': 'Invalid or expired code.'},
                status=status.HTTP_401_UNAUTHORIZED,
            )

        if guest_code.used_at is None:
            guest_code.used_at = timezone.now()
            guest_code.save(update_fields=['used_at', 'updated_at'])
            action = 'guest_code.first_use'
        else:
            action = 'guest_code.exchange'

        guest_code.last_access_at = timezone.now()
        guest_code.save(update_fields=['last_access_at', 'updated_at'])

        log_high_impact_action(
            category=SystemAuditLog.CATEGORY_GUEST_ACCESS,
            action=action,
            target=guest_code,
            target_type='GuestPanelistCode',
            target_id=guest_code.pk,
            old_values={'used_at': None if action == 'guest_code.first_use' else guest_code.used_at.isoformat()},
            new_values={
                'used_at': guest_code.used_at.isoformat() if guest_code.used_at else None,
                'defense_schedule_id': guest_code.defense_schedule_id,
            },
            request=request,
        )

        access = create_guest_access_token(guest_code)
        return Response({
            'access': access,
            'user': guest_user_payload(guest_code),
        })


class ESignatureUploadSerializer(serializers.Serializer):
    e_signature = SignatureImageField(required=False)
    file = SignatureImageField(required=False)

    def validate(self, attrs):
        if not attrs.get('e_signature') and not attrs.get('file'):
            raise serializers.ValidationError("Either 'e_signature' or 'file' is required.")
        return attrs


class UserESignatureView(APIView):
    permission_classes = [IsFacultyRole]

    def post(self, request):
        serializer = ESignatureUploadSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)

        uploaded_file = serializer.validated_data.get('e_signature') or serializer.validated_data.get('file')
        user = request.user

        previous = user.e_signature
        user.e_signature = uploaded_file
        user.save()

        # Retain the previous image until the replacement is safely stored.
        if previous and previous.name != user.e_signature.name:
            try:
                previous.delete(save=False)
            except Exception:
                pass

        return Response({
            'message': 'E-signature uploaded successfully.',
            'e_signature': user.e_signature.url if user.e_signature else None
        }, status=status.HTTP_200_OK)

    def delete(self, request):
        user = request.user
        if not user.e_signature:
            return Response({
                'message': 'No e-signature found to remove.'
            }, status=status.HTTP_400_BAD_REQUEST)

        try:
            user.e_signature.delete(save=False)
        except Exception:
            pass

        user.e_signature = None
        user.save()

        return Response({
            'message': 'E-signature removed successfully.'
        }, status=status.HTTP_200_OK)


class AdminResetPasswordView(APIView):
    """
    POST /api/users/<user_id>/reset-password/
    Resets a user's password back to their username (student/employee ID).
    Admin only.
    """
    permission_classes = [IsSystemAdmin]

    def post(self, request, user_id):
        user = get_object_or_404(User, pk=user_id)

        if user.pk == request.user.pk:
            return Response(
                {'detail': 'You cannot reset your own password from this screen. Use the Change Password feature.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        user.set_password(user.username)
        user.save(update_fields=['password'])
        revoke_refresh_tokens(user)

        # Send notification email (best-effort).
        send_email = request.data.get('send_email', True)
        email_sent = False
        if send_email and user.email:
            from notifications.email_service import send_admin_password_reset_email
            email_sent = send_admin_password_reset_email(user)
            if not email_sent:
                logger.warning('admin_password_reset: notification email could not be sent to user_id=%s', user.pk)

        return Response({
            'detail': f'Password for {user.username} has been reset to their ID.',
            'email_sent': email_sent,
        })
