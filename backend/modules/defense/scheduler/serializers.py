from authentication_access_control.scopes import is_admin_user, is_pit_lead_only
from student_teams.pit_rosters import endorsed as pit_event_endorsed
import uuid
from datetime import datetime, timedelta

from django.contrib.auth import get_user_model
from django.db.models import Prefetch, Q
from django.db import transaction
from defensys_backend.read_projection import read_projection
from rest_framework import serializers

from academic_period_management.models import Semester
from defense.stages.grading_config import get_or_create_stage_grading_config
from academic_period_management.serializers import SemesterSerializer
from defense.stages.models import DefenseStage
from defense.stages.serializers import DefenseStageSerializer
from grading.rubrics.models import Rubric
from grading.rubrics.serializers import RubricSerializer
from student_teams.models import StudentTeam, TeamStageProgress
from student_teams.services import get_ready_teams, is_stage_ready, mark_stage_scheduled
from .models import DefenseSchedule, SchedulePanelist, PitEventDeliverable
from .pit_config import get_pit_event_config, pit_endorsement_required, pit_event_config_payload, upsert_pit_event_config
from .services import VALID_TRANSITIONS, transition_schedule_status, adviser_panel_conflict
from user_management.external_evaluators import create_invitations, resolve_evaluators, evaluator_payload
from user_management.models import ExternalEvaluator


User = get_user_model()
ACTIVE_STATUSES = [DefenseSchedule.STATUS_SCHEDULED]


class FlexibleDateField(serializers.DateField):
    """DateField serializer that accepts ISO YYYY-MM-DD, M/D/YYYY, YYYY/MM/DD, and other common date string formats."""

    def to_internal_value(self, value):
        from datetime import date as datetime_date
        import re

        if isinstance(value, (datetime, datetime_date)):
            return value.date() if isinstance(value, datetime) else value

        if isinstance(value, str):
            text = value.strip()
            try:
                return super().to_internal_value(text)
            except Exception:
                pass

            m_year_first = re.match(r'^(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})$', text)
            if m_year_first:
                y, m, d = int(m_year_first.group(1)), int(m_year_first.group(2)), int(m_year_first.group(3))
                try:
                    return datetime(y, m, d).date()
                except ValueError:
                    pass

            m_year_last = re.match(r'^(\d{1,2})[-/\.](\d{1,2})[-/\.](\d{2,4})$', text)
            if m_year_last:
                p1, p2, y = int(m_year_last.group(1)), int(m_year_last.group(2)), int(m_year_last.group(3))
                if y < 100:
                    y += 2000
                if p1 > 12 and p2 <= 12:
                    d, m = p1, p2
                elif p2 > 12 and p1 <= 12:
                    m, d = p1, p2
                else:
                    m, d = p1, p2
                try:
                    return datetime(y, m, d).date()
                except ValueError:
                    pass

        return super().to_internal_value(value)


def time_to_minutes(value):
    return value.hour * 60 + value.minute


def schedule_interval(start_time, slot_duration):
    start_minutes = time_to_minutes(start_time)
    return start_minutes, start_minutes + slot_duration


def intervals_overlap(start_minutes, end_minutes, other_start_minutes, other_end_minutes):
    return start_minutes < other_end_minutes and other_start_minutes < end_minutes


def display_name(user):
    if user is None:
        return None
    full_name = f'{user.first_name} {user.last_name}'.strip()
    return full_name or user.username


from academic_period_management.services import active_semester


def schedule_queryset(queryset=None):
    from grading.grades.models import TeamGrade
    from repository.deliverables.models import DeliverableSubmission
    return (
        (queryset if queryset is not None else DefenseSchedule.objects.all())
        .prefetch_related(None).select_related(
            'semester',
            'semester__school_year',
            'team',
            'team__leader',
            'team__adviser',
            'team__semester__school_year',
            'defense_stage',
            'rubric',
            'created_by',
            'planning_batch',
            'official_outcome',
            'official_outcome__grade',
        )
        .prefetch_related('official_outcome__re_demos', 'panel_assignments', 'panel_assignments__panelist',
                          Prefetch('grade_records', queryset=TeamGrade.objects.with_relations()),
                          'team__memberships__student',
                          Prefetch('team__deliverable_submissions', queryset=DeliverableSubmission.objects
                                   .select_related('uploaded_by', 'reviewed_by').prefetch_related('files')),
                          'guest_invitations__evaluator', 'guest_panelist_codes__evaluator',
                          'panelist_grade_submissions', 'evaluation_drafts', 'rubric__criteria')
    )


class PanelistOptionSerializer(serializers.ModelSerializer):
    name = serializers.SerializerMethodField()

    class Meta:
        model = User
        fields = ['id', 'username', 'name', 'email', 'avatar', 'is_panelist']
        read_only_fields = ['avatar']

    def get_name(self, obj):
        return display_name(obj)


class ScheduleTeamListSerializer(serializers.ListSerializer):
    def to_representation(self, data):
        from student_teams.adviser_capacity import capacity_projections
        teams = list(data.all() if hasattr(data, 'all') else data)
        adviser_ids = {team.adviser_id for team in teams if team.is_capstone and team.adviser_id}
        self.context['_scheduler_adviser_capacities'] = capacity_projections(adviser_ids) if adviser_ids else {}
        return super().to_representation(teams)


