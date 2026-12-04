from django.contrib.auth import get_user_model
from django.db import transaction
from django.db.models import Q
from rest_framework import serializers

from academic_period_management.models import Semester
from academic_period_management.serializers import SemesterSerializer
from user_management.academic_records.models import StudentAcademicRecord
from user_management.academic_records.serializers import StudentOptionSerializer
from .adviser_assignments import record_team_adviser_change, adviser_assignment_conflict
from .team_levels import (
    infer_year_level_from_members,
    infer_section_from_members,
    level_year as team_level_year,
    resolve_team_level,
    user_is_admin,
    user_is_pit_lead_only,
)
from defense.scheduler.models import DefenseSchedule

from .models import StudentTeam, TeamAdviserAssignment, TeamMembership, SectionAssignment
from .term_scope import (
    assert_active_semester_for_create,
    assert_team_writable,
    team_is_editable,
    term_status_for_team,
)


User = get_user_model()


def display_name(user):
    if user is None:
        return None
    full_name = f'{user.first_name} {user.last_name}'.strip()
    return full_name or user.username


def level_year(level):
    if level.startswith('1st Year'):
        return '1st Year'
    if level.startswith('2nd Year'):
        return '2nd Year'
    if level.startswith('3rd Year'):
        return '3rd Year'
    if level.startswith('4th Year'):
        return '4th Year'
    return ''


class AdviserOptionListSerializer(serializers.ListSerializer):
    def to_representation(self, data):
        from .adviser_capacity import capacity_projections
        items = list(data.all() if hasattr(data, 'all') else data)
        self.context['adviser_capacities'] = capacity_projections([item.pk for item in items])
        return super().to_representation(items)


class AdviserOptionSerializer(serializers.ModelSerializer):
    name = serializers.SerializerMethodField()
    capacity = serializers.SerializerMethodField()

    class Meta:
        model = User
        fields = ['id', 'username', 'name', 'email', 'avatar', 'capacity']
        read_only_fields = ['avatar']
        list_serializer_class = AdviserOptionListSerializer

    def get_capacity(self, obj):
        from .adviser_capacity import capacity_projections
        capacities = self.context.get('adviser_capacities')
        return capacities.get(obj.pk) if capacities is not None else capacity_projections([obj.pk])[obj.pk]

    def get_name(self, obj):
        return display_name(obj)


class TeamMemberSerializer(serializers.ModelSerializer):
    id = serializers.IntegerField(source='student.id', read_only=True)
    username = serializers.CharField(source='student.username', read_only=True)
    name = serializers.SerializerMethodField()
    email = serializers.EmailField(source='student.email', read_only=True)
    avatar = serializers.ImageField(source='student.avatar', read_only=True)
    is_enrolled = serializers.SerializerMethodField()
    capstone_participation = serializers.SerializerMethodField()

    class Meta:
        model = TeamMembership
        fields = ['id', 'username', 'name', 'email', 'avatar', 'is_leader', 'order', 'is_enrolled', 'capstone_participation']

    def get_capstone_participation(self, obj):
        if not obj.team.is_capstone:
            return None
        from .participation import member_participation, _participation_payload
        batched = self.context.get('_member_participations')
        if batched is not None and obj.team_id in batched['team_ids']:
            return batched['rows'].get((obj.team_id, obj.student_id)) or _participation_payload(None)
        return member_participation(obj.team, obj.student_id)

    def get_name(self, obj):
        return display_name(obj.student)

    def get_is_enrolled(self, obj):
        context = self.context
        cache = context.setdefault('_enrollment_by_term', {})
        term_id = obj.team.semester_id
        if term_id not in cache:
            cache[term_id] = set(StudentAcademicRecord.objects.filter(
                semester_id=term_id).values_list('student_id', flat=True))
        return obj.student_id in cache[term_id]


