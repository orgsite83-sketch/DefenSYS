from defensys_backend.name_validation import NameQualityMixin
from django.contrib.auth import get_user_model
from django.core.validators import RegexValidator
from django.db.models.manager import BaseManager
from rest_framework import serializers

from academic_period_management.models import Semester
from academic_period_management.serializers import SchoolYearSerializer, SemesterSerializer

from .models import StudentAcademicRecord


User = get_user_model()


def student_display_name(user):
    full_name = f'{user.first_name} {user.last_name}'.strip()
    return full_name or user.username


class StudentOptionSerializer(serializers.ModelSerializer):
    name = serializers.SerializerMethodField()

    class Meta:
        model = User
        fields = ['id', 'username', 'name', 'email', 'avatar']
        read_only_fields = ['avatar']

    def get_name(self, obj):
        return student_display_name(obj)


class StudentAcademicRecordListSerializer(serializers.ListSerializer):
    def to_representation(self, data):
        from user_management.models import SectionInstructorAssignment
        from student_teams.team_levels import is_capstone_scope

        records = list(data.all() if isinstance(data, BaseManager) else data)
        scopes = {
            (record.semester_id, record.year_level, record.section)
            for record in records if record.section and record.year_level
            and not is_capstone_scope(record.year_level, record.semester)
        }
        assignments_by_scope = {}
        if scopes:
            assignments = SectionInstructorAssignment.objects.filter(
                semester_id__in={scope[0] for scope in scopes},
                year_level__in={scope[1] for scope in scopes},
                section__in={scope[2] for scope in scopes},
                is_active=True,
            ).select_related('faculty')
            for assignment in assignments:
                scope = (assignment.semester_id, assignment.year_level, assignment.section)
                assignments_by_scope.setdefault(scope, assignment)
        self.child._instructor_assignments_by_scope = assignments_by_scope
        from student_teams.models import StudentCapstoneParticipation, StudentCapstonePlacement
        latest = {}
        for participation in StudentCapstoneParticipation.objects.filter(
                student_id__in={r.student_id for r in records}).order_by('student_id', '-number'):
            latest.setdefault(participation.student_id, participation)
        placed = set(StudentCapstonePlacement.objects.filter(ended_at__isnull=True,
            participation_id__in=[p.pk for p in latest.values()]).values_list('participation_id', flat=True))
        self.child._capstone_participations_by_student = {sid: {
            'number': p.number if p.history_complete else None, 'origin': p.origin,
            'state': p.state, 'returning': p.state == 'failed',
            'has_current_team': p.state == 'active' and p.pk in placed,
        } for sid, p in latest.items()}
        return super().to_representation(records)


class StudentAcademicRecordSerializer(serializers.ModelSerializer):
    student_id = serializers.IntegerField(source='student.id', read_only=True)
    student_username = serializers.CharField(source='student.username', read_only=True)
    student_name = serializers.CharField(read_only=True)
    student_email = serializers.EmailField(source='student.email', read_only=True)
    semester_id = serializers.IntegerField(source='semester.id', read_only=True)
    semester = serializers.CharField(source='semester.label', read_only=True)
    school_year_id = serializers.IntegerField(source='semester.school_year.id', read_only=True)
    school_year = serializers.CharField(source='semester.school_year.label', read_only=True)
    display_semester = serializers.CharField(source='semester.display_name', read_only=True)
    rolled_from_id = serializers.IntegerField(source='rolled_from.id', read_only=True, allow_null=True)
    rolled_from_label = serializers.SerializerMethodField()
    instructor_name = serializers.SerializerMethodField()
    instructor_id = serializers.SerializerMethodField()
    capstone_participation = serializers.SerializerMethodField()

    class Meta:
        model = StudentAcademicRecord
        list_serializer_class = StudentAcademicRecordListSerializer
        fields = [
            'id',
            'student_id',
            'student_username',
            'student_name',
            'student_email',
            'semester_id',
            'semester',
            'school_year_id',
            'school_year',
            'display_semester',
            'year_level',
            'section',
            'instructor_name',
            'instructor_id',
            'action',
            'rolled_from_id',
            'rolled_from_label',
            'created_at',
            'capstone_participation',
        ]

    def get_capstone_participation(self, obj):
        if hasattr(self, '_capstone_participations_by_student'):
            return self._capstone_participations_by_student.get(obj.student_id)
        from student_teams.models import StudentCapstoneParticipation
        row = StudentCapstoneParticipation.objects.filter(student_id=obj.student_id).order_by('-number').first()
        if not row:
            return None
        return {'number': row.number if row.history_complete else None, 'origin': row.origin, 'state': row.state,
            'returning': row.state == 'failed',
            'has_current_team': row.state == 'active' and row.placements.filter(ended_at__isnull=True).exists()}

    def get_rolled_from_label(self, obj):
        if not obj.rolled_from_id:
            return None
        return f'{obj.rolled_from.school_year.label} - {obj.rolled_from.semester.label}'

    def get_instructor_name(self, obj):
        assignment = self._instructor_assignment(obj)
        if assignment and assignment.faculty:
            return assignment.faculty.get_full_name() or assignment.faculty.username
        return None

    def get_instructor_id(self, obj):
        assignment = self._instructor_assignment(obj)
        return assignment.faculty_id if assignment else None

    def _instructor_assignment(self, obj):
        if not obj.section or not obj.year_level or not obj.semester_id:
            return None
        from student_teams.team_levels import is_capstone_scope
        if is_capstone_scope(obj.year_level, obj.semester):
            return None
        scope = (obj.semester_id, obj.year_level, obj.section)
        if hasattr(self, '_instructor_assignments_by_scope'):
            return self._instructor_assignments_by_scope.get(scope)
        if not hasattr(self, '_instructor_assignment_cache'):
            self._instructor_assignment_cache = {}
        from user_management.models import SectionInstructorAssignment
        if scope not in self._instructor_assignment_cache:
            self._instructor_assignment_cache[scope] = SectionInstructorAssignment.objects.filter(
                semester_id=obj.semester_id, year_level=obj.year_level,
                section=obj.section, is_active=True,
            ).select_related('faculty').first()
        return self._instructor_assignment_cache[scope]