class ScheduleTeamSerializer(serializers.ModelSerializer):
    adviser_capacity = serializers.SerializerMethodField()
    concept_workflows = serializers.SerializerMethodField()
    shared_readiness = serializers.SerializerMethodField()
    stage_readiness = serializers.SerializerMethodField()

    def get_stage_readiness(self, obj):
        if not obj.is_capstone or not obj.semester_id:
            return {}
        from student_teams.capstone_lifecycle import requirements_for
        from .capstone_planning import team_stage_readiness
        if '_scheduler_readiness_stages' not in self.context:
            self.context['_scheduler_readiness_stages'] = {stage.pk: stage for stage in DefenseStage.objects.all()}
        stages = self.context['_scheduler_readiness_stages']
        return {str(item['id']): team_stage_readiness(obj, stages[item['id']])
                for item in requirements_for(obj) if item['id'] in stages}

    def get_shared_readiness(self, obj):
        from repository.section_concepts import shared_deliverables as shared
        if obj.is_pit:
            from .event_scope import pit_events_for_team
            contexts = pit_events_for_team(obj)
        else:
            if '_shared_readiness_stages' not in self.context:
                self.context['_shared_readiness_stages'] = list(DefenseStage.objects.all())
            contexts = self.context['_shared_readiness_stages']
        cache = self.context.setdefault('_shared_readiness', {})
        result = {}
        for context in contexts:
            profile = shared.resolve(obj, context)
            if not profile:
                continue
            key = (obj.semester_id, obj.is_pit, context.pk, profile['identity'])
            if key not in cache:
                cache[key] = shared.scheduling_readiness(profile)
            label = context.event_name if obj.is_pit else context.label
            result[label] = cache[key]
        return result

    def get_concept_workflows(self, obj):
        if not obj.is_capstone:
            from .event_scope import pit_events_for_team
            from repository.deliverables.concepts import summary
            return {config.event_name: summary(obj, config)
                    for config in pit_events_for_team(obj).filter(concept_config__enabled=True)}
        from repository.deliverables.concepts import summary
        if '_concept_stages' not in self.context:
            self.context['_concept_stages'] = list(DefenseStage.objects.filter(concept_config__enabled=True).prefetch_related('deliverables'))
        return {stage.label: summary(obj, stage) for stage in self.context['_concept_stages']}
    leader_name = serializers.SerializerMethodField()
    adviser_name = serializers.SerializerMethodField()
    instructor_name = serializers.SerializerMethodField()
    instructors = serializers.SerializerMethodField()
    display_semester = serializers.CharField(source='semester.display_name', read_only=True)
    completed_stages = serializers.SerializerMethodField()
    scheduled_stages = serializers.SerializerMethodField()
    redefense_stages = serializers.SerializerMethodField()
    stage_progress = serializers.SerializerMethodField()
    re_demo_stages = serializers.SerializerMethodField()
    stage_verdicts = serializers.SerializerMethodField()
    eligible_stages = serializers.SerializerMethodField()

    class Meta:
        model = StudentTeam
        list_serializer_class = ScheduleTeamListSerializer
        fields = [
            'id',
            'name',
            'project_title',
            'level',
            'year_level',
            'section',
            'status',
            'ready_for_stage',
            'current_defense_stage',
            'display_semester',
            'leader_name',
            'adviser',
            'adviser_name',
            'adviser_capacity',
            'instructor_name',
            'instructors',
            'completed_stages',
            'scheduled_stages',
            'redefense_stages',
            'stage_progress',
            're_demo_stages',
            'stage_verdicts',
            'eligible_stages',
            'concept_workflows',
            'shared_readiness',
            'stage_readiness',
            'project_version',
        ]

    def get_leader_name(self, obj):
        return display_name(obj.leader)

    def get_adviser_name(self, obj):
        return display_name(obj.adviser)

    def get_adviser_capacity(self, obj):
        if not obj.is_capstone or not obj.adviser_id:
            return None
        from student_teams.adviser_capacity import capacity_projections, capacity_for_intake, candidate_intake_id
        capacities = self.context.get('_scheduler_adviser_capacities')
        if capacities is None:
            capacities = capacity_projections([obj.adviser_id])
        capacity = capacities.get(obj.adviser_id)
        scoped = capacity_for_intake(capacity, candidate_intake_id(obj))
        return scoped if scoped is capacity else {**scoped, 'operating_capacity': capacity}

    def get_instructor_name(self, obj):
        people = self.get_instructors(obj)
        return ', '.join(person['name'] for person in people) or None

    def get_instructors(self, obj):
        """Batch actual PIT assignments; names alone are not faculty identities."""
        if not obj.is_pit or not obj.section:
            return []
        from user_management.models import SectionInstructorAssignment
        from student_teams.team_levels import normalize_year_level
        cache_key = '_schedule_section_instructors'
        if cache_key not in self.context:
            source = getattr(self.parent, 'instance', None)
            teams = list(source) if source is not None else [obj]
            keys = {(team.semester_id, normalize_year_level(team.year_level), team.section)
                    for team in teams if team.is_pit and team.section}
            assignments = SectionInstructorAssignment.objects.filter(
                semester_id__in={key[0] for key in keys},
                year_level__in={key[1] for key in keys},
                section__in={key[2] for key in keys},
                is_active=True, faculty__is_active=True,
            ).select_related('faculty').order_by('faculty__last_name', 'faculty__first_name', 'faculty_id')
            mapping = {key: [] for key in keys}
            for assignment in assignments:
                key = (assignment.semester_id, assignment.year_level, assignment.section)
                if key in mapping:
                    mapping[key].append({'id': assignment.faculty_id, 'name': display_name(assignment.faculty)})
            self.context[cache_key] = mapping
        key = (obj.semester_id, normalize_year_level(obj.year_level), obj.section)
        return self.context[cache_key].get(key, [])

    def get_completed_stages(self, obj):
        from grading.grades.models import TeamGrade
        from .progress import schedule_progress
        grades = [grade for grade in obj.grade_records.all() if grade.semester_id == obj.semester_id
                  and grade.project_version == obj.project_version]
        def complete(grade):
            if grade.scope == TeamGrade.SCOPE_PIT:
                return grade.status == TeamGrade.STATUS_PUBLISHED
            if grade.schedule_id:
                return schedule_progress(grade.schedule, reconcile_status=False)['is_completed']
            from grading.grades.defense_workflow import passed_and_cleared, legacy_finalized_pass
            from repository.deliverables.services import post_deliverables_complete
            return (grade.status == TeamGrade.STATUS_PUBLISHED and (passed_and_cleared(grade) or legacy_finalized_pass(grade))
                    and post_deliverables_complete(obj, grade.stage_label))
        completed = set()
        if obj.is_capstone:
            # Continuation keeps cleared stages in their source semester. Use
            # the lifecycle's validated inheritance instead of treating those
            # stages as pending in the new term's readiness queue.
            from student_teams.capstone_context import inherited_stage_ids
            completed.update(DefenseStage.objects.filter(
                pk__in=inherited_stage_ids(obj)).values_list('label', flat=True))
        for prog in obj.stage_progress.all():
            if prog.semester_id != obj.semester_id or prog.project_version != obj.project_version:
                continue
            if prog.status in [TeamStageProgress.STATUS_PASSED, TeamStageProgress.STATUS_ARCHIVED]:
                if prog.defense_stage:
                    current = next((g for g in grades if g.defense_stage_id == prog.defense_stage_id), None)
                    if current is None or complete(current):
                        completed.add(prog.defense_stage.label)
        for grade in grades:
            if grade.defense_stage and complete(grade):
                completed.add(grade.defense_stage.label)
            elif (grade.scope == TeamGrade.SCOPE_PIT and grade.status == TeamGrade.STATUS_PUBLISHED
                    and grade.stage_label and (not grade.uses_defense_verdict or grade.result == 'passed')):
                completed.add(grade.stage_label)
        return sorted(list(completed))

    def get_scheduled_stages(self, obj):
        scheduled = set()
        for sched in obj.defense_schedules.all():
            if sched.status == DefenseSchedule.STATUS_SCHEDULED and sched.project_version == obj.project_version and sched.semester_id == obj.semester_id:
                stage_label = sched.stage_label
                if stage_label:
                    scheduled.add(stage_label)
        return sorted(list(scheduled))

    def get_redefense_stages(self, obj):
        from grading.grades.models import TeamGrade
        redefense = set()
        completed = set(self.get_completed_stages(obj))
        for grade in obj.grade_records.all():
            if grade.semester_id != obj.semester_id:
                continue
            if getattr(grade, 'verdict', '') == TeamGrade.VERDICT_FOR_REDEFENSE and grade.uses_defense_verdict and not grade.closed_as_failed:
                label = grade.stage_label
                if label not in completed:
                    redefense.add(label)
        return sorted(list(redefense))

    def get_re_demo_stages(self, obj):
        from .progress import schedule_progress
        result = {}
        schedules = sorted(obj.defense_schedules.all(), key=lambda row: (row.created_at, row.pk), reverse=True)
        for schedule in schedules:
            if (schedule.semester_id != obj.semester_id or schedule.project_version != obj.project_version
                    or schedule.status in ('cancelled', 'archived') or schedule.stage_label in result):
                continue
            demo = schedule_progress(schedule, reconcile_status=False).get('re_demo')
            if demo:
                result[schedule.stage_label] = demo
        return result

    def get_stage_progress(self, obj):
        from .progress import schedule_progress
        from grading.grades.models import TeamGrade

        # Endorsement remains historical evidence after an assessment. Display
        # the current attempt's workflow instead of falling back to that flag.
        progress_statuses = {
            TeamStageProgress.STATUS_LOCKED: 'pending',
            TeamStageProgress.STATUS_READY: 'ready',
            TeamStageProgress.STATUS_SCHEDULED: 'scheduled',
            TeamStageProgress.STATUS_GRADING: 'grading_incomplete',
            TeamStageProgress.STATUS_PASSED: 'completed',
            TeamStageProgress.STATUS_ARCHIVED: 'completed',
            TeamStageProgress.STATUS_REVISIONS: 'revisions_pending',
            TeamStageProgress.STATUS_REDEFENSE: 'redefense_required',
            TeamStageProgress.STATUS_FAILED: 'failed',
        }
        result = {
            progress.defense_stage.label: progress_statuses.get(progress.status, 'pending')
            for progress in obj.stage_progress.all()
            if progress.semester_id == obj.semester_id
            and progress.project_version == obj.project_version
        }
        schedules = sorted(
            (schedule for schedule in obj.defense_schedules.all()
             if schedule.semester_id == obj.semester_id
             and schedule.project_version == obj.project_version
             and schedule.status != DefenseSchedule.STATUS_CANCELLED),
            key=lambda schedule: (schedule.status == DefenseSchedule.STATUS_SCHEDULED,
                                  schedule.created_at, schedule.pk),
            reverse=True,
        )
        seen = set()
        for schedule in schedules:
            label = schedule.stage_label
            if not label or label in seen:
                continue
            seen.add(label)
            workflow = schedule_progress(schedule, reconcile_status=False)
            result[label] = 'completed' if workflow['is_completed'] else workflow['display_status']

        completed = set(self.get_completed_stages(obj))
        redefense = set(self.get_redefense_stages(obj))
        for c in completed:
            result[c] = 'completed'
        for r in redefense:
            if r not in result:
                result[r] = 'redefense_required'
        if obj.is_capstone:
            from grading.grades.outcome_rules import policy_for
            from repository.deliverables.services import compute_stage_status_detail
            for grade in obj.grade_records.all():
                if (grade.semester_id == obj.semester_id and grade.project_version == obj.project_version
                        and grade.defense_stage_id and grade.verdict == TeamGrade.VERDICT_FOR_REDEFENSE
                        and policy_for(grade.schedule).get('version') == 1
                        and not any(s.stage_label == grade.stage_label and s.status == 'scheduled' for s in schedules)):
                    result[grade.stage_label] = compute_stage_status_detail(obj, grade.stage_label, True, False)
        if obj.ready_for_stage and obj.ready_for_stage not in result:
            result[obj.ready_for_stage] = 'ready'
        if obj.is_pit:
            for endorsement in obj.pit_endorsements.filter(project_version=obj.project_version,
                    endorsed_at__isnull=False).select_related('event'):
                result.setdefault(endorsement.event.event_name, 'ready')
        return result

    def get_eligible_stages(self, obj):
        if not obj.is_capstone:
            return []
        return [stage.label for stage in DefenseStage.objects.filter(is_active=True) if is_stage_ready(obj, stage)]

    def get_stage_verdicts(self, obj):
        from grading.grades.models import TeamGrade

        # The current grade's verdict is cleared when a new attempt starts.
        # Do not reuse the previous attempt's outcome for that new defense.
        return {
            grade.stage_label: 'failed' if grade.closed_as_failed else grade.verdict
            for grade in TeamGrade.objects.filter(team=obj, semester=obj.semester, scope=TeamGrade.SCOPE_CAPSTONE)
            if grade.verdict and grade.stage_label
        }

    def to_representation(self, instance):
        data = super().to_representation(instance)
        completed = set(data.get('completed_stages') or [])
        redefense = set(data.get('redefense_stages') or [])
        if data.get('ready_for_stage') in completed:
            data['ready_for_stage'] = None
        if not data.get('ready_for_stage') and redefense:
            data['ready_for_stage'] = next(iter(redefense))
        if instance.is_pit and data.get('concept_workflows'):
            from .event_scope import pit_events_for_team
            from repository.deliverables.concepts import pit_ready
            for config in pit_events_for_team(instance).filter(concept_config__enabled=True):
                if pit_ready(instance, config):
                    data['ready_for_stage'] = config.event_name
                elif data.get('ready_for_stage') == config.event_name:
                    data['ready_for_stage'] = None
        if instance.is_capstone:
            data['ready_for_stage'] = next(iter(data['eligible_stages']), None)
            eligible = set(data['eligible_stages'])
            for label, progress in data['stage_progress'].items():
                if progress == 'ready' and label not in eligible:
                    data['stage_progress'][label] = 'pending'
            for label in eligible:
                data['stage_progress'].setdefault(label, 'ready')
        # Read-only detail for the Team Status workspace. Keep scheduling
        # eligibility independent of the display of missing/reviewed files.
        from .team_status import stage_status_details
        if instance.is_capstone:
            stages = self.context.get('_scheduler_readiness_stages', {})
            labels = [stage.label for key, stage in stages.items()
                      if str(key) in data['stage_readiness']]
        else:
            from .event_scope import pit_events_for_team
            labels = [event.event_name for event in pit_events_for_team(instance)]
        data['stage_status_details'] = stage_status_details(instance, labels, data['stage_progress'])
        return data


class SchedulePanelistSerializer(serializers.ModelSerializer):
    id = serializers.IntegerField(source='panelist.id', read_only=True)
    username = serializers.CharField(source='panelist.username', read_only=True)
    name = serializers.SerializerMethodField()
    email = serializers.EmailField(source='panelist.email', read_only=True)
    avatar = serializers.ImageField(source='panelist.avatar', read_only=True)

    class Meta:
        model = SchedulePanelist
        fields = ['id', 'username', 'name', 'email', 'avatar', 'order', 'is_chair']

    def get_name(self, obj):
        return display_name(obj.panelist)


class ScheduleImportConflictSerializer(serializers.ModelSerializer):
    """Appointments needed by import validation, without grading projections."""

    team_name = serializers.CharField(source='team.name', read_only=True)
    adviser_id = serializers.IntegerField(source='team.adviser_id', read_only=True, allow_null=True)
    documenter = serializers.IntegerField(source='documenter_id', read_only=True, allow_null=True)
    panelists = serializers.SerializerMethodField()

    class Meta:
        model = DefenseSchedule
        fields = [
            'id', 'scope', 'team_id', 'team_name', 'defense_stage_id',
            'event_name', 'scheduled_date', 'start_time', 'slot_duration',
            'room', 'status', 'adviser_id', 'documenter', 'panelists',
        ]

    def get_panelists(self, obj):
        return [{'id': assignment.panelist_id} for assignment in obj.panel_assignments.all()]