class StudentTeamSerializer(serializers.ModelSerializer):
    def _selected_pit_event(self, team):
        if 'selected_pit_event' in self.context:
            return self.context['selected_pit_event']
        from defense.scheduler.models import PitEventGradingConfig
        request = self.context.get('request')
        params = request.query_params if request else {}
        label = params.get('event_name') or params.get('stage') or params.get('selected_stage')
        cache = self.context.setdefault('_roster_events', {})
        key = (team.semester_id, team.year_level, label)
        if key not in cache:
            cache[key] = PitEventGradingConfig.objects.filter(semester_id=team.semester_id,
                year_level=team.year_level, event_name__iexact=label).first() if label else None
        return cache[key]

    def to_representation(self, instance):
        result = super().to_representation(instance)
        if instance.is_pit:
            from .roster_workspace import display_for
            event = self._selected_pit_event(instance)
            result.update(display_for(instance, event))
        elif instance.is_capstone:
            context = result['defense_context']
            result['current_defense_stage'] = context['current_stage']
            result['ready_for_stage'] = context['ready_for_stage']
        from grading.grades.student_visibility import student_team_payload
        actor = getattr(self.context.get('request'), 'user', None)
        return student_team_payload(result, actor, instance)

    leader_id = serializers.IntegerField(source='leader.id', read_only=True)
    leader_username = serializers.CharField(source='leader.username', read_only=True)
    leader_name = serializers.SerializerMethodField()
    adviser_id = serializers.IntegerField(source='adviser.id', read_only=True, allow_null=True)
    adviser_username = serializers.CharField(source='adviser.username', read_only=True, allow_null=True)
    adviser_name = serializers.SerializerMethodField()
    semester_id = serializers.IntegerField(source='semester.id', read_only=True)
    semester = serializers.CharField(source='semester.label', read_only=True)
    school_year = serializers.CharField(source='semester.school_year.label', read_only=True)
    display_semester = serializers.CharField(source='semester.display_name', read_only=True)
    member_ids = serializers.SerializerMethodField()
    members = TeamMemberSerializer(source='memberships', many=True, read_only=True)
    member_count = serializers.SerializerMethodField()
    is_capstone = serializers.BooleanField(read_only=True)
    deliverable_count = serializers.SerializerMethodField()
    defense_context = serializers.SerializerMethodField()
    term_status = serializers.SerializerMethodField()
    is_editable = serializers.SerializerMethodField()
    instructor_name = serializers.SerializerMethodField()
    instructors = serializers.SerializerMethodField()
    system_name = serializers.SerializerMethodField()
    project_manager_name = serializers.SerializerMethodField()
    pit_event_name = serializers.SerializerMethodField()
    project_version = serializers.IntegerField(read_only=True)

    class Meta:
        model = StudentTeam
        fields = [
            'id',
            'name',
            'project_title',
            'setup_pending',
            'project_pending',
            'project_version',
            'level',
            'year_level',
            'section',
            'semester_id',
            'semester',
            'school_year',
            'display_semester',
            'leader_id',
            'leader_username',
            'leader_name',
            'adviser_id',
            'adviser_username',
            'adviser_name',
            'instructor_name',
            'instructors',
            'member_ids',
            'members',
            'member_count',
            'status',
            'capstone_phase',
            'ready_for_stage',
            'current_defense_stage',
            'pit_event_name',
            'is_capstone',
            'deliverable_count',
            'defense_context',
            'term_status',
            'is_editable',
            'system_name',
            'project_manager_name',
            'created_at',
            'updated_at',
        ]

    def get_leader_name(self, obj):
        return display_name(obj.leader)

    def get_adviser_name(self, obj):
        return display_name(obj.adviser)

    def get_instructor_name(self, obj):
        instructors = self.get_instructors(obj)
        return instructors[0]['faculty_name'] if instructors else None

    def get_instructors(self, obj):
        if obj.is_capstone or not obj.section:
            return []
        from user_management.models import SectionInstructorAssignment
        from user_management.serializers import SectionInstructorAssignmentSerializer
        from student_teams.team_levels import normalize_year_level
        key = (obj.semester_id, normalize_year_level(obj.year_level), obj.section)
        cache = self.context.setdefault('_section_instructors', {})
        if key not in cache:
            assignments = SectionInstructorAssignment.objects.filter(
                semester_id=key[0], year_level=key[1], section=key[2],
                is_active=True, faculty__is_active=True,
            ).select_related('faculty', 'semester__school_year', 'assigned_by')
            cache[key] = list(SectionInstructorAssignmentSerializer(assignments, many=True).data)
        return cache[key]

    def _section_display(self, obj):
        """team_display plus the SectionAssignment fallback, read once per team.

        Both system_name and project_manager_name need it; the fallback row is
        shared by every team in the same section and term.
        """
        if '_section_display' in obj.__dict__:
            return obj.__dict__['_section_display']
        from repository.section_concepts.services import team_display
        shared = team_display(obj)
        if not shared:
            assignments = self.context.setdefault('_section_assignments', {})
            key = (obj.section, obj.semester_id)
            if key not in assignments:
                assignments[key] = SectionAssignment.objects.filter(
                    section=obj.section, semester_id=obj.semester_id,
                ).select_related('project_manager').first()
            assignment = assignments[key]
            shared = None if assignment is None else {
                'system_name': assignment.system_name,
                'project_manager_name': display_name(assignment.project_manager)
                    if assignment.project_manager else None,
            }
        obj.__dict__['_section_display'] = shared
        return shared

    def get_system_name(self, obj):
        if not obj.section:
            return None
        shared = self._section_display(obj)
        return shared['system_name'] if shared else None

    def get_project_manager_name(self, obj):
        if not obj.section:
            return None
        shared = self._section_display(obj)
        return shared['project_manager_name'] if shared else None

    def get_member_ids(self, obj):
        return [membership.student_id for membership in obj.memberships.all()]

    def get_member_count(self, obj):
        return len(obj.memberships.all())

    def get_deliverable_count(self, obj):
        if not obj.is_capstone:
            return 0
        from .capstone_context import stage_context
        return stage_context(obj)['deliverable_count']

    def get_pit_event_name(self, obj):
        if not obj.is_pit:
            return None
        if obj.current_defense_stage:
            return obj.current_defense_stage
        schedule = (
            DefenseSchedule.objects.filter(
                team=obj,
                scope=DefenseSchedule.SCOPE_PIT,
            )
            .order_by('scheduled_date', 'start_time')
            .first()
        )
        if schedule and schedule.stage_label:
            return schedule.stage_label
        return None

    def get_defense_context(self, obj):
        from repository.deliverables.concepts import stage_for, summary as concept_summary
        if obj.is_capstone:
            from .capstone_context import stage_context
            context = stage_context(obj)
            stage_label = context['current_stage']
            from repository.deliverables.concepts import stage_for, summary as concept_summary
            stages = self.context.setdefault('_concept_stage_cache', {})
            if stage_label not in stages:
                stages[stage_label] = stage_for(obj, stage_label) if stage_label else None
            stage = stages[stage_label]
            concept_workflow = concept_summary(obj, stage) if stage else None
            return {**context, 'concept_workflow': concept_workflow}
        event = self._selected_pit_event(obj)
        if event:
            return self._pit_event_defense_context(obj, event)
        schedule = (
            DefenseSchedule.objects.filter(
                team=obj,
                scope=DefenseSchedule.SCOPE_PIT,
                status=DefenseSchedule.STATUS_SCHEDULED,
            )
            .order_by('scheduled_date', 'start_time')
            .first()
        )
        if schedule:
            return {
                'is_pit': True,
                'concept_workflow': concept_summary(obj, stage_for(obj, schedule.stage_label)),
                'event_label': (schedule.stage_label or '').strip(),
                'scheduled_date': schedule.scheduled_date.isoformat() if schedule.scheduled_date else '',
            }
        if obj.current_defense_stage:
            return {
                'is_pit': True,
                'concept_workflow': concept_summary(obj, stage_for(obj, obj.current_defense_stage)),
                'event_label': obj.current_defense_stage.strip(),
                'scheduled_date': '',
            }
        from defense.scheduler.event_scope import pit_events_for_team
        first_concept_event = pit_events_for_team(obj).filter(concept_config__enabled=True).order_by('id').first()
        return {
            'is_pit': True,
            'concept_workflow': concept_summary(obj, first_concept_event),
            'event_label': first_concept_event.event_name if first_concept_event else 'No PIT event scheduled',
            'scheduled_date': '',
        }

    def _pit_event_defense_context(self, team, event):
        """Read event-specific counts using the scheduler's clearance rules."""
        from defense.scheduler.pit_config import pit_endorsement_required
        from repository.deliverables.concepts import enabled, pit_ready, summary
        from repository.deliverables.services import required_complete
        from .pit_rosters import endorsed

        schedules = list(DefenseSchedule.objects.filter(
            team=team, semester_id=team.semester_id, scope=DefenseSchedule.SCOPE_PIT,
            project_version=team.project_version, event_name__iexact=event.event_name,
            status__in=(DefenseSchedule.STATUS_SCHEDULED, DefenseSchedule.STATUS_DONE),
        ).order_by('scheduled_date', 'start_time'))
        scheduled = next((s for s in schedules if s.status == DefenseSchedule.STATUS_SCHEDULED), None)
        concept_enabled = enabled(event)
        if event.is_officially_complete:
            status = 'completed'
        elif scheduled:
            status = 'scheduled'
        elif concept_enabled:
            status = 'ready' if pit_ready(team, event) else 'preparing'
        elif schedules:
            status = 'completed'
        elif not pit_endorsement_required(event) or (
                endorsed(team, event.event_name) and required_complete(team, event.event_name)):
            status = 'ready'
        else:
            status = 'preparing'
        return {
            'is_pit': True,
            'concept_workflow': summary(team, event),
            'event_label': event.event_name,
            'scheduling_status': status,
            'scheduled_date': scheduled.scheduled_date.isoformat() if scheduled else '',
        }

    def _active_semester(self):
        # One lookup per serialization instead of two per team.
        if '_active_semester' not in self.context:
            from .term_scope import get_active_semester
            self.context['_active_semester'] = get_active_semester()
        return self.context['_active_semester']

    def get_term_status(self, obj):
        return term_status_for_team(obj, active=self._active_semester())

    def get_is_editable(self, obj):
        user = self.context.get('user')
        if user is None:
            return False
        return team_is_editable(user, obj, active=self._active_semester())


