"""PIT enrollment destinations always belong to the acting lead and active term."""
from django.contrib.auth import get_user_model
from django.core import signing
from django.db import IntegrityError, transaction
from rest_framework.exceptions import PermissionDenied, ValidationError
from rest_framework.response import Response
from rest_framework.views import APIView

from academic_period_management.models import Semester
from academic_period_management.serializers import SchoolYearSerializer, SemesterSerializer
from academic_period_management.services import active_semester
from .academic_records.models import StudentAcademicRecord
from .academic_records.rollover import latest_records_by_student, next_academic_step, confirm_rollover, semester_key, YEAR_LEVELS
from .academic_records.serializers import (
    StudentAcademicRecordSerializer, StudentAcademicRecordWriteSerializer, StudentOptionSerializer,
)
from .academic_records.views import EnrollmentSectionPreviewView, filter_academic_records, records_queryset
from .permissions import IsPitLead
from .pit_import_scope import require_pit_import_scope, locked_student_for_pit_import

User = get_user_model()
PREVIEW_SALT = 'pit-enrollment-rollover-v1'


def rollover_source_version(record):
    return [record.pk, record.student_id, record.semester_id, record.year_level, record.section]


def is_rollover_source(record, year, active):
    target_year, target_label = next_academic_step(record.year_level, record.semester.label)
    school_year = record.semester.school_year.label
    if record.semester.label != Semester.FIRST:
        start, end = map(int, school_year.split('-'))
        school_year = f'{start + 1}-{end + 1}'
    return (target_year, target_label, school_year) == (year, active.label, active.school_year.label)


def pit_destination(user, data=None):
    active = active_semester()
    year = require_pit_import_scope(user, active)
    if data is not None:
        if not isinstance(data, dict):
            raise ValidationError('Provide an enrollment object.')
        if isinstance(data.get('semester_id'), bool) or data.get('semester_id') != active.pk:
            raise PermissionDenied('PIT enrollment requires the active semester. Refresh and review again.')
        if data.get('year_level', year) != year:
            raise PermissionDenied(f'PIT enrollment is limited to {year}.')
    return year, active


def outside_pit_students(students, semester, year):
    """Batch equivalent of the commit guard for read-only directories/previews."""
    from student_teams.models import StudentTeam
    from student_teams.team_levels import is_capstone_scope
    ids = [s.pk for s in students]
    blocked = {s.pk for s in students if s.role != 'student' or not s.is_active}
    blocked.update(StudentAcademicRecord.objects.filter(student_id__in=ids, semester=semester)
                   .exclude(year_level=year).values_list('student_id', flat=True))
    teams = StudentTeam.objects.filter(semester=semester).exclude(
        level__icontains='PIT', year_level=year)
    blocked.update(teams.filter(memberships__student_id__in=ids).values_list('memberships__student_id', flat=True))
    blocked.update(teams.filter(leader_id__in=ids).values_list('leader_id', flat=True))
    for record in latest_records_by_student(ids):
        if (semester_key(record.semester) > semester_key(semester)
                or YEAR_LEVELS.index(record.year_level) > YEAR_LEVELS.index(year)
                or is_capstone_scope(record.year_level, record.semester)):
            blocked.add(record.student_id)
    return blocked


class PitLeadAcademicRecordsView(APIView):
    permission_classes = [IsPitLead]

    def get(self, request):
        year, active = pit_destination(request.user)
        records = filter_academic_records(
            records_queryset().filter(semester=active, year_level=year), request.query_params)
        latest = {r.student_id: r for r in latest_records_by_student()}
        # Registered accounts without history can be enrolled. Existing students
        # are offered only in their own current cohort or its expected intake.
        candidates = []
        students = list(User.objects.filter(role='student', is_active=True).order_by('username'))
        blocked = outside_pit_students(students, active, year)
        for student in students:
            if student.pk in blocked:
                continue
            source = latest.get(student.pk)
            if source and not (source.semester_id == active.pk and source.year_level == year):
                if not is_rollover_source(source, year, active):
                    continue
            candidates.append(student)
        total = StudentAcademicRecord.objects.filter(semester=active, year_level=year).count()
        return Response({
            'records': StudentAcademicRecordSerializer(records, many=True).data,
            'students': StudentOptionSerializer(candidates, many=True).data,
            'school_years': SchoolYearSerializer([active.school_year], many=True).data,
            'active_semester': SemesterSerializer(active).data,
            'counts': {'all': total, 'filtered': records.count(), 'students_with_records': total},
        })

    @transaction.atomic
    def post(self, request):
        list(Semester.objects.select_for_update().order_by('pk'))
        actor = User.objects.select_for_update().get(pk=request.user.pk)
        if not actor.is_pit_lead:
            raise PermissionDenied('A PIT Lead assignment is required.')
        _, active = pit_destination(actor, request.data)
        # Account creation in this serializer is inside the same transaction as
        # validation and enrollment, so a rejected request leaves no stray user.
        serializer = StudentAcademicRecordWriteSerializer(data=request.data)
        try:
            serializer.is_valid(raise_exception=True)
            locked_student_for_pit_import(actor, serializer.validated_data['student'], active)
            record = serializer.save()
        except IntegrityError as exc:
            raise ValidationError('Enrollment changed. Refresh and review again.') from exc
        return Response({'record': StudentAcademicRecordSerializer(record).data}, status=201)