class DefenseScheduleSerializer(serializers.ModelSerializer):
    def to_representation(self, instance):
        from academic_period_management.calendar import schedule_time_payload
        from .sessions import session_context
        return {**super().to_representation(instance), **schedule_time_payload(instance), **session_context(instance)}

    latest_change = serializers.SerializerMethodField()
    can_delete = serializers.SerializerMethodField()
    can_edit = serializers.SerializerMethodField()
    can_reschedule = serializers.SerializerMethodField()
    deletion_blockers = serializers.SerializerMethodField()
    semester_id = serializers.IntegerField(source='semester.id', read_only=True)
    display_semester = serializers.CharField(source='semester.display_name', read_only=True)
    team_id = serializers.IntegerField(source='team.id', read_only=True)
    team_name = serializers.CharField(source='team.name', read_only=True)
    project_title = serializers.SerializerMethodField()
    assessment = serializers.SerializerMethodField()
    team_level = serializers.CharField(source='team.level', read_only=True)
    section = serializers.CharField(source='team.section', read_only=True, allow_null=True)
    adviser_id = serializers.IntegerField(source='team.adviser.id', read_only=True, allow_null=True)
    adviser_name = serializers.SerializerMethodField()
    leader_name = serializers.SerializerMethodField()
    defense_stage_id = serializers.IntegerField(source='defense_stage.id', read_only=True, allow_null=True)
    defense_stage_label = serializers.CharField(source='defense_stage.label', read_only=True, allow_null=True)
    pit_event_config_id = serializers.SerializerMethodField()
    stage_label = serializers.CharField(read_only=True)
    rubric_id = serializers.IntegerField(source='rubric.id', read_only=True, allow_null=True)
    rubric_name = serializers.CharField(source='rubric.name', read_only=True, allow_null=True)
    panelists = SchedulePanelistSerializer(source='panel_assignments', many=True, read_only=True)
    panelist_ids = serializers.SerializerMethodField()
    external_evaluators = serializers.SerializerMethodField()
    created_by_name = serializers.SerializerMethodField()
    documenter = serializers.IntegerField(source='documenter.id', read_only=True, allow_null=True)
    documenter_name = serializers.SerializerMethodField()
    minutes_status = serializers.SerializerMethodField()
    minutes_required = serializers.BooleanField(source='requires_minutes', read_only=True)
    minutes_id = serializers.SerializerMethodField()
    display_status = serializers.SerializerMethodField()
    grade_id = serializers.SerializerMethodField()
    grade_status = serializers.SerializerMethodField()

    class Meta:
        model = DefenseSchedule
        fields = [
            'id',
            'batch_id',
            'session_id',
            'revision',
            'latest_change',
            'operation_state',
            'operation_reason',
            'can_delete',
            'can_edit',
            'can_reschedule',
            'deletion_blockers',
            'scope',
            'semester_id',
            'display_semester',
            'team_id',
            'team_name',
            'project_title',
            'project_version',
            'assessment',
            'team_level',
            'section',
            'adviser_id',
            'adviser_name',
            'leader_name',
            'defense_stage_id',
            'defense_stage_label',
            'pit_event_config_id',
            'event_name',
            'stage_label',
            'rubric_id',
            'rubric_name',
            'scheduled_date',
            'start_time',
            'slot_duration',
            'room',
            'status',
            'display_status',
            'grade_id',
            'grade_status',
            'panelists',
            'panelist_ids',
            'external_evaluators',
            'created_by_name',
            'documenter',
            'documenter_name',
            'minutes_status',
            'minutes_required',
            'minutes_id',
            'created_at',
            'updated_at',
        ]

    def get_latest_change(self, obj):
        return self.context.get('latest_changes', {}).get(str(obj.pk))


    def get_grade_id(self, obj):
        # An evaluation link belongs to this exact hearing. The stage's current
        # grade may already have moved to a later attempt; its historical
        # snapshot remains in assessment, but is not the old hearing's editor.
        grades = [grade for grade in obj.grade_records.all()
                  if grade.team_id == obj.team_id
                  and grade.semester_id == obj.semester_id
                  and grade.scope == obj.scope
                  and grade.project_version == obj.project_version]
        if grades:
            return max(grades, key=lambda grade: (grade.updated_at or grade.created_at, grade.id)).id

        from grading.grades.models import TeamGrade
        return TeamGrade.all_objects.filter(
            schedule_id=obj.pk, team_id=obj.team_id,
            semester_id=obj.semester_id, scope=obj.scope,
            project_version=obj.project_version,
        ).order_by('-updated_at', '-id').values_list('id', flat=True).first()

    def get_deletion_blockers(self, obj):
        from .services import deletion_blockers
        # can_delete and deletion_blockers are two projections of one result.
        if not hasattr(self, '_deletion_blockers_cache'):
            self._deletion_blockers_cache = {}
        if obj.pk not in self._deletion_blockers_cache:
            self._deletion_blockers_cache[obj.pk] = deletion_blockers(obj)
        return self._deletion_blockers_cache[obj.pk]

    def get_can_delete(self, obj):
        return not self.get_deletion_blockers(obj)

    def get_can_edit(self, obj):
        from grading.grades.corrections import protected_grade
        return obj.status not in ('done', 'archived') and not any(protected_grade(g) for g in obj.grade_records.all())

    def get_can_reschedule(self, obj):
        return not obj.panelist_grade_submissions.exists()

    def get_grade_status(self, obj):
        try:
            grades = list(obj.grade_records.all())
            if grades:
                grades.sort(key=lambda g: (g.updated_at or g.created_at, g.id), reverse=True)
                return grades[0].status
        except Exception:
            pass

        from grading.grades.models import TeamGrade
        try:
            if obj.scope == DefenseSchedule.SCOPE_CAPSTONE and obj.defense_stage_id:
                grade = TeamGrade.all_objects.filter(
                    team_id=obj.team_id,
                    project_version=obj.project_version,
                    semester_id=obj.semester_id,
                    defense_stage_id=obj.defense_stage_id,
                ).order_by('-updated_at', '-id').first()
                if grade:
                    return grade.status
            elif obj.scope == DefenseSchedule.SCOPE_PIT and obj.event_name:
                grade = TeamGrade.all_objects.filter(
                    team_id=obj.team_id,
                    project_version=obj.project_version,
                    semester_id=obj.semester_id,
                    stage_label=obj.event_name,
                ).order_by('-updated_at', '-id').first()
                if grade:
                    return grade.status
        except Exception:
            pass
        return None

    def get_display_status(self, obj):
        from .progress import schedule_progress
        return self.get_assessment(obj)['display_status']

    def get_assessment(self, obj):
        from .progress import schedule_progress
        from grading.grades.student_visibility import student_assessment_payload
        actor = getattr(self.context.get('request'), 'user', None)
        return student_assessment_payload(schedule_progress(obj, reconcile_status=False), actor, schedule=obj)

    def get_project_title(self, obj):
        return obj.project_title_snapshot or obj.team.project_title


    def get_panelist_ids(self, obj):
        return [assignment.panelist_id for assignment in obj.panel_assignments.all()]

    def get_external_evaluators(self, obj):
        # Invitations remain participants after access expiry/revocation, and
        # older single-defense assignments are part of the same record.
        invitations = [*obj.guest_invitations.all(), *obj.guest_panelist_codes.all()]
        seen = set()
        participants = []
        for invitation in invitations:
            identity = ('evaluator', invitation.evaluator_id) if invitation.evaluator_id else ('invitation', invitation.pk)
            if identity in seen:
                continue
            seen.add(identity)
            participants.append({'id': invitation.evaluator_id, 'name': invitation.guest_name,
                                 'is_active': invitation.is_active})
        return participants

    def get_pit_event_config_id(self, obj):
        if obj.scope != DefenseSchedule.SCOPE_PIT:
            return None
        config = get_pit_event_config(obj.semester, obj.event_name, year_level=obj.team.year_level)
        return config.id if config else None

    def get_created_by_name(self, obj):
        return display_name(obj.created_by)

    def get_adviser_name(self, obj):
        if obj.team and obj.team.adviser:
            return display_name(obj.team.adviser)
        return ''

    def get_leader_name(self, obj):
        if obj.team and obj.team.leader:
            return display_name(obj.team.leader)
        return ''

    def get_documenter_name(self, obj):
        return display_name(obj.documenter)

    def get_minutes_status(self, obj):
        try:
            if hasattr(obj, 'minutes') and obj.minutes is not None:
                return obj.minutes.status
        except Exception:
            pass
        return None

    def get_minutes_id(self, obj):
        try:
            if hasattr(obj, 'minutes') and obj.minutes is not None:
                return obj.minutes.id
        except Exception:
            pass
        return None