class Capstone2ConfirmationSerializer(serializers.Serializer):
    confirmed = serializers.BooleanField()
    reference = serializers.CharField(required=False, allow_blank=True, max_length=500)
    request_id = serializers.UUIDField()


class StudentTeamWriteSerializer(serializers.Serializer):
    capstone2_confirmation = Capstone2ConfirmationSerializer(required=False, write_only=True)
    name = serializers.CharField(max_length=120)
    project_title = serializers.CharField(required=False, allow_blank=True, max_length=255)
    level = serializers.ChoiceField(
        choices=[choice[0] for choice in StudentTeam.LEVEL_CHOICES],
        required=False,
        allow_blank=True,
    )
    year_level = serializers.CharField(required=False, allow_blank=True, max_length=20)
    section = serializers.CharField(required=False, allow_blank=True, max_length=80)
    semester_id = serializers.IntegerField(required=False)
    leader_id = serializers.IntegerField()
    member_ids = serializers.ListField(child=serializers.IntegerField(), min_length=1, max_length=4)
    adviser_id = serializers.IntegerField(required=False, allow_null=True)
    status = serializers.ChoiceField(
        choices=[choice[0] for choice in StudentTeam.STATUS_CHOICES],
        required=False,
    )
    capstone_phase = serializers.ChoiceField(
        choices=[choice[0] for choice in StudentTeam.PHASE_CHOICES],
        read_only=True,
    )
    ready_for_stage = serializers.CharField(required=False, allow_blank=True, allow_null=True, max_length=80)
    current_defense_stage = serializers.CharField(required=False, allow_blank=True, allow_null=True, max_length=80)
    adviser_change_reason = serializers.CharField(
        required=False,
        allow_blank=True,
        max_length=255,
        write_only=True,
    )

    def validate(self, attrs):
        member_ids = list(dict.fromkeys(attrs['member_ids']))
        attrs['member_ids'] = member_ids
        if self.instance:
            from .pit_rosters import protect_membership
            protect_membership(self.instance, member_ids, attrs['leader_id'],
                name=attrs.get('name'), section=attrs.get('section'))

        if attrs['leader_id'] not in member_ids:
            raise serializers.ValidationError({'leader_id': 'Leader must be included in team members.'})

        members = list(User.objects.filter(pk__in=member_ids, role='student'))
        if len(members) != len(member_ids):
            raise serializers.ValidationError({'member_ids': 'All members must be valid student users.'})

        try:
            attrs['leader'] = User.objects.get(pk=attrs['leader_id'], role='student')
        except User.DoesNotExist as exc:
            raise serializers.ValidationError({'leader_id': 'Leader must be a valid student user.'}) from exc

        adviser_id = attrs.get('adviser_id')
        attrs['adviser'] = None
        if adviser_id:
            try:
                attrs['adviser'] = User.objects.get(pk=adviser_id, role__in=['faculty', 'admin'])
            except User.DoesNotExist as exc:
                raise serializers.ValidationError({'adviser_id': 'Adviser must be a valid faculty or admin user.'}) from exc
        if self.instance and self.instance.adviser_id != adviser_id:
            reason = adviser_assignment_conflict(self.instance, adviser_id)
            if reason:
                raise serializers.ValidationError({'adviser_id': reason})

        semester = self._resolve_semester(attrs)
        attrs['semester'] = semester
        if adviser_id and (not self.instance or self.instance.adviser_id != adviser_id):
            from .adviser_assignments import validate_adviser_capacity
            from django.core.exceptions import ValidationError as ModelValidationError
            candidate = self.instance or StudentTeam(level=attrs.get('level', ''), semester=semester)
            if attrs.get('capstone2_confirmation') and self.context.get('manual_team_entry') and self.instance is None:
                from .manual_capstone import capacity_candidate
                candidate = capacity_candidate(attrs)
            try:
                validate_adviser_capacity(candidate, adviser_id)
            except ModelValidationError as exc:
                raise serializers.ValidationError({'adviser_id': exc.message_dict['adviser']})

        user = self.context.get('assigned_by') or self.context.get('user')
        self._assert_write_scope(semester, self.instance)
        if self.instance is not None:
            if not attrs.get('level'):
                attrs['level'] = self.instance.level
            if not attrs.get('year_level'):
                attrs['year_level'] = self.instance.year_level
        from .team_levels import normalize_year_level

        if user_is_admin(user):
            if not normalize_year_level(attrs.get('year_level', '')):
                inferred, year_issues = infer_year_level_from_members(
                    member_ids,
                    semester,
                    leader_id=attrs['leader_id'],
                )
                if year_issues:
                    raise serializers.ValidationError({'member_ids': year_issues})
                attrs['year_level'] = inferred
            if not attrs.get('section') and not self.context.get('preserve_section'):
                section, section_issues = infer_section_from_members(
                    member_ids,
                    semester,
                    required=False,
                )
                if section_issues:
                    raise serializers.ValidationError({'member_ids': section_issues})
                if section:
                    attrs['section'] = section
        elif user_is_pit_lead_only(user):
            inferred, year_issues = infer_year_level_from_members(
                member_ids,
                semester,
                leader_id=attrs['leader_id'],
            )
            if year_issues:
                raise serializers.ValidationError({'member_ids': year_issues})
            pit_year = (getattr(user, 'pit_lead_year', None) or '').strip()
            if pit_year and inferred != pit_year:
                raise serializers.ValidationError({
                    'member_ids': f'Students are enrolled in {inferred} but your PIT scope is {pit_year}.'
                })
            attrs['year_level'] = inferred
            if not self.context.get('preserve_section'):
                section, section_issues = infer_section_from_members(
                    member_ids, semester, required=False)
                if section_issues:
                    raise serializers.ValidationError({'member_ids': section_issues})
                if section:
                    attrs['section'] = section

        if user and (user_is_admin(user) or user_is_pit_lead_only(user)):
            if not (self.context.get('section_import') and attrs.get('level')):
                try:
                    attrs['level'] = resolve_team_level(
                        user=user,
                        year_level=attrs.get('year_level', ''),
                        level=attrs.get('level', ''),
                        member_ids=member_ids,
                        semester=semester,
                        leader_id=attrs['leader_id'],
                    )
                except ValueError as exc:
                    raise serializers.ValidationError({'level': str(exc)}) from exc
        elif not attrs.get('level'):
            raise serializers.ValidationError({'level': 'This field is required.'})

        attrs['year_level'] = attrs.get('year_level') or team_level_year(attrs['level'])
        if self.context.get('section_import'):
            import_section = ' '.join((self.context.get('import_section') or '').strip().split())
            if import_section:
                attrs['section'] = import_section
        from academic_period_management.section_naming import resolve_section
        attrs['section'] = resolve_section(attrs.get('section', ''), semester.pk, attrs['year_level'])
        if 'Capstone' in attrs['level']:
            from .section_years import capstone_section_issue, capstone_year_issue
            issue = capstone_year_issue(attrs['year_level'], semester)
            if issue:
                raise serializers.ValidationError({'year_level': issue})
            issue = capstone_section_issue(attrs['section'], attrs['year_level'])
            if issue:
                raise serializers.ValidationError({'section': issue})
        if self.context.get('formation'):
            from .formation_access import check_member_sections, is_manager
            if not is_manager(user):
                check_member_sections(user, semester, attrs['level'], attrs['section'], member_ids,
                                      importing=self.context.get('roster_import', False))

        if user_is_pit_lead_only(user) and 'Capstone' in attrs['level']:
            raise serializers.ValidationError({'level': 'PIT Leads can only manage PIT teams.'})

        confirmation = attrs.get('capstone2_confirmation')
        if confirmation:
            if not self.context.get('manual_team_entry') or 'Capstone' not in attrs['level']:
                raise serializers.ValidationError({'capstone2_confirmation': 'This confirmation is only available for manual Capstone 2 placement.'})
            from .manual_capstone import validate_confirmation
            validate_confirmation(user, semester, set(member_ids), confirmation, target=self.instance)
            if self.instance is None:
                if attrs.get('status', StudentTeam.STATUS_PENDING) != StudentTeam.STATUS_PENDING:
                    raise serializers.ValidationError({'status': 'New registration cannot assign an academic result.'})
                if not attrs.get('project_title', '').strip():
                    raise serializers.ValidationError({'project_title': 'Enter the existing approved project title.'})
                if attrs.get('ready_for_stage') or attrs.get('current_defense_stage'):
                    raise serializers.ValidationError('Registration cannot mark a stage ready or completed.')

        if 'Capstone' in attrs['level'] and not confirmation:
            from .participation import validate_roster
            validate_roster(set(member_ids), semester, team=self.instance)

        if not confirmation and self.instance is None and attrs.get('level') and 'Capstone' in attrs['level']:
            from academic_period_management.capstone_mode import assert_capstone_team_creation_allowed
            try:
                assert_capstone_team_creation_allowed(semester)
            except ValueError as exc:
                raise serializers.ValidationError({'non_field_errors': [str(exc)]}) from exc

        from .roster_enrollment import require_roster_enrollment
        require_roster_enrollment(member_ids, semester)

        self._assert_members_available(
            member_ids, semester, attrs['level'],
            attrs.get('current_defense_stage'),
            self.instance.pk if self.instance else None,
        )

        existing = StudentTeam.objects.filter(name=attrs['name'], level=attrs['level'], semester=semester)
        team_id = self.instance.pk if self.instance else self.context.get('team_id')
        if team_id:
            existing = existing.exclude(pk=team_id)
        if existing.exists():
            raise serializers.ValidationError({'name': 'A team with this name already exists for this level.'})

        return attrs

    def _ensure_adviser_role(self, adviser, changed_by=None):
        if adviser and getattr(adviser, 'role', None) in ('faculty', 'admin') and not getattr(adviser, 'is_adviser', False):
            from user_management.role_assignments import record_role_changes, snapshot_role_flags
            before_flags = snapshot_role_flags(adviser)
            adviser.is_adviser = True
            adviser.save(update_fields=['is_adviser'])
            record_role_changes(adviser, before_flags, changed_by=changed_by)

    def _assert_write_scope(self, semester, instance=None):
        user = self.context.get('assigned_by') or self.context.get('user')
        assert_active_semester_for_create(user, semester)
        if instance is not None:
            if self.context.get('formation'):
                from .formation_access import require_formation_scope
                if instance.semester_id != semester.pk or term_status_for_team(instance) != 'active':
                    raise serializers.ValidationError('Historical teams cannot be changed by an import.')
                require_formation_scope(user, semester, instance.level, instance.section)
            else:
                assert_team_writable(user, instance)

    @transaction.atomic
    def create(self, validated_data):
        confirmation = validated_data.pop('capstone2_confirmation', None)
        if confirmation:
            # The normal create method already owns the transaction. Lock the
            # same resources before recognizing/reconciling source identities.
            list(Semester.objects.select_for_update().order_by('pk'))
            self._lock_members(validated_data['member_ids'], validated_data['semester'])
            from .manual_capstone import reconcile_source
            existing = reconcile_source(validated_data, self.context.get('assigned_by') or self.context.get('user'),
                                        confirmation, self.initial_data)
            if existing:
                self._ensure_adviser_role(existing.adviser,
                    changed_by=self.context.get('assigned_by') or self.context.get('user'))
                return existing
        list(Semester.objects.select_for_update().order_by('pk'))
        from .adviser_assignments import validate_adviser_capacity
        from django.core.exceptions import ValidationError as ModelValidationError
        try:
            from .manual_capstone import capacity_candidate
            candidate = capacity_candidate(validated_data) if confirmation else StudentTeam(level=validated_data['level'], semester=validated_data['semester'])
            validate_adviser_capacity(candidate,
                getattr(validated_data.get('adviser'), 'pk', None))
        except ModelValidationError as exc:
            raise serializers.ValidationError({'adviser_id': exc.message_dict['adviser']})
        self._assert_write_scope(validated_data['semester'])
        self._lock_event(validated_data)
        member_ids = validated_data.pop('member_ids')
        self._lock_members(member_ids, validated_data['semester'])
        reason = validated_data.pop('adviser_change_reason', '')
        from .manual_capstone import recorded_intake_id
        team = StudentTeam.objects.create(
            name=validated_data['name'],
            project_title=(validated_data.get('project_title', '') if (validated_data.get('setup_pending') or validated_data.get('project_pending'))
                           else validated_data.get('project_title') or validated_data['name']),
            setup_pending=validated_data.get('setup_pending', False),
            project_pending=validated_data.get('project_pending', validated_data.get('setup_pending', False)),
            concept_assignment=validated_data.get('concept_assignment', {}),
            level=validated_data['level'],
            year_level=validated_data['year_level'],
            section=validated_data.get('section', ''),
            semester=validated_data['semester'],
            capstone_registration_semester=validated_data['semester'] if confirmation else None,
            intake_semester_id=recorded_intake_id(member_ids) if confirmation else None,
            leader=validated_data['leader'],
            adviser=validated_data.get('adviser'),
            status=validated_data.get('status', StudentTeam.STATUS_PENDING),
            capstone_phase=StudentTeam.PHASE_ACTIVE if 'Capstone' in validated_data['level'] else None,
            ready_for_stage=validated_data.get('ready_for_stage') or None,
            current_defense_stage=validated_data.get('current_defense_stage') or None,
        )
        self._sync_members(team, member_ids, validated_data['leader'].id)
        if confirmation:
            from .manual_capstone import confirm
            confirm(team, set(member_ids), self.context.get('assigned_by') or self.context.get('user'),
                    confirmation, self.initial_data)
        elif team.is_capstone:
            from .participation import confirm_roster
            confirm_roster(team, set(member_ids), actor=self.context.get('assigned_by') or self.context.get('user'))
        # Capture staff-supplied input explicitly. Display titles may later be
        # replaced by a panel selection and must never seed another hearing.
        from .concept_policy import contexts_for, context_key
        contexts = contexts_for(team)
        if team.is_pit and team.current_defense_stage:
            contexts = contexts.filter(event_name=team.current_defense_stage)
        concept_stage = contexts.first()
        if concept_stage:
            if not team.concept_assignment:
                title = (validated_data.get('project_title') or '').strip()
                team.concept_assignment = {'mode': 'proposals', 'seed_title': title,
                    'project_version': team.project_version, 'context_key': context_key(concept_stage)}
            team.project_pending = True
            team.save(update_fields=['concept_assignment', 'project_pending', 'updated_at'])
        assigned_by = self.context.get('assigned_by') or self.context.get('user')
        self._ensure_adviser_role(team.adviser, changed_by=assigned_by)
        record_team_adviser_change(
            team,
            None,
            team.adviser,
            assigned_by=assigned_by,
            reason=reason,
        )
        return team

    @transaction.atomic
    def update(self, instance, validated_data):
        confirmation = validated_data.pop('capstone2_confirmation', None)
        list(Semester.objects.select_for_update().order_by('pk'))
        instance = StudentTeam.objects.select_for_update().get(pk=instance.pk)
        self._assert_write_scope(validated_data['semester'], instance)
        self._lock_event(validated_data)
        adviser_id = getattr(validated_data.get('adviser'), 'pk', None)
        if instance.adviser_id != adviser_id:
            from .adviser_assignments import validate_adviser_capacity
            from django.core.exceptions import ValidationError as ModelValidationError
            try:
                validate_adviser_capacity(instance, adviser_id)
            except ModelValidationError as exc:
                raise serializers.ValidationError({'adviser_id': exc.message_dict['adviser']})
            reason = adviser_assignment_conflict(instance, adviser_id)
            if reason:
                raise serializers.ValidationError({'adviser_id': reason})
        member_ids = validated_data.pop('member_ids')
        self._lock_members(member_ids, validated_data['semester'])
        reason = validated_data.pop('adviser_change_reason', '')
        previous_adviser_id = instance.adviser_id
        previous_project_title = instance.project_title
        previous_section = instance.section
        from .pit_rosters import protect_membership
        protect_membership(instance, member_ids, validated_data['leader'].pk,
            name=validated_data['name'], section=validated_data.get('section', ''))
        instance.name = validated_data['name']
        instance.project_title = validated_data.get('project_title') or ('' if instance.project_pending else validated_data['name'])
        if validated_data.get('project_title'):
            instance.project_pending = False
        instance.level = validated_data['level']
        instance.year_level = validated_data['year_level']
        instance.section = validated_data.get('section', '')
        instance.semester = validated_data['semester']
        instance.leader = validated_data['leader']
        instance.adviser = validated_data.get('adviser')
        instance.status = validated_data.get('status', instance.status)
        # Term activation owns the phase. Roster edits preserve it.
        instance.ready_for_stage = validated_data.get('ready_for_stage') or None
        instance.current_defense_stage = validated_data.get('current_defense_stage') or None
        from .concept_policy import contexts_for, context_key
        from repository.deliverables.concepts import latest_round
        contexts = contexts_for(instance)
        if instance.is_pit and instance.current_defense_stage:
            contexts = contexts.filter(event_name=instance.current_defense_stage)
        concept_stage = contexts.first()
        if concept_stage:
            current = latest_round(instance, concept_stage)
            if not current and validated_data.get('project_title') and instance.project_title != previous_project_title:
                instance.concept_assignment = {'mode': 'proposals', 'seed_title': instance.project_title,
                    'project_version': instance.project_version, 'context_key': context_key(concept_stage)}
            if not current or current.verdict not in ('approved', 'approved_with_revisions'):
                instance.project_pending = True
        instance.save()
        from .continuation_sections import mark_admin_section_change
        mark_admin_section_change(instance, previous_section)
        self._sync_members(instance, member_ids, validated_data['leader'].id)
        if confirmation:
            from .manual_capstone import confirm
            confirm(instance, set(member_ids), self.context.get('assigned_by') or self.context.get('user'),
                    confirmation, self.initial_data)
        elif instance.is_capstone:
            from .participation import confirm_roster
            confirm_roster(instance, set(member_ids), actor=self.context.get('assigned_by') or self.context.get('user'))
        assigned_by = self.context.get('assigned_by') or self.context.get('user')
        self._ensure_adviser_role(instance.adviser, changed_by=assigned_by)
        record_team_adviser_change(
            instance,
            previous_adviser_id,
            instance.adviser,
            assigned_by=assigned_by,
            reason=reason,
        )
        return instance

    def _resolve_semester(self, attrs):
        active = Semester.objects.select_related('school_year').filter(is_active=True).first()
        if active is None:
            raise serializers.ValidationError({'semester_id': 'No active semester is configured.'})

        semester_id = attrs.get('semester_id')
        if semester_id and semester_id != active.id:
            raise serializers.ValidationError({
                'semester_id': 'Teams can only be created or updated on the active semester.',
            })

        return active

    @staticmethod
    def _lock_members(member_ids, semester):
        # Lock stable student rows: membership rows do not exist yet on creation.
        # Ordering ensures overlapping concurrent assignments lock consistently.
        list(User.objects.select_for_update().filter(pk__in=member_ids).order_by('pk'))
        from .roster_enrollment import require_roster_enrollment
        require_roster_enrollment(member_ids, semester, lock=True)

    @staticmethod
    def _lock_event(data):
        if 'PIT' in data.get('level', '').upper() and data.get('current_defense_stage'):
            from defense.scheduler.models import PitEventGradingConfig
            event = PitEventGradingConfig.objects.select_for_update().filter(
                semester=data['semester'], event_name=data['current_defense_stage']).first()
            if event and event.year_level != data['year_level']:
                raise serializers.ValidationError({'current_defense_stage': 'Select an event from this PIT year level.'})

    @staticmethod
    def _assert_members_available(member_ids, semester, level, event_name, team_id=None):
        conflicts = TeamMembership.objects.filter(
            student_id__in=member_ids, team__semester=semester,
        ).exclude(team_id=team_id)
        if 'PIT' in level.upper():
            from .membership_policy import allows_multiple, pit_event_memberships
            if allows_multiple(semester, event_name):
                return
            conflicts = conflicts.filter(team__level__icontains='PIT')
            event_name = (event_name or '').strip()
            conflicts = pit_event_memberships(conflicts, event_name)
        else:
            conflicts = conflicts.filter(team__level__icontains='Capstone')
        conflict = conflicts.select_related('team', 'student').first()
        if conflict:
            rule = 'one PIT team per event' if 'PIT' in level.upper() else 'one Capstone team'
            raise serializers.ValidationError({
                'member_ids': f'{display_name(conflict.student)} is already assigned to team '
                f'"{conflict.team.name}". A student can only be in {rule} per semester.',
            })

    @transaction.atomic
    def _sync_members(self, team, member_ids, leader_id):
        self._lock_members(member_ids, team.semester)
        # Recheck after locking, including when another request assigned a student
        # between serializer validation and saving. Never delete another team's roster.
        self._assert_members_available(
            member_ids, team.semester, team.level, team.current_defense_stage, team.pk,
        )
        team.memberships.all().delete()

        # Create new memberships
        memberships = [
            TeamMembership(
                team=team,
                student_id=student_id,
                is_leader=student_id == leader_id,
                order=index,
            )
            for index, student_id in enumerate(member_ids)
        ]
        TeamMembership.objects.bulk_create(memberships)

        # Update the student academic records' section to match the team's section
        if team.section and not self.context.get('preserve_academic_sections'):
            StudentAcademicRecord.objects.filter(
                student_id__in=member_ids,
                semester=team.semester,
            ).update(section=team.section)