class PitLeadEnrollmentSectionPreviewView(EnrollmentSectionPreviewView):
    permission_classes = [IsPitLead]

    def post(self, request):
        year, active = pit_destination(request.user, request.data)
        rows = request.data.get('students')
        if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
            raise ValidationError('Provide student rows as objects.')
        if len(rows) > 1000:
            raise ValidationError('Provide up to 1000 student rows.')
        for row in rows:
            if row.get('year_level') != year:
                raise PermissionDenied(f'PIT enrollment is limited to {year}.')
        students = list(User.objects.filter(username__in=[r.get('id_number') for r in rows]))
        if outside_pit_students(students, active, year):
            raise PermissionDenied('A student is outside your PIT scope. Ask Admin to review the enrollment.')
        return super().post(request)


def pit_rollover_preview(user):
    year, active = pit_destination(user)
    sources = []
    latest = latest_records_by_student()
    blocked = outside_pit_students([r.student for r in latest], active, year)
    for record in latest:
        if not is_rollover_source(record, year, active):
            continue
        if record.student_id in blocked:
            continue
        sources.append(record)
    serialized = StudentAcademicRecordSerializer(sources, many=True).data
    return {
        'pit_lead_year': year,
        'source_semester': SemesterSerializer(sources[0].semester).data if sources else None,
        'target_semester': SemesterSerializer(active).data,
        'target_year_level': year,
        'is_capstone_intake': False,
        'rows': [{'record': data,
                  'promote_result': {'section': r.section if r.year_level == year else ''},
                  'target_year_level': year, 'status': 'create', 'reason': ''} for r, data in zip(sources, serialized)],
        'counts': {'all': len(sources), 'will_create': len(sources), 'already_exists': 0},
        'preview_token': signing.dumps({'actor': user.pk, 'year': year, 'semester': active.pk,
                                       'records': [rollover_source_version(r) for r in sources]}, salt=PREVIEW_SALT),
    }


@transaction.atomic
def confirm_pit_rollover(user, token):
    list(Semester.objects.select_for_update().order_by('pk'))
    actor = User.objects.select_for_update().get(pk=user.pk)
    if not actor.is_pit_lead:
        raise PermissionDenied('A PIT Lead assignment is required.')
    # Permission/scope first so a denied user gets 403, not a payload 400.
    year, active = pit_destination(actor)
    if not isinstance(token, str):
        raise ValidationError('Review the rollover preview before confirming.')
    try:
        preview = signing.loads(token, salt=PREVIEW_SALT, max_age=900)
    except signing.BadSignature as exc:
        raise ValidationError('Rollover preview expired or changed. Preview again.') from exc
    if (preview['actor'], preview['year'], preview['semester']) != (actor.pk, year, active.pk):
        raise PermissionDenied('The PIT assignment or active term changed. Preview again.')
    list(User.objects.select_for_update().filter(pk__in=[r[1] for r in preview['records']]).order_by('pk'))
    sources = list(records_queryset().select_for_update(of=('self',)).filter(pk__in=[r[0] for r in preview['records']]).order_by('pk'))
    if len(sources) != len(preview['records']):
        raise ValidationError('Source enrollment changed. Preview again.')
    actions = []
    versions = {r[0]: r for r in preview['records']}
    for record in sources:
        if rollover_source_version(record) != versions[record.pk]:
            raise ValidationError('Source enrollment changed. Preview again.')
        if not is_rollover_source(record, year, active):
            raise PermissionDenied('Rollover destination is outside your assigned PIT year and active term.')
        locked_student_for_pit_import(actor, record.student, active)
        actions.append({'record_id': record.pk, 'action': 'promote',
                        'year_level': year, 'target_semester_id': active.pk,
                        'section': record.section if record.year_level == year else ''})
    return confirm_rollover(actions, active)