class ScheduleBaseSerializer(serializers.Serializer):
    scope = serializers.ChoiceField(
        choices=[choice[0] for choice in DefenseSchedule.SCOPE_CHOICES],
    )
    semester_id = serializers.IntegerField(required=False)
    defense_stage_id = serializers.IntegerField(required=False, allow_null=True)
    event_name = serializers.CharField(required=False, allow_blank=True, max_length=120)
    rubric_id = serializers.IntegerField(required=False, allow_null=True)
    peer_rubric_id = serializers.IntegerField(required=False, allow_null=True)
    panel_weight = serializers.IntegerField(required=False, min_value=0, max_value=100)
    peer_weight = serializers.IntegerField(required=False, min_value=0, max_value=100)
    scheduled_date = FlexibleDateField()
    start_time = serializers.TimeField()
    slot_duration = serializers.IntegerField(min_value=15, max_value=240, default=60)
    room = serializers.CharField(max_length=120)
    panelist_ids = serializers.ListField(child=serializers.IntegerField(), min_length=1)
    external_evaluator_ids = serializers.ListField(child=serializers.IntegerField(min_value=1), required=False, default=list, max_length=30)
    guest_access_expires_at = serializers.DateTimeField(required=False)
    chair_panelist_id = serializers.IntegerField(required=False, allow_null=True)
    archive_file_template = serializers.CharField(required=False, allow_blank=True, max_length=255)
    documenter_id = serializers.IntegerField(required=False, allow_null=True)

    def validate(self, attrs):
        request = self.context.get('request')
        user = getattr(request, 'user', None)
        if user and is_pit_lead_only(user):
            attrs['scope'] = DefenseSchedule.SCOPE_PIT

        attrs['room'] = attrs['room'].strip()
        attrs['event_name'] = (attrs.get('event_name') or '').strip()
        attrs['semester'] = self._resolve_semester(attrs)
        from academic_period_management.calendar import validate_defense_date
        if not attrs.get('sessions'):
            validate_defense_date(attrs['semester'], attrs['scheduled_date'])
        self._validate_scheduler_scope_open(attrs)
        attrs['defense_stage'] = self._resolve_defense_stage(attrs)
        attrs['panelists'] = self._resolve_panelists(attrs['panelist_ids'])
        attrs['external_evaluators'] = resolve_evaluators(attrs.get('external_evaluator_ids', []), user)
        if attrs.get('guest_access_expires_at'):
            from django.utils import timezone
            if attrs['guest_access_expires_at'] <= timezone.now():
                raise serializers.ValidationError({'guest_access_expires_at': 'Choose a future access expiry.'})
        if attrs.get('chair_panelist_id') and attrs.get('panelist_ids'):
            if attrs['chair_panelist_id'] not in attrs['panelist_ids']:
                raise serializers.ValidationError({'chair_panelist_id': 'Chair panelist must be one of the assigned panelists.'})
        attrs['rubric'] = self._resolve_rubric(attrs)
        attrs['documenter'] = self._resolve_documenter(attrs)
        if attrs['scope'] == DefenseSchedule.SCOPE_PIT:
            attrs = self._validate_pit_event_setup(attrs)
        else:
            attrs = self._validate_capstone_stage_setup(attrs)
        return attrs

    def _validate_capstone_stage_setup(self, attrs):
        from grading.grades.evaluation_policy import concept_stage
        panel_only = concept_stage(attrs['defense_stage'])
        if not self.instance and attrs['defense_stage'].qualifying_score is None:
            raise serializers.ValidationError({'defense_stage_id':
                'Set the stage minimum qualifying panel score before scheduling a new hearing.'})
        config = get_or_create_stage_grading_config(attrs['defense_stage'], attrs['semester'])
        if config is None:
            raise serializers.ValidationError({'defense_stage_id': 'Stage grading configuration is required.'})

        if not attrs.get('rubric') and config.panel_rubric:
            attrs['rubric'] = config.panel_rubric

        if not attrs.get('rubric'):
            raise serializers.ValidationError({'rubric_id': 'Capstone schedules require a panel rubric.'})

        missing = []
        if not config.panel_rubric_id:
            missing.append('panel')
        if not panel_only and not config.adviser_rubric_id:
            missing.append('adviser')
        if not panel_only and not config.peer_rubric_id:
            missing.append('peer')
        if missing:
            raise serializers.ValidationError({
                'rubric_id': (
                    'Assign published panel, adviser, and peer rubrics for this '
                    f'stage before scheduling. Missing: {", ".join(missing)}.'
                ),
            })

        if attrs['rubric'].id != config.panel_rubric_id:
            raise serializers.ValidationError({
                'rubric_id': 'Panel rubric must match the stage grading configuration.',
            })

        if panel_only:
            # Also validate the configured fallback when no rubric_id was sent.
            attrs['rubric'] = self._resolve_rubric({**attrs, 'rubric_id': config.panel_rubric_id})

        return attrs

    def _validate_pit_event_setup(self, attrs):
        # Validation is read-only. Event setup is an independently audited action.
        from .event_scope import require_event_management, require_pit_year
        config = get_pit_event_config(attrs['semester'], attrs['event_name'])
        if config is None:
            raise serializers.ValidationError({'event_name': 'Configure this PIT event before scheduling.'})
        require_pit_year(config.year_level)
        actor = getattr(self.context.get('request'), 'user', None)
        if actor is not None:
            require_event_management(actor, config)
        if config.is_officially_complete:
            raise serializers.ValidationError({'event_name': 'This PIT event is officially complete.'})
        from .pit_config import effective_pit_weights
        weights = effective_pit_weights(config)
        for key, rubric in (('rubric', config.panel_rubric), ('peer_rubric', config.peer_rubric)):
            if key == 'peer_rubric' and weights['peer_weight'] == 0:
                attrs[key] = None
                continue
            supplied = attrs.get('rubric') if key == 'rubric' else self._resolve_peer_rubric(attrs)
            if rubric is None or rubric.status != Rubric.STATUS_PUBLISHED:
                raise serializers.ValidationError({key + '_id': 'Assign a published rubric for each required evaluator in PIT Events Setup.'})
            if supplied is not None and supplied.pk != rubric.pk:
                raise serializers.ValidationError({key + '_id': 'Rubric must match this PIT event configuration.'})
            attrs[key] = rubric
        for key in ('panel_weight', 'peer_weight'):
            if attrs.get(key) is not None and attrs[key] != weights[key]:
                raise serializers.ValidationError({key: 'Change grading weights in PIT Events Setup before scheduling.'})
            attrs[key] = weights[key]
        attrs['pit_event_config'] = config
        return attrs

    def _pit_lead_year_scope(self):
        request = self.context.get('request')
        user = getattr(request, 'user', None)
        if not user or is_admin_user(user):
            return None
        if not getattr(user, 'is_pit_lead', False):
            return None
        pit_year = (getattr(user, 'pit_lead_year', None) or '').strip()
        if not pit_year:
            raise serializers.ValidationError({'team_id': 'PIT lead year level is not configured.'})
        return pit_year

    def _validate_scheduler_scope_open(self, attrs):
        from authentication_access_control.scopes import is_pit_lead_only
        from student_teams.term_scope import (
            PIT_MODE_AUDIT,
            pit_lead_operating_message,
            pit_lead_operating_mode,
        )

        request = self.context.get('request')
        user = getattr(request, 'user', None)
        if (
            attrs['scope'] == DefenseSchedule.SCOPE_PIT
            and is_pit_lead_only(user)
            and pit_lead_operating_mode(user, active=attrs['semester']) == PIT_MODE_AUDIT
        ):
            message = pit_lead_operating_message(user, active=attrs['semester'])
            raise serializers.ValidationError({
                'scope': message or 'PIT scheduling is closed for this term.',
            })

    def _validate_pit_team_scope(self, team):
        pit_year = self._pit_lead_year_scope()
        if pit_year is None:
            return
        if not team.is_pit or team.year_level != pit_year:
            raise serializers.ValidationError({'team_id': 'Team is outside your PIT year scope.'})

    def _resolve_peer_rubric(self, attrs):
        peer_rubric_id = attrs.get('peer_rubric_id')
        if not peer_rubric_id:
            return None

        try:
            rubric = Rubric.objects.get(pk=peer_rubric_id)
        except Rubric.DoesNotExist as exc:
            raise serializers.ValidationError({'peer_rubric_id': 'Peer rubric does not exist.'}) from exc

        if rubric.status != Rubric.STATUS_PUBLISHED:
            raise serializers.ValidationError({'peer_rubric_id': 'Scheduler can only use published rubrics.'})
        if rubric.evaluation_type != Rubric.EVAL_PEER:
            raise serializers.ValidationError({'peer_rubric_id': 'Peer rubric must use peer evaluation type.'})
        if rubric.scope != DefenseSchedule.SCOPE_PIT:
            raise serializers.ValidationError({'peer_rubric_id': 'Peer rubric scope must be PIT.'})
        return rubric

    def _resolve_semester(self, attrs):
        semester_id = attrs.get('semester_id')
        if semester_id:
            try:
                return Semester.objects.select_related('school_year').get(pk=semester_id)
            except Semester.DoesNotExist as exc:
                raise serializers.ValidationError({'semester_id': 'Semester does not exist.'}) from exc

        semester = active_semester()
        if semester is None:
            raise serializers.ValidationError({'semester_id': 'No active semester is configured.'})
        return semester

    def _resolve_defense_stage(self, attrs):
        scope = attrs['scope']
        if scope == DefenseSchedule.SCOPE_PIT:
            if not attrs.get('event_name'):
                raise serializers.ValidationError({'event_name': 'PIT schedules require an event name.'})
            return None

        stage_id = attrs.get('defense_stage_id')
        if not stage_id:
            raise serializers.ValidationError({'defense_stage_id': 'Capstone schedules require a defense stage.'})
        try:
            stage = DefenseStage.objects.get(pk=stage_id, is_active=True)
            if stage.setup_semester_id and stage.setup_semester_id != attrs['semester'].pk:
                from defense.stages.context import setup_stage_ids
                if stage.pk not in setup_stage_ids(attrs['semester']):
                    raise serializers.ValidationError({'defense_stage_id': 'Choose a stage configured for this semester.'})
            return stage
        except DefenseStage.DoesNotExist as exc:
            raise serializers.ValidationError({'defense_stage_id': 'Defense stage does not exist or is inactive.'}) from exc

    def _resolve_panelists(self, panelist_ids):
        unique_ids = list(dict.fromkeys(panelist_ids))
        panelists = list(
            User.objects.filter(
                pk__in=unique_ids,
                role__in=['faculty', 'admin'],
                is_active=True,
            )
        )
        if len(panelists) != len(unique_ids):
            raise serializers.ValidationError({'panelist_ids': 'All panelists must be active faculty members.'})
        panelists.sort(key=lambda item: unique_ids.index(item.id))
        from user_management.panelist_eligibility import require_panelist_eligibility
        require_panelist_eligibility(panelists, getattr(self.context.get('request'), 'user', None))
        return panelists

    def _resolve_documenter(self, attrs):
        doc_id = attrs.get('documenter_id')
        if not doc_id:
            return None
        try:
            doc = User.objects.get(pk=doc_id, is_active=True)
        except User.DoesNotExist as exc:
            raise serializers.ValidationError({'documenter_id': 'Documenter does not exist.'}) from exc

        if attrs.get('scope') == DefenseSchedule.SCOPE_PIT:
            raise serializers.ValidationError({'documenter_id': 'PIT schedules cannot have a documenter.'})
        if doc.role not in ['faculty', 'admin']:
            raise serializers.ValidationError({'documenter_id': 'Documenter must be a faculty or admin user.'})
        return doc

    def _ensure_panelist_roles(self, panelists, changed_by=None):
        from user_management.panelist_eligibility import ensure_panelist_eligibility
        ensure_panelist_eligibility(panelists, changed_by)

    def _ensure_documenter_role(self, documenter, changed_by=None):
        if documenter and getattr(documenter, 'role', None) in ['faculty', 'admin'] and not getattr(documenter, 'is_documenter', False):
            from user_management.role_assignments import record_role_changes, snapshot_role_flags
            before_flags = snapshot_role_flags(documenter)
            documenter.is_documenter = True
            documenter.save(update_fields=['is_documenter'])
            record_role_changes(documenter, before_flags, changed_by=changed_by)

    def _resolve_rubric(self, attrs):
        rubric_id = attrs.get('rubric_id')
        if not rubric_id:
            return None

        try:
            rubric = Rubric.objects.select_related('defense_stage').get(pk=rubric_id)
        except Rubric.DoesNotExist as exc:
            raise serializers.ValidationError({'rubric_id': 'Rubric does not exist.'}) from exc

        if rubric.status != Rubric.STATUS_PUBLISHED:
            raise serializers.ValidationError({'rubric_id': 'Scheduler can only use published rubrics.'})
        if rubric.evaluation_type != Rubric.EVAL_PANEL:
            raise serializers.ValidationError({'rubric_id': 'Scheduler can only use panel rubrics.'})
        if rubric.scope != attrs['scope']:
            raise serializers.ValidationError({'rubric_id': 'Rubric scope must match the schedule scope.'})
        if attrs['scope'] == DefenseSchedule.SCOPE_CAPSTONE and rubric.defense_stage_id != attrs['defense_stage'].id:
            raise serializers.ValidationError({'rubric_id': 'Rubric defense stage must match the selected stage.'})
        return rubric

    def _context_filter(self, attrs):
        queryset = DefenseSchedule.objects.filter(
            scope=attrs['scope'],
            semester=attrs['semester'],
            status__in=ACTIVE_STATUSES,
        )
        if attrs['scope'] == DefenseSchedule.SCOPE_PIT:
            return queryset.filter(event_name__iexact=attrs['event_name'])
        return queryset.filter(defense_stage=attrs['defense_stage'])

    def _slot_interval(self, attrs, index=0):
        start_minutes, _end_minutes = schedule_interval(attrs['start_time'], attrs['slot_duration'])
        slot_start = start_minutes + (attrs['slot_duration'] * index)
        return slot_start, slot_start + attrs['slot_duration']

    def _schedule_overlaps(self, schedule, start_minutes, end_minutes):
        other_start, other_end = schedule_interval(schedule.start_time, schedule.slot_duration)
        return intervals_overlap(start_minutes, end_minutes, other_start, other_end)

    def _validate_room_overlap(self, attrs, slot_intervals, error_field='start_time'):
        from defense.redemo.models import ReDemoAppointment
        demos = ReDemoAppointment.objects.filter(scheduled_date=attrs['scheduled_date'],
            status__in=['scheduled', 'done'], room__iexact=attrs['room'])
        if any(self._schedule_overlaps(demo, start, end) for start, end in slot_intervals for demo in demos):
            raise serializers.ValidationError({error_field: 'This room has a re-demo during that time.'})
        schedules = DefenseSchedule.objects.filter(
            scheduled_date=attrs['scheduled_date'],
            room__iexact=attrs['room'],
            status__in=ACTIVE_STATUSES,
        )
        for start_minutes, end_minutes in slot_intervals:
            if any(self._schedule_overlaps(schedule, start_minutes, end_minutes) for schedule in schedules):
                raise serializers.ValidationError({
                    error_field: 'This room already has an active schedule during that time.',
                })

    def _validate_panelist_overlap(self, attrs, slot_intervals, error_field='panelist_ids'):
        from defense.redemo.models import ReDemoAppointment
        from django.db.models import Q
        demo_filter = Q(panelists__in=attrs['panelists'])
        for evaluator in attrs.get('external_evaluators', []):
            demo_filter |= Q(external_ids__contains=[evaluator.pk])
        demos = ReDemoAppointment.objects.filter(demo_filter, scheduled_date=attrs['scheduled_date'],
            status__in=['scheduled', 'done']).distinct()
        if any(self._schedule_overlaps(demo, start, end) for start, end in slot_intervals for demo in demos):
            raise serializers.ValidationError({error_field: 'A panel member has a re-demo during that time.'})
        external_ids = [e.pk for e in attrs.get('external_evaluators', [])]
        external_schedules = DefenseSchedule.objects.filter(
            scheduled_date=attrs['scheduled_date'], status__in=ACTIVE_STATUSES,
            guest_invitations__evaluator_id__in=external_ids, guest_invitations__is_active=True,
        ).distinct()
        for start, end in slot_intervals:
            if any(self._schedule_overlaps(s, start, end) for s in external_schedules):
                raise serializers.ValidationError({'external_evaluator_ids': 'An external evaluator already has a defense during that time.'})
        panelist_ids = {panelist.id for panelist in attrs['panelists']}
        schedules = (
            DefenseSchedule.objects.filter(
                scheduled_date=attrs['scheduled_date'],
                panel_assignments__panelist_id__in=panelist_ids,
                status__in=ACTIVE_STATUSES,
            )
            .prefetch_related('panel_assignments')
            .distinct()
        )
        for start_minutes, end_minutes in slot_intervals:
            for schedule in schedules:
                if not self._schedule_overlaps(schedule, start_minutes, end_minutes):
                    continue
                scheduled_panelist_ids = {
                    assignment.panelist_id
                    for assignment in schedule.panel_assignments.all()
                }
                if panelist_ids & scheduled_panelist_ids:
                    raise serializers.ValidationError({
                        error_field: 'A selected panelist already has an active schedule during that time.',
                    })

    def _validate_internal_slot_overlaps(self, slot_intervals):
        for index, (start_minutes, end_minutes) in enumerate(slot_intervals):
            for other_start, other_end in slot_intervals[index + 1:]:
                if intervals_overlap(start_minutes, end_minutes, other_start, other_end):
                    raise serializers.ValidationError({
                        'slots': 'Schedule plan contains overlapping slots.',
                    })

    def _validate_adviser_panel(self, team, panelists, error_field='panelist_ids'):
        reason = adviser_panel_conflict(team, (person.pk for person in panelists))
        if reason:
            raise serializers.ValidationError({error_field: reason})