class BulkTeamRowSerializer(serializers.Serializer):
    team_name = serializers.CharField(required=False, default='', allow_blank=True, max_length=120)
    group_key = serializers.CharField(required=False, allow_blank=True, max_length=255)
    # Import layout metadata survives XLSX normalization and draft export. It
    # describes a module/project column; it does not select an academic track.
    project_kind = serializers.ChoiceField(choices=['project', 'module'], required=False, allow_blank=True)
    project_title = serializers.CharField(required=False, allow_blank=True, max_length=255)
    current_defense_stage = serializers.CharField(required=False, allow_blank=True, max_length=120)
    level = serializers.CharField(required=False, allow_blank=True, max_length=30)
    year_level = serializers.CharField(required=False, allow_blank=True, max_length=20)
    section = serializers.CharField(required=False, allow_blank=True, max_length=80)
    member_ids = serializers.ListField(child=serializers.CharField(), min_length=1, max_length=4)
    leader_id = serializers.CharField()
    system_name = serializers.CharField(required=False, allow_blank=True, max_length=255)
    project_manager = serializers.CharField(required=False, allow_blank=True, max_length=255)
    adviser_name = serializers.CharField(required=False, allow_blank=True)
    adviser_id = serializers.CharField(required=False, allow_blank=True)
    instructor_name = serializers.CharField(required=False, allow_blank=True)

    def validate(self, attrs):
        if hasattr(self, 'initial_data') and isinstance(self.initial_data, dict):
            allowed_fields = set(self.fields.keys())
            extra_fields = set(self.initial_data.keys()) - allowed_fields
            if extra_fields:
                raise serializers.ValidationError(
                    f"Unexpected column(s) detected: {', '.join(sorted(extra_fields))}. "
                    "Please use the correct CSV template."
                )

        user = self.context.get('user')
        if user:
            if self.context.get('section_import') and attrs.get('level'):
                attrs['year_level'] = attrs.get('year_level') or team_level_year(attrs['level'])
            elif attrs.get('level') or attrs.get('year_level'):
                try:
                    attrs['level'] = resolve_team_level(
                        user=user,
                        year_level=attrs.get('year_level', ''),
                        level=attrs.get('level', ''),
                    )
                except ValueError as exc:
                    raise serializers.ValidationError({'level': str(exc)}) from exc
                attrs['year_level'] = team_level_year(attrs['level'])
        if attrs.get('current_defense_stage') and 'PIT' not in attrs.get('level', '').upper():
            raise serializers.ValidationError({'current_defense_stage': 'Event imports are only available for PIT teams.'})
        return attrs