class StudentAcademicRecordWriteSerializer(NameQualityMixin, serializers.Serializer):
    student_id = serializers.IntegerField(required=False, allow_null=True)
    student_username = serializers.CharField(required=False, allow_blank=True)
    first_name = serializers.CharField(required=False, allow_blank=True)
    last_name = serializers.CharField(required=False, allow_blank=True)
    email = serializers.EmailField(required=False, allow_blank=True)
    phone_number = serializers.CharField(required=False, allow_blank=True, max_length=32)
    semester_id = serializers.IntegerField()
    year_level = serializers.ChoiceField(choices=[choice[0] for choice in StudentAcademicRecord.YEAR_LEVEL_CHOICES])
    section = serializers.CharField(required=False, allow_blank=True, max_length=80)

    def validate_phone_number(self, value):
        from notifications.sms_service import clean_phone_number
        value = clean_phone_number(value)
        if value:
            RegexValidator(r'^\+?[0-9]{7,15}$', 'Enter a valid phone number.')(value)
        return value

    def validate(self, attrs):
        student = self._student_from_attrs(attrs)
        if student.role != 'student':
            raise serializers.ValidationError({'student_id': 'Selected user is not a student.'})

        try:
            semester = Semester.objects.select_related('school_year').get(pk=attrs['semester_id'])
        except Semester.DoesNotExist as exc:
            raise serializers.ValidationError({'semester_id': 'Semester does not exist.'}) from exc
        from student_teams.section_years import enrollment_section_issue
        from academic_period_management.section_naming import resolve_section
        attrs['section'] = resolve_section(attrs.get('section', ''), semester.pk, attrs['year_level'])
        issue = enrollment_section_issue(attrs.get('section', ''), attrs['year_level'], semester)
        if issue:
            raise serializers.ValidationError({'section': issue})

        record_id = self.context.get('record_id')
        existing = StudentAcademicRecord.objects.filter(student=student, semester=semester)
        if record_id:
            existing = existing.exclude(pk=record_id)
        if existing.exists():
            raise serializers.ValidationError({'semester_id': 'This student already has a record for this semester.'})

        attrs['student'] = student
        attrs['semester'] = semester
        return attrs

    def create(self, validated_data):
        return StudentAcademicRecord.objects.create(
            student=validated_data['student'],
            semester=validated_data['semester'],
            year_level=validated_data['year_level'],
            section=' '.join((validated_data.get('section') or '').strip().split()),
        )

    def update(self, instance, validated_data):
        instance.student = validated_data['student']
        instance.semester = validated_data['semester']
        instance.year_level = validated_data['year_level']
        instance.section = ' '.join((validated_data.get('section') or '').strip().split())
        instance.save()
        return instance

    def _student_from_attrs(self, attrs):
        if attrs.get('student_id') is not None:
            try:
                return User.objects.get(pk=attrs['student_id'])
            except User.DoesNotExist as exc:
                raise serializers.ValidationError({'student_id': 'Student does not exist.'}) from exc

        username = (attrs.get('student_username') or '').strip()
        if username:
            user = User.objects.filter(username=username).first()
            if user:
                return user
            first_name = (attrs.get('first_name') or '').strip()
            last_name = (attrs.get('last_name') or '').strip()
            email = (attrs.get('email') or '').strip()
            return User.objects.create_user(
                username=username,
                password=username,
                first_name=first_name,
                last_name=last_name,
                email=email,
                phone_number=attrs.get('phone_number', ''),
                role='student',
            )

        if getattr(self, 'instance', None) and getattr(self.instance, 'student', None):
            return self.instance.student

        raise serializers.ValidationError({'student_id': 'This field is required.'})


class EnrollmentSectionPreviewRowSerializer(serializers.Serializer):
    id_number = serializers.CharField(max_length=150)
    year_level = serializers.CharField(required=False, allow_blank=True, default='', max_length=20)
    section = serializers.CharField(required=False, allow_blank=True, default='', max_length=80)


class RolloverActionSerializer(NameQualityMixin, serializers.Serializer):
    record_id = serializers.IntegerField(required=False, allow_null=True)
    username = serializers.CharField(required=False, allow_blank=True, allow_null=True, max_length=150)
    first_name = serializers.CharField(required=False, allow_blank=True, allow_null=True, max_length=150)
    last_name = serializers.CharField(required=False, allow_blank=True, allow_null=True, max_length=150)
    email = serializers.EmailField(required=False, allow_blank=True, allow_null=True)
    action = serializers.ChoiceField(choices=['promote', 'retain', 'drop', 'create'])
    year_level = serializers.CharField(required=False, allow_blank=True, allow_null=True)
    section = serializers.CharField(required=False, allow_blank=True, allow_null=True, max_length=80)
    section_resolution = serializers.DictField(required=False, allow_null=True)
    target_semester_id = serializers.IntegerField(required=False, allow_null=True, min_value=1)


class AcademicRecordsOptionsSerializer(serializers.Serializer):
    school_years = SchoolYearSerializer(many=True)
    active_semester = SemesterSerializer(allow_null=True)
    students = StudentOptionSerializer(many=True)