class DefenseScheduleWriteSerializer(ScheduleBaseSerializer):
    team_id = serializers.IntegerField()
    status = serializers.ChoiceField(
        choices=[choice[0] for choice in DefenseSchedule.STATUS_CHOICES],
        default=DefenseSchedule.STATUS_SCHEDULED,
        required=False,
    )

    def validate(self, attrs):
        attrs = super().validate(attrs)
        attrs['team'] = self._resolve_team(attrs)
        self._validate_adviser_panel(attrs['team'], attrs['panelists'])

        doc = attrs.get('documenter')
        if attrs.get('defense_stage') and (attrs['defense_stage'].minutes_required or
                attrs['defense_stage'].qualifying_score is not None) and not doc:
            raise serializers.ValidationError({'documenter_id': 'Assign a documenter to record the panel outcome and minutes.'})
        if doc:
            if attrs['team'].adviser_id == doc.id:
                raise serializers.ValidationError({'documenter_id': "Documenter cannot be the team's adviser."})
            if doc in attrs['panelists']:
                raise serializers.ValidationError({'documenter_id': 'Documenter cannot be one of the panelists assigned to this schedule.'})

        self._validate_duplicate(attrs)
        slot_intervals = [self._slot_interval(attrs)]
        self._validate_room_overlap(attrs, slot_intervals)
        self._validate_panelist_overlap(attrs, slot_intervals)
        return attrs

    @transaction.atomic
    def create(self, validated_data):
        from .capstone_planning import lock_calendar_resources
        lock_calendar_resources()
        from academic_period_management.calendar import validate_defense_date
        validated_data['semester'] = validate_defense_date(
            validated_data['semester'], validated_data['scheduled_date'], lock=True)
        # Adviser assignment may have changed since the request was validated.
        validated_data['team'] = StudentTeam.objects.select_for_update().get(
            pk=validated_data['team'].pk,
        )
        self._validate_adviser_panel(validated_data['team'], validated_data['panelists'])
        # A retry can validate while an earlier request is still committing.
        # Recheck after the team lock so a lost response cannot duplicate it.
        self._validate_duplicate(validated_data)
        from .sessions import validate_plan_conflicts
        validate_plan_conflicts([validated_data])
        if validated_data['scope'] == 'pit':
            from .models import PitEventGradingConfig
            PitEventGradingConfig.objects.select_for_update().get(pk=validated_data['pit_event_config'].pk)
            self._validate_pit_event_setup(validated_data)
            if validated_data['team'].year_level != validated_data['pit_event_config'].year_level:
                raise serializers.ValidationError({'team_id': 'Team is outside this PIT event year level.'})
        externals = validated_data.get('external_evaluators', [])
        guest_expiry = validated_data.get('guest_access_expires_at')
        chair_panelist_id = validated_data.pop('chair_panelist_id', None)
        panelists = validated_data.pop('panelists')
        actor = getattr(self.context.get('request'), 'user', None)
        self._ensure_panelist_roles(panelists, changed_by=actor)
        if validated_data.get('documenter'):
            self._ensure_documenter_role(validated_data['documenter'], changed_by=actor)
        self._pop_schedule_meta(validated_data)
        schedule = DefenseSchedule.objects.create(
            **validated_data,
            created_by=actor,
        )
        self._sync_panelists(schedule, panelists, chair_panelist_id=chair_panelist_id)
        create_invitations(externals, [schedule], actor, guest_expiry)
        from .operations import join_matching_session
        join_matching_session(schedule)
        self._sync_grade_row(schedule)
        if (
            schedule.scope == DefenseSchedule.SCOPE_CAPSTONE
            and schedule.team
            and schedule.team.is_capstone
            and schedule.team.intake_semester_id
        ):
            from .capstone_planning import current_assignment
            from student_teams.capstone_lifecycle import requirements_for
            from .models import CapstonePeopleAssignment, CapstoneAssignmentMember, CapstoneAssignmentRevision
            assignment = current_assignment(schedule.team)
            chair_id = chair_panelist_id or (panelists[0].id if panelists else None)
            if not assignment and chair_id and panelists:
                requirements = requirements_for(schedule.team)
                initial_stage_id = requirements[0]['id'] if requirements else schedule.defense_stage_id
                assignment = CapstonePeopleAssignment.objects.create(
                    team=schedule.team,
                    project_version=schedule.team.project_version,
                    intake_semester_id=schedule.team.intake_semester_id,
                    source_semester=schedule.semester,
                    initial_stage_id=initial_stage_id,
                    adviser_id=schedule.team.adviser_id,
                    documenter=schedule.documenter,
                    updated_by=actor,
                )
                CapstoneAssignmentMember.objects.bulk_create([
                    CapstoneAssignmentMember(
                        assignment=assignment,
                        user=person,
                        order=index,
                        is_chair=(person.pk == chair_id),
                    ) for index, person in enumerate(panelists)
                ] + [
                    CapstoneAssignmentMember(
                        assignment=assignment,
                        external=person,
                        order=len(panelists) + index,
                    ) for index, person in enumerate(externals)
                ])
                CapstoneAssignmentRevision.objects.create(
                    assignment=assignment,
                    revision=0,
                    before={},
                    after={
                        'chair_panelist_id': chair_id,
                        'panelist_ids': [p.pk for p in panelists],
                        'external_evaluator_ids': [e.pk for e in externals],
                        'documenter_id': schedule.documenter_id,
                    },
                    reason='Created from schedule import',
                    actor=actor,
                )
            if assignment and schedule.continuing_assignment_id != assignment.pk:
                schedule.continuing_assignment = assignment
                schedule.save(update_fields=['continuing_assignment'])
        from notifications.services import notify_student_defense_schedule
        notify_student_defense_schedule(schedule)
        if schedule.documenter:
            send_documenter_assignment_notification(schedule)
        return schedule

    def _pop_schedule_meta(self, validated_data):
        validated_data.pop('external_evaluator_ids', None)
        validated_data.pop('external_evaluators', None)
        validated_data.pop('guest_access_expires_at', None)
        validated_data.pop('panelist_ids', None)
        validated_data.pop('chair_panelist_id', None)
        validated_data.pop('documenter_id', None)
        validated_data.pop('defense_stage_id', None)
        validated_data.pop('rubric_id', None)
        validated_data.pop('peer_rubric_id', None)
        validated_data.pop('panel_weight', None)
        validated_data.pop('peer_weight', None)
        validated_data.pop('archive_file_template', None)
        validated_data.pop('peer_rubric', None)
        validated_data.pop('pit_event_config', None)
        validated_data.pop('semester_id', None)
        validated_data.pop('team_id', None)

    def _sync_grade_row(self, schedule):
        from grading.grades.services import _sync_grade_for_schedule

        grade, _created, _changed = _sync_grade_for_schedule(schedule)
        if schedule.scope == DefenseSchedule.SCOPE_CAPSTONE:
            mark_stage_scheduled(
                schedule.team,
                schedule.defense_stage,
                grade=grade,
                user=getattr(self.context.get('request'), 'user', None),
            )

    def _resolve_team(self, attrs):
        try:
            team = (
                StudentTeam.objects.select_related('semester', 'leader', 'adviser')
                .get(pk=attrs['team_id'], semester=attrs['semester'])
            )
        except StudentTeam.DoesNotExist as exc:
            raise serializers.ValidationError({'team_id': 'Team does not exist for the selected semester.'}) from exc

        if attrs['scope'] == DefenseSchedule.SCOPE_CAPSTONE and not team.is_capstone:
            raise serializers.ValidationError({'team_id': 'Capstone schedules require a Capstone team.'})
        if attrs['scope'] == DefenseSchedule.SCOPE_CAPSTONE:
            from student_teams.models import TeamStageProgress
            if TeamStageProgress.objects.filter(
                team=team,
                defense_stage=attrs['defense_stage'],
                status__in=[TeamStageProgress.STATUS_PASSED, TeamStageProgress.STATUS_ARCHIVED],
            ).exists():
                raise serializers.ValidationError({'team_id': 'Team has already completed and passed this stage.'})
            if not is_stage_ready(team, attrs['defense_stage']):
                raise serializers.ValidationError({'team_id': 'Team is not endorsed for this stage.'})
        if attrs['scope'] == DefenseSchedule.SCOPE_PIT and not team.is_pit:
            raise serializers.ValidationError({'team_id': 'PIT schedules require a PIT team.'})
        if attrs['scope'] == DefenseSchedule.SCOPE_PIT:
            self._validate_pit_team_scope(team)
            if team.year_level != attrs['pit_event_config'].year_level:
                raise serializers.ValidationError({'team_id': 'Team does not belong to this PIT event year level.'})
            config = attrs['pit_event_config']
            from repository.deliverables.concepts import enabled, pit_ready
            if enabled(config):
                if not pit_ready(team, config):
                    raise serializers.ValidationError({'team_id': 'Complete the current concept set and required instructor clearance before scheduling.'})
            elif pit_endorsement_required(config):
                from repository.deliverables.services import required_complete
                if not pit_event_endorsed(team, attrs['event_name']) or not required_complete(team, attrs['event_name']):
                    raise serializers.ValidationError({'team_id': f'Team {team.name} is not endorsed for {attrs["event_name"]}.'})
        from repository.section_concepts.shared_deliverables import resolve, required_complete as shared_complete
        shared_context = attrs.get('pit_event_config') if attrs['scope'] == DefenseSchedule.SCOPE_PIT else attrs.get('defense_stage')
        profile = resolve(team, shared_context)
        if profile and not shared_complete(profile):
            raise serializers.ValidationError({'team_id': 'Complete the required shared system deliverables before scheduling.'})
        return team

    def _validate_duplicate(self, attrs):
        active_qs = DefenseSchedule.objects.filter(
            scope=attrs['scope'],
            semester=attrs['semester'],
            team=attrs['team'],
            project_version=attrs['team'].project_version,
            status=DefenseSchedule.STATUS_SCHEDULED,
        )
        if attrs['scope'] == DefenseSchedule.SCOPE_PIT:
            active_qs = active_qs.filter(event_name__iexact=attrs['event_name'])
        else:
            active_qs = active_qs.filter(defense_stage=attrs['defense_stage'])
        if active_qs.exists():
            raise serializers.ValidationError({'team_id': 'This team already has an active scheduled defense slot.'})

        if attrs['scope'] == DefenseSchedule.SCOPE_CAPSTONE:
            from student_teams.models import TeamStageProgress
            if TeamStageProgress.objects.filter(
                team=attrs['team'],
                defense_stage=attrs['defense_stage'],
                status__in=[TeamStageProgress.STATUS_PASSED, TeamStageProgress.STATUS_ARCHIVED],
            ).exists():
                raise serializers.ValidationError({'team_id': 'This team has already completed and passed this stage.'})
        elif attrs['scope'] == DefenseSchedule.SCOPE_PIT:
            done_qs = DefenseSchedule.objects.filter(
                scope=DefenseSchedule.SCOPE_PIT,
                semester=attrs['semester'],
                team=attrs['team'],
                event_name__iexact=attrs['event_name'],
                status=DefenseSchedule.STATUS_DONE,
            )
            from repository.deliverables.concepts import enabled, pit_ready
            repeat_concepts = enabled(attrs['pit_event_config']) and pit_ready(attrs['team'], attrs['pit_event_config'])
            if done_qs.exists() and not repeat_concepts:
                raise serializers.ValidationError({'team_id': f'Team {attrs["team"].name} has already completed this PIT event.'})

    def _sync_panelists(self, schedule, panelists, chair_panelist_id=None):
        chair_id = chair_panelist_id or (panelists[0].id if panelists else None)
        SchedulePanelist.objects.bulk_create([
            SchedulePanelist(
                schedule=schedule,
                panelist=panelist,
                order=index,
                is_chair=(panelist.id == chair_id),
            )
            for index, panelist in enumerate(panelists)
        ])