class TeamAdviserAssignmentSerializer(serializers.ModelSerializer):
    team_id = serializers.IntegerField(source='team.id', read_only=True)
    team_name = serializers.CharField(source='team.name', read_only=True)
    project_title = serializers.CharField(source='team.project_title', read_only=True)
    team_level = serializers.CharField(source='team.level', read_only=True)
    year_level = serializers.CharField(source='team.year_level', read_only=True)
    semester = serializers.CharField(source='team.semester.display_name', read_only=True)
    adviser_id = serializers.IntegerField(source='adviser.id', read_only=True, allow_null=True)
    adviser_name = serializers.SerializerMethodField()
    assigned_by_id = serializers.IntegerField(source='assigned_by.id', read_only=True, allow_null=True)
    assigned_by_name = serializers.SerializerMethodField()
    is_current = serializers.SerializerMethodField()

    class Meta:
        model = TeamAdviserAssignment
        fields = [
            'id',
            'team_id',
            'team_name',
            'project_title',
            'team_level',
            'year_level',
            'semester',
            'adviser_id',
            'adviser_name',
            'assigned_by_id',
            'assigned_by_name',
            'assigned_at',
            'ended_at',
            'reason',
            'is_current',
        ]

    def get_adviser_name(self, obj):
        return display_name(obj.adviser) if obj.adviser_id else 'Unassigned'

    def get_assigned_by_name(self, obj):
        return display_name(obj.assigned_by) if obj.assigned_by_id else None

    def get_is_current(self, obj):
        return obj.ended_at is None