class ScheduleTimeBlockSerializer(serializers.Serializer):
    start_time = serializers.TimeField()
    end_time = serializers.TimeField()


class ScheduleSessionSerializer(serializers.Serializer):
    key = serializers.CharField(max_length=64)
    scheduled_date = FlexibleDateField()
    start_time = serializers.TimeField()
    end_time = serializers.TimeField(required=False)
    time_blocks = ScheduleTimeBlockSerializer(many=True, required=False, min_length=1, max_length=20)
    team_ids = serializers.ListField(child=serializers.IntegerField(min_value=1), required=False, max_length=5000)
    slot_duration = serializers.IntegerField(min_value=15, max_value=240)
    room = serializers.CharField(max_length=120)
    panelist_ids = serializers.ListField(child=serializers.IntegerField(min_value=1), min_length=1, required=False)
    external_evaluator_ids = serializers.ListField(child=serializers.IntegerField(min_value=1), required=False, max_length=30)
    chair_panelist_id = serializers.IntegerField(required=False, allow_null=True)
    documenter_id = serializers.IntegerField(required=False, allow_null=True)

    def validate(self, attrs):
        blocks = attrs.get('time_blocks')
        if blocks is None:
            if 'end_time' not in attrs:
                raise serializers.ValidationError({'end_time': 'Set an end time or define the session time blocks.'})
            blocks = [{'start_time': attrs['start_time'], 'end_time': attrs['end_time']}]
        previous_end = -1
        for block in blocks:
            start, end = time_to_minutes(block['start_time']), time_to_minutes(block['end_time'])
            if start < previous_end or end - start < attrs['slot_duration']:
                raise serializers.ValidationError({'time_blocks': 'Time blocks must be in order, must not overlap, and must fit a complete team slot.'})
            previous_end = end
        if 'team_ids' in attrs and len(attrs['team_ids']) != len(set(attrs['team_ids'])):
            raise serializers.ValidationError({'team_ids': 'Select each team only once.'})
        attrs['time_blocks'] = blocks
        attrs['start_time'] = blocks[0]['start_time']
        attrs['end_time'] = blocks[-1]['end_time']
        return attrs


class SchedulePlanSlotSerializer(serializers.Serializer):
    team_id = serializers.IntegerField(min_value=1)
    session_key = serializers.CharField(max_length=64, required=False)
    scheduled_date = FlexibleDateField(required=False)
    start_time = serializers.TimeField(required=False)
    slot_duration = serializers.IntegerField(required=False, min_value=15, max_value=240)
    room = serializers.CharField(required=False, max_length=120)


class SchedulePlanSerializer(ScheduleBaseSerializer):
    sessions = ScheduleSessionSerializer(many=True, required=False, min_length=1, max_length=100)

    def validate(self, attrs):
        attrs = super().validate(attrs)
        sessions = attrs.get('sessions')
        if sessions is None:
            attrs['plan_sessions'] = {'legacy': {**attrs, 'key': 'legacy', 'capacity': None, 'slot_intervals': None}}
            return attrs
        selected_mode = any('team_ids' in session for session in sessions)
        selected_ids = set()
        resolved = {}
        actor = getattr(self.context.get('request'), 'user', None)
        for session in sessions:
            key = session['key']
            if key in resolved:
                raise serializers.ValidationError({'sessions': 'Each session must have a unique key.'})
            if selected_mode:
                if 'team_ids' not in session:
                    raise serializers.ValidationError({'sessions': 'Choose teams explicitly for every session.'})
                if selected_ids.intersection(session['team_ids']):
                    raise serializers.ValidationError({'sessions': 'A team can only belong to one session in this plan.'})
                selected_ids.update(session['team_ids'])
            current = {**attrs, **session}
            from academic_period_management.calendar import validate_defense_date
            validate_defense_date(attrs['semester'], current['scheduled_date'], field='sessions')
            current['panelists'] = self._resolve_panelists(current['panelist_ids'])
            current['external_evaluators'] = resolve_evaluators(current.get('external_evaluator_ids', []), actor)
            current['documenter'] = self._resolve_documenter(current)
            if 'chair_panelist_id' not in session and current.get('chair_panelist_id') not in current['panelist_ids']:
                current['chair_panelist_id'] = current['panelists'][0].pk
            if current.get('chair_panelist_id') and current['chair_panelist_id'] not in current['panelist_ids']:
                raise serializers.ValidationError({'sessions': f'{key}: chair must be an assigned panelist.'})
            if current.get('documenter') in current['panelists']:
                raise serializers.ValidationError({'sessions': f'{key}: a panelist cannot also be the documenter.'})
            current['slot_intervals'] = []
            for block in current['time_blocks']:
                start, end = time_to_minutes(block['start_time']), time_to_minutes(block['end_time'])
                for offset in range(start, end - current['slot_duration'] + 1, current['slot_duration']):
                    current['slot_intervals'].append((offset, offset + current['slot_duration']))
            current['capacity'] = len(current['slot_intervals'])
            resolved[key] = current
        attrs['plan_sessions'] = resolved
        attrs['selected_team_ids'] = selected_ids if selected_mode else None
        return attrs

    def _plan_entry(self, session, index):
        if session['capacity'] is not None and index >= session['capacity']:
            raise serializers.ValidationError({'slots': 'Teams exceed the available session time. Add another session.'})
        if session['slot_intervals'] is not None:
            start, end = session['slot_intervals'][index]
        else:
            start = time_to_minutes(session['start_time']) + session['slot_duration'] * index
            end = start + session['slot_duration']
        if end > 24 * 60:
            raise serializers.ValidationError({'slots': 'Teams exceed the available session time. Add another session.'})
        return {**session, 'start_time': minutes_to_time(start), 'slot_end_time': minutes_to_time(end)}


class GenerateSchedulePlanSerializer(SchedulePlanSerializer):
    def _validate_capstone_stage_setup(self, attrs):
        # Frontend syncs Capstone rubrics to StageGradingConfig immediately *before* 
        # calling confirm-plan. During generate-plan, the config might be incomplete, 
        # so we only require the panel rubric from the form payload.
        if not attrs.get('rubric'):
            raise serializers.ValidationError({'rubric_id': 'Capstone schedules require a panel rubric.'})
        return attrs

    def generate_slots(self):
        attrs = self.validated_data
        teams = self._ready_teams(attrs)
        slots = []
        entries = []
        assignments = []
        if attrs.get('selected_team_ids') is not None:
            team_map = {team.pk: team for team in teams}
            if not attrs['selected_team_ids']:
                raise serializers.ValidationError({'sessions': 'Choose at least one team for this plan.'})
            if not attrs['selected_team_ids'].issubset(team_map):
                raise serializers.ValidationError({'sessions': 'Some selected teams are not eligible for this stage or event. Refresh the team selection.'})
            for key, session in attrs['plan_sessions'].items():
                for index, team_id in enumerate(session['team_ids']):
                    entry = self._plan_entry(session, index) if index < session['capacity'] else None
                    assignments.append((team_map[team_id], key if entry else None, entry, key))
        else:
            available = []
            for key, session in attrs['plan_sessions'].items():
                capacity = session['capacity'] if session['capacity'] is not None else len(teams)
                for index in range(min(capacity, len(teams) - len(available))):
                    available.append((key, self._plan_entry(session, index)))
            for index, team in enumerate(teams):
                key, entry = available[index] if index < len(available) else (None, None)
                assignments.append((team, key, entry, key))
        for index, (team, key, entry, requested_key) in enumerate(assignments):
            chair_id = (entry.get('chair_panelist_id') or entry['panelists'][0].pk) if entry else None
            panelists_data = []
            for person in entry['panelists'] if entry else []:
                person_data = PanelistOptionSerializer(person).data
                person_data['is_chair'] = person.pk == chair_id
                panelists_data.append(person_data)
            if entry:
                self._validate_adviser_panel(team, entry['panelists'], 'slots')
                if entry.get('documenter') and team.adviser_id == entry['documenter'].pk:
                    raise serializers.ValidationError({'slots': f'Documenter cannot be the adviser of team {team.name}.'})
                entries.append(entry)
            slots.append({
                'slot': index + 1,
                'session_key': key,
                'requested_session_key': requested_key,
                'team_id': team.id,
                'team_name': team.name,
                'project_title': team.project_title,
                'team_level': team.level,
                'stage_label': attrs['event_name'] if attrs['scope'] == DefenseSchedule.SCOPE_PIT else attrs['defense_stage'].label,
                'scheduled_date': entry['scheduled_date'] if entry else None,
                'start_time': entry['start_time'] if entry else None,
                'end_time': entry['slot_end_time'] if entry else None,
                'slot_duration': entry['slot_duration'] if entry else None,
                'room': entry['room'] if entry else '',
                'chair_panelist_id': chair_id,
                'panelists': panelists_data,
            })
        from .sessions import validate_plan_conflicts
        validate_plan_conflicts(entries)
        return slots

    def _ready_teams(self, attrs):
        queryset = StudentTeam.objects.select_related('semester', 'leader', 'adviser').filter(semester=attrs['semester'])
        scheduled = self._context_filter(attrs)
        from repository.deliverables.concepts import enabled, pit_ready
        concept_event = attrs['scope'] == DefenseSchedule.SCOPE_PIT and enabled(attrs['pit_event_config'])
        if concept_event:
            scheduled = scheduled.filter(status=DefenseSchedule.STATUS_SCHEDULED)
        scheduled_team_ids = set(scheduled.values_list('team_id', flat=True))

        if attrs['scope'] == DefenseSchedule.SCOPE_CAPSTONE:
            ready_ids = get_ready_teams(attrs['semester'], attrs['defense_stage']).values_list('id', flat=True)
            queryset = queryset.filter(level__icontains='Capstone', id__in=ready_ids)
        else:
            queryset = queryset.filter(level__icontains='PIT')
            pit_year = self._pit_lead_year_scope()
            if pit_year is not None:
                queryset = queryset.filter(year_level=pit_year)
            queryset = queryset.filter(year_level=attrs['pit_event_config'].year_level)
            from student_teams.pit_rosters import filter_teams as roster_teams
            queryset = roster_teams(queryset, attrs['event_name'])
            queryset = queryset.exclude(year_level='3rd Year', semester__label=Semester.SECOND)

            config = attrs['pit_event_config']
            if pit_endorsement_required(config) and not concept_event:
                from student_teams.pit_rosters import endorsed
                from repository.deliverables.services import required_complete
                queryset = queryset.filter(pk__in=[t.pk for t in queryset if endorsed(t, attrs['event_name'])
                                                  and required_complete(t, attrs['event_name'])])

        teams = list(queryset.exclude(pk__in=scheduled_team_ids).order_by('name'))
        return [team for team in teams if pit_ready(team, attrs['pit_event_config'])] if concept_event else teams


class ConfirmSchedulePlanSerializer(SchedulePlanSerializer):
    slots = SchedulePlanSlotSerializer(many=True, min_length=1, max_length=5000)

    # Each validation gets fresh reads, including the second pass after row
    # locks are acquired in save(). The scope ends before any schedule writes.
    @read_projection()
    def validate(self, attrs):
        attrs = super().validate(attrs)
        team_ids = []
        for slot in attrs['slots']:
            team_id = slot.get('team_id')
            if team_id is None:
                raise serializers.ValidationError({'slots': 'Every slot requires team_id.'})
            team_ids.append(team_id)
        if len(team_ids) != len(set(team_ids)):
            raise serializers.ValidationError({'slots': 'A team can only appear once in a schedule plan.'})
        if attrs.get('selected_team_ids') is not None and set(team_ids) != attrs['selected_team_ids']:
            raise serializers.ValidationError({'slots': 'The preview must include exactly the teams selected for this plan.'})

        teams = StudentTeam.objects.select_related('semester').filter(pk__in=team_ids, semester=attrs['semester'])
        team_map = {team.id: team for team in teams}
        if len(team_map) != len(team_ids):
            raise serializers.ValidationError({'slots': 'All slots must use teams from the selected semester.'})

        for team_id in team_ids:
            team = team_map[team_id]
            if attrs['scope'] == DefenseSchedule.SCOPE_CAPSTONE:
                if not team.is_capstone:
                    raise serializers.ValidationError({'slots': 'Capstone plans can only include Capstone teams.'})
                from student_teams.models import TeamStageProgress
                if TeamStageProgress.objects.filter(
                    team=team,
                    defense_stage=attrs['defense_stage'],
                    status__in=[TeamStageProgress.STATUS_PASSED, TeamStageProgress.STATUS_ARCHIVED],
                ).exists():
                    raise serializers.ValidationError({'slots': f'{team.name} has already completed and passed this stage.'})
                if not is_stage_ready(team, attrs['defense_stage']):
                    raise serializers.ValidationError({'slots': f'{team.name} is not endorsed for this stage.'})
            elif not team.is_pit:
                raise serializers.ValidationError({'slots': 'PIT plans can only include PIT teams.'})
            else:
                self._validate_pit_team_scope(team)
                if team.year_level != attrs['pit_event_config'].year_level:
                    raise serializers.ValidationError({'slots': 'A team is outside this PIT event year level.'})
                config = attrs['pit_event_config']
                from repository.deliverables.concepts import enabled, pit_ready
                if enabled(config):
                    if not pit_ready(team, config):
                        raise serializers.ValidationError({'slots': f'{team.name} needs current concept papers and instructor clearance.'})
                elif pit_endorsement_required(config):
                    from repository.deliverables.services import required_complete
                    if not pit_event_endorsed(team, attrs['event_name']) or not required_complete(team, attrs['event_name']):
                        raise serializers.ValidationError({'slots': f'{team.name} is not endorsed for {attrs["event_name"]}.'})

            from repository.section_concepts.shared_deliverables import resolve, required_complete as shared_complete
            shared_context = attrs.get('pit_event_config') if attrs['scope'] == DefenseSchedule.SCOPE_PIT else attrs.get('defense_stage')
            profile = resolve(team, shared_context)
            if profile and not shared_complete(profile):
                raise serializers.ValidationError({'slots': f'{team.name} needs its required shared system deliverables.'})
            active_existing = DefenseSchedule.objects.filter(
                scope=attrs['scope'],
                semester=attrs['semester'],
                team=team,
                project_version=team.project_version,
                status=DefenseSchedule.STATUS_SCHEDULED,
            )
            if attrs['scope'] == DefenseSchedule.SCOPE_PIT:
                active_existing = active_existing.filter(event_name__iexact=attrs['event_name'])
            else:
                active_existing = active_existing.filter(defense_stage=attrs['defense_stage'])
            if active_existing.exists():
                raise serializers.ValidationError({'slots': f'{team.name} already has an active scheduled defense slot.'})

            if attrs['scope'] == DefenseSchedule.SCOPE_CAPSTONE and attrs.get('defense_stage'):
                from grading.grades.models import TeamGrade
                grade = TeamGrade.objects.filter(
                    team=team,
                    semester=attrs['semester'],
                    defense_stage=attrs['defense_stage'],
                ).first()
                if grade and grade.result == 'passed':
                    raise serializers.ValidationError({'slots': f'{team.name} has already completed and passed this stage.'})
            elif attrs['scope'] == DefenseSchedule.SCOPE_PIT:
                done_existing = DefenseSchedule.objects.filter(
                    scope=DefenseSchedule.SCOPE_PIT,
                    semester=attrs['semester'],
                    team=team,
                    event_name__iexact=attrs['event_name'],
                    status=DefenseSchedule.STATUS_DONE,
                )
                repeat_concepts = enabled(config) and pit_ready(team, config)
                if done_existing.exists() and not repeat_concepts:
                    raise serializers.ValidationError({'slots': f'{team.name} has already completed this PIT event.'})

        attrs['teams'] = [team_map[team_id] for team_id in team_ids]
        counts = {}
        entries = []
        for slot, team in zip(attrs['slots'], attrs['teams']):
            key = slot.get('session_key', 'legacy' if 'sessions' not in attrs else None)
            if key not in attrs['plan_sessions']:
                raise serializers.ValidationError({'slots': 'Assign every team to a valid session before confirming.'})
            if 'team_ids' in attrs['plan_sessions'][key] and team.pk not in attrs['plan_sessions'][key]['team_ids']:
                raise serializers.ValidationError({'slots': f'{team.name} is not selected for this session.'})
            entry = self._plan_entry(attrs['plan_sessions'][key], counts.get(key, 0))
            self._validate_adviser_panel(team, entry['panelists'], 'slots')
            counts[key] = counts.get(key, 0) + 1
            for field in ('scheduled_date', 'start_time', 'slot_duration', 'room'):
                if field in slot and slot[field] != entry[field]:
                    raise serializers.ValidationError({'slots': f'{team.name}: the preview no longer matches its session. Regenerate the plan.'})
            doc = entry.get('documenter')
            if attrs.get('defense_stage') and (attrs['defense_stage'].minutes_required or
                    attrs['defense_stage'].qualifying_score is not None) and not doc:
                raise serializers.ValidationError({'sessions': 'Assign a documenter to every session to record the panel outcome and minutes.'})
            if doc and (doc in entry['panelists'] or team.adviser_id == doc.pk):
                raise serializers.ValidationError({'slots': f'Documenter cannot be a panelist or the adviser of team {team.name}.'})
            entries.append(entry)
        from .sessions import validate_plan_conflicts
        validate_plan_conflicts(entries)
        attrs['plan_entries'] = entries
        return attrs

    @transaction.atomic
    def save(self):
        attrs = self.validated_data
        from .capstone_planning import lock_calendar_resources
        lock_calendar_resources()
        from academic_period_management.models import Semester
        attrs['semester'] = Semester.objects.select_for_update().get(pk=attrs['semester'].pk)
        # Serialize confirmations for the same teams and recheck the preview
        # after acquiring locks; validation alone may precede another save.
        list(StudentTeam.objects.select_for_update().filter(
            pk__in=[team.pk for team in attrs['teams']],
        ).order_by('pk'))
        if attrs['scope'] == 'pit':
            from .models import PitEventGradingConfig
            PitEventGradingConfig.objects.select_for_update().get(pk=attrs['pit_event_config'].pk)
        attrs = self.validate(dict(attrs))
        actor = getattr(self.context.get('request'), 'user', None)
        batch_id = uuid.uuid4()
        session_ids = {key: uuid.uuid4() if 'sessions' in attrs else batch_id for key in attrs['plan_sessions']}
        schedules = []
        session_schedules = {}
        for team, entry in zip(attrs['teams'], attrs['plan_entries']):
            self._ensure_panelist_roles(entry['panelists'], changed_by=actor)
            if entry.get('documenter'):
                self._ensure_documenter_role(entry['documenter'], changed_by=actor)
            chair_id = entry.get('chair_panelist_id') or entry['panelists'][0].pk
            schedule = DefenseSchedule.objects.create(
                batch_id=batch_id,
                session_id=session_ids[entry['key']],
                scope=attrs['scope'],
                semester=attrs['semester'],
                team=team,
                defense_stage=attrs.get('defense_stage'),
                event_name=attrs.get('event_name', ''),
                rubric=attrs.get('rubric'),
                documenter=entry.get('documenter'),
                scheduled_date=entry['scheduled_date'],
                start_time=entry['start_time'],
                slot_duration=entry['slot_duration'],
                room=entry['room'],
                status=DefenseSchedule.STATUS_SCHEDULED,
                created_by=actor,
            )
            SchedulePanelist.objects.bulk_create([
                SchedulePanelist(
                    schedule=schedule,
                    panelist=panelist,
                    order=order,
                    is_chair=(panelist.id == chair_id),
                )
                for order, panelist in enumerate(entry['panelists'])
            ])
            schedules.append(schedule)
            session_schedules.setdefault(entry['key'], []).append(schedule)
        for key, group in session_schedules.items():
            create_invitations(attrs['plan_sessions'][key].get('external_evaluators', []), group, actor, attrs.get('guest_access_expires_at'))
        from grading.grades.services import _sync_grade_for_schedule

        for schedule in schedules:
            grade, _created, _changed = _sync_grade_for_schedule(schedule)
            if schedule.scope == DefenseSchedule.SCOPE_CAPSTONE:
                mark_stage_scheduled(
                    schedule.team,
                    schedule.defense_stage,
                    grade=grade,
                    user=actor,
                )
            from notifications.services import notify_student_defense_schedule
            notify_student_defense_schedule(schedule)
            if schedule.documenter:
                send_documenter_assignment_notification(schedule)
        return schedules


class DefenseScheduleStatusSerializer(serializers.Serializer):
    status = serializers.ChoiceField(choices=[choice[0] for choice in DefenseSchedule.STATUS_CHOICES])

    def validate_status(self, value):
        current = self.context['schedule'].status
        if value == current:
            return value
        allowed = VALID_TRANSITIONS.get(current, [])
        if value not in allowed:
            raise serializers.ValidationError(
                f'Cannot change status from "{current}" to "{value}".'
            )
        return value

    def save(self):
        schedule = self.context['schedule']
        request = self.context.get('request')
        actor = request.user if request else None
        return transition_schedule_status(
            schedule,
            self.validated_data['status'],
            actor=actor,
            reason='status_serializer_update',
            request=request,
        )