class StudentTeamOptionsSerializer(serializers.Serializer):
    active_semester = SemesterSerializer(allow_null=True)
    students = StudentOptionSerializer(many=True)
    advisers = AdviserOptionSerializer(many=True)


class SectionDetailsWriteSerializer(serializers.Serializer):
    expected_section = serializers.CharField(max_length=80)
    section = serializers.CharField(max_length=80)
    system_name = serializers.CharField(max_length=255, required=False, allow_blank=True)
    project_manager_id = serializers.IntegerField(required=False, allow_null=True, min_value=1)
    concept_policy_changes = serializers.ListField(child=serializers.DictField(), required=False)
    confirm_concept_changes = serializers.BooleanField(required=False, default=False)

    def validate_section(self, value):
        return ' '.join(value.split())


class SectionAssignmentSerializer(serializers.ModelSerializer):
    project_manager_id = serializers.IntegerField(source='project_manager.id', read_only=True, allow_null=True)
    project_manager_username = serializers.CharField(source='project_manager.username', read_only=True, allow_null=True)
    project_manager_name = serializers.SerializerMethodField()
    semester_id = serializers.IntegerField(source='semester.id', read_only=True)
    semester_label = serializers.CharField(source='semester.label', read_only=True)

    class Meta:
        model = SectionAssignment
        fields = [
            'id',
            'section',
            'semester_id',
            'semester_label',
            'year_level',
            'system_name',
            'project_manager_id',
            'project_manager_username',
            'project_manager_name',
            'created_at',
            'updated_at',
        ]

    def get_project_manager_name(self, obj):
        return display_name(obj.project_manager)