def send_documenter_assignment_notification(schedule):
    if not schedule.documenter:
        return
    from notifications.models import Notification, NotificationCategory
    from notifications.actions import minutes_action_route

    stage = schedule.defense_stage.label if schedule.defense_stage else schedule.event_name or 'defense'
    date_str = schedule.scheduled_date.strftime('%B %d, %Y')
    time_str = schedule.start_time.strftime('%I:%M %p').lstrip('0')

    team_name = schedule.team.name if schedule.team else 'your team'

    title = "Documenter Assignment"
    message = f"You have been assigned as documenter for {team_name}'s {stage} defense on {date_str} at {time_str}"

    Notification.objects.create(
        recipient=schedule.documenter,
        title=title,
        message=message,
        sender=schedule.created_by,
        category=NotificationCategory.DEFENSE,
        workspace='admin' if schedule.documenter.role == 'admin' else 'documenter',
        action_route=minutes_action_route(schedule, 'admin' if schedule.documenter.role == 'admin' else 'documenter'),
        action_payload={'schedule_id': schedule.pk, 'action_kind': 'minutes_documenter'},
    )


class DefenseSchedulePatchSerializer(serializers.ModelSerializer):
    reason = serializers.CharField(required=True, min_length=5, max_length=2000)
    revision = serializers.IntegerField(required=True, min_value=1)
    acknowledge_minutes_amendment = serializers.BooleanField(required=False)
    status = serializers.ChoiceField(
        choices=[choice[0] for choice in DefenseSchedule.STATUS_CHOICES],
        required=False,
    )
    documenter_id = serializers.IntegerField(
        required=False,
        allow_null=True,
    )
    chair_panelist_id = serializers.IntegerField(
        required=False,
        allow_null=True,
    )

    class Meta:
        model = DefenseSchedule
        fields = ['status', 'documenter_id', 'chair_panelist_id', 'reason', 'revision', 'acknowledge_minutes_amendment']

    @property
    def schedule_instance(self):
        if self.instance:
            return self.instance
        return self.context.get('schedule')

    def validate_status(self, value):
        current = self.schedule_instance.status
        if value == current:
            return value
        allowed = VALID_TRANSITIONS.get(current, [])
        if value not in allowed:
            raise serializers.ValidationError(
                f'Cannot change status from "{current}" to "{value}".'
            )
        return value

    def validate_chair_panelist_id(self, value):
        if value is None:
            return None
        schedule = self.schedule_instance
        if not schedule.panel_assignments.filter(panelist_id=value).exists():
            raise serializers.ValidationError('The designated chair must be one of the panelists assigned to this defense schedule.')
        return value

    def validate_documenter_id(self, value):
        schedule = self.schedule_instance
        if value is None:
            from grading.grades.outcome_rules import documenter_policy
            if schedule.requires_minutes or documenter_policy(schedule):
                raise serializers.ValidationError('A documenter is required for this defense.')
            return None

        try:
            doc = User.objects.get(pk=value, is_active=True)
        except User.DoesNotExist as exc:
            raise serializers.ValidationError('Documenter does not exist.')

        if schedule.scope == DefenseSchedule.SCOPE_PIT:
            raise serializers.ValidationError('PIT schedules cannot have a documenter.')

        if doc.role not in ['faculty', 'admin']:
            raise serializers.ValidationError('Documenter must be a faculty or admin user.')

        # Check if adviser of the team
        if schedule.team and schedule.team.adviser_id == doc.id:
            raise serializers.ValidationError("Documenter cannot be the team's adviser.")

        # Check if panelist
        if schedule.panelists.filter(pk=doc.id).exists():
            raise serializers.ValidationError('Documenter cannot be one of the panelists assigned to this schedule.')

        return value

    def save(self, **kwargs):
        from .operations import execute_operation
        schedule = self.schedule_instance
        request = self.context['request']
        raw = request.data
        changes = dict(self.validated_data)
        changes.pop('reason', None)
        changes.pop('revision', None)
        execute_operation(request.user, {
            'action': 'update', 'target': 'schedule', 'anchor_id': schedule.pk,
            'expected_revisions': {str(schedule.pk): raw.get('revision')},
            'reason': raw.get('reason', ''), 'changes': changes,
        }, request=request)
        schedule.refresh_from_db()
        return schedule


def minutes_to_time(minutes):
    base = datetime(2000, 1, 1)
    value = base + timedelta(minutes=minutes)
    return value.time().replace(second=0, microsecond=0)


def _panelist_request_options(user):
    if not user or not getattr(user, 'is_authenticated', False):
        return []
    from user_management.panelist_eligibility import visible_requests, request_payload
    return [request_payload(item) for item in visible_requests(user)[:100]]


def _scheduling_access(user=None, semester=None, pit_lead_only=None):
    """Who may schedule what. Shared by the scheduler and board operations."""
    from authentication_access_control.scopes import is_admin_user, is_pit_lead_only
    from student_teams.term_scope import (
        PIT_MODE_AUDIT,
        pit_lead_operating_message,
        pit_lead_operating_mode,
    )

    semester = semester or active_semester()
    if pit_lead_only is None:
        pit_lead_only = is_pit_lead_only(user)
    admin_user = is_admin_user(user)
    pit_operating_mode = (
        pit_lead_operating_mode(user, active=semester)
        if pit_lead_only
        else 'active'
    )
    operating_message = (
        pit_lead_operating_message(user, active=semester)
        if pit_lead_only
        else ''
    )
    can_schedule_capstone = admin_user
    can_schedule_pit = admin_user or (
        pit_lead_only and pit_operating_mode != PIT_MODE_AUDIT
    )
    allowed_scopes = []
    if can_schedule_capstone:
        allowed_scopes.append(DefenseSchedule.SCOPE_CAPSTONE)
    if can_schedule_pit:
        allowed_scopes.append(DefenseSchedule.SCOPE_PIT)
    return {
        'semester': semester, 'pit_lead_only': pit_lead_only, 'admin_user': admin_user,
        'pit_operating_mode': pit_operating_mode, 'operating_message': operating_message,
        'can_schedule_capstone': can_schedule_capstone, 'can_schedule_pit': can_schedule_pit,
        'allowed_scopes': allowed_scopes,
    }


def _people_options(**flags):
    people = User.objects.filter(role__in=['faculty', 'admin'], is_active=True, **flags)
    return PanelistOptionSerializer(people.order_by('last_name', 'first_name', 'username'), many=True).data


def schedule_operations_options_payload(user=None):
    """Board operations only pick people. Team eligibility (the costly part of
    the scheduler payload, several queries per team) is not needed here."""
    access = _scheduling_access(user)
    semester = access['semester']
    return {
        'allowed_scopes': access['allowed_scopes'],
        'can_schedule_pit': access['can_schedule_pit'],
        'can_schedule_capstone': access['can_schedule_capstone'],
        'active_semester': SemesterSerializer(semester).data if semester else None,
        'panelists': _people_options(is_panelist=True),
        'external_evaluators': [evaluator_payload(e) for e in ExternalEvaluator.objects.filter(status=ExternalEvaluator.APPROVED, is_active=True)],
        'documenters': _people_options(is_documenter=True),
        'faculty': _people_options(),
    }


def schedule_options_payload(user=None, semester=None, pit_lead_only=None):
    from authentication_access_control.scopes import manageable_teams_for
    access = _scheduling_access(user, semester, pit_lead_only)
    semester = access['semester']
    pit_lead_only = access['pit_lead_only']
    admin_user = access['admin_user']
    pit_operating_mode = access['pit_operating_mode']
    operating_message = access['operating_message']
    can_schedule_capstone = access['can_schedule_capstone']
    can_schedule_pit = access['can_schedule_pit']
    allowed_scopes = access['allowed_scopes']

    from defense.stages.context import stages_for_semester
    stages = stages_for_semester(semester).filter(is_active=True)
    rubrics = (
        Rubric.objects.select_related('semester', 'semester__school_year', 'defense_stage', 'created_by')
        .filter(status=Rubric.STATUS_PUBLISHED)
        .filter(
            Q(scope=Rubric.SCOPE_CAPSTONE)
            | Q(scope=Rubric.SCOPE_PIT, evaluation_type=Rubric.EVAL_PANEL)
        )
        .order_by('scope', 'defense_stage__display_order', 'name')
    )
    peer_rubrics = (
        Rubric.objects.select_related('semester', 'semester__school_year', 'created_by')
        .filter(status=Rubric.STATUS_PUBLISHED, scope=Rubric.SCOPE_PIT, evaluation_type=Rubric.EVAL_PEER)
        .order_by('name')
    )
    if pit_lead_only:
        stages = stages.none()
        rubrics = rubrics.filter(scope=Rubric.SCOPE_PIT)
        peer_rubrics = peer_rubrics.filter(scope=Rubric.SCOPE_PIT)
        if user:
            from authentication_access_control.scopes import _pit_year
            pit_year = _pit_year(user)
            rubric_filter = Q(created_by=user) | Q(created_by__isnull=True)
            if pit_year:
                rubric_filter |= Q(created_by__pit_lead_year=pit_year)
            rubrics = rubrics.filter(rubric_filter)
            peer_rubrics = peer_rubrics.filter(rubric_filter)
    teams = manageable_teams_for(user) if user else StudentTeam.objects.select_related('semester', 'leader', 'adviser')
    if semester:
        teams = teams.filter(semester=semester)
    else:
        teams = teams.none()
    from grading.grades.models import TeamGrade
    teams = teams.select_related('semester__school_year').prefetch_related(
        'stage_progress__defense_stage',
        Prefetch('grade_records', queryset=TeamGrade.objects.select_related('defense_stage', 'pit_event_config')),
        Prefetch('defense_schedules', queryset=schedule_queryset()),
    )

    from .models import PitEventGradingConfig
    from .pit_config import pit_event_config_payload
    pit_events_qs = (
        PitEventGradingConfig.objects.select_related('panel_rubric', 'peer_rubric').filter(semester=semester)
        .prefetch_related('deliverables')
        .order_by('event_name')
        if semester
        else PitEventGradingConfig.objects.none()
    )
    from .event_scope import pit_events_for_user
    if user:
        pit_events_qs = pit_events_for_user(user, semester=semester).select_related('panel_rubric', 'peer_rubric').prefetch_related('deliverables') if semester else pit_events_qs.none()
    pit_events_data = [pit_event_config_payload(cfg) for cfg in pit_events_qs]

    return {
        'scheduler_mode': DefenseSchedule.SCOPE_PIT if pit_lead_only else DefenseSchedule.SCOPE_CAPSTONE,
        'can_approve_panelists': admin_user,
        'requires_panelist_approval': pit_lead_only,
        'panelist_requests': _panelist_request_options(user),
        'pit_operating_mode': pit_operating_mode,
        'operating_message': operating_message,
        'can_schedule_pit': can_schedule_pit,
        'can_schedule_capstone': can_schedule_capstone,
        'allowed_scopes': allowed_scopes,
        'active_semester': SemesterSerializer(semester).data if semester else None,
        'defense_stages': DefenseStageSerializer(stages, many=True, context={'semester': semester}).data,
        'rubrics': RubricSerializer(rubrics, many=True).data,
        'peer_rubrics': RubricSerializer(peer_rubrics, many=True).data,
        'panelists': _people_options(is_panelist=True),
        'external_evaluators': [evaluator_payload(e) for e in ExternalEvaluator.objects.filter(status=ExternalEvaluator.APPROVED, is_active=True)],
        'documenters': _people_options(is_documenter=True),
        'faculty': _people_options(),
        'teams': ScheduleTeamSerializer(teams, many=True).data,
        'pit_events': pit_events_data,
        'scopes': [
            {'value': key, 'label': label}
            for key, label in DefenseSchedule.SCOPE_CHOICES
        ],
        'statuses': [choice[0] for choice in DefenseSchedule.STATUS_CHOICES],
    }
