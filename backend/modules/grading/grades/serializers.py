from rest_framework import serializers

from grading.rubrics.models import Rubric
from .models import GradeAttemptHistory, GradeBreakdown, StudentStageGrade, TeamGrade
from .services import display_name
from defensys_backend.read_projection import read_memoize


@read_memoize
def _closed_grade_term(team_id, semester_id, project_version):
    from student_teams.capstone_lifecycle import closed_term_row
    row = closed_term_row(team_id, semester_id)
    return row if row and row.project_version == project_version else None


class GradeAttemptHistorySerializer(serializers.ModelSerializer):
    panel_decision = serializers.SerializerMethodField()
    verdict_by_name = serializers.SerializerMethodField()
    scheduled_date = serializers.DateField(source='schedule.scheduled_date', read_only=True, allow_null=True)
    room = serializers.CharField(source='schedule.room', read_only=True, allow_null=True)

    class Meta:
        model = GradeAttemptHistory
        fields = [
            'panel_decision',
            'id',
            'attempt_number',
            'project_version',
            'project_title',
            'revisions_cleared_at',
            'clearance_remarks',
            'schedule_id',
            'assessment_policy',
            'outcome_metadata',
            'student_scores',
            'scheduled_date',
            'room',
            'panel_score',
            'adviser_score',
            'peer_score',
            'final_grade',
            'panel_weight',
            'adviser_weight',
            'peer_weight',
            'verdict',
            'verdict_remarks',
            'verdict_by_name',
            'verdict_at',
            'revision_deadline',
            'snapshotted_at',
        ]

    def get_panel_decision(self, obj):
        from .deliberation import source_for, version_payload
        source = source_for(obj.schedule)
        return version_payload(source, obj.outcome_metadata.get('official_outcome_revision', source.revision),
                               public=True) if source else None

    def get_verdict_by_name(self, obj):
        return display_name(obj.verdict_by) if obj.verdict_by else None


class GradeBreakdownSerializer(serializers.ModelSerializer):
    rubric_name = serializers.CharField(source='rubric.name', read_only=True, allow_null=True)
    normalized_score = serializers.DecimalField(max_digits=5, decimal_places=2, read_only=True)
    student_id = serializers.IntegerField(source='student.id', read_only=True, allow_null=True)
    student_username = serializers.CharField(source='student.username', read_only=True, allow_null=True)
    student_name = serializers.SerializerMethodField()
    remarks = serializers.SerializerMethodField()
    panelist_key = serializers.SerializerMethodField()
    evaluator_name = serializers.SerializerMethodField()

    class Meta:
        model = GradeBreakdown
        fields = [
            'id',
            'evaluation_type',
            'rubric_name',
            'criterion_name',
            'score_kind',
            'section_snapshot',
            'score',
            'max_score',
            'weight_snapshot',
            'normalized_score',
            'remarks',
            'panelist_key',
            'evaluator_name',
            'display_order',
            'student_id',
            'student_username',
            'student_name',
        ]

    def get_student_name(self, obj):
        return display_name(obj.student) if obj.student else None

    def _identity(self, obj):
        from .evaluator_identity import breakdown_identity
        return breakdown_identity(obj, self.context.get('legacy_panel_submissions'))

    def get_remarks(self, obj):
        return self._identity(obj)['remarks']

    def get_panelist_key(self, obj):
        return self._identity(obj)['panelist_key']

    def get_evaluator_name(self, obj):
        return self._identity(obj)['evaluator_name']


class StudentStageGradeSerializer(serializers.ModelSerializer):
    student_id = serializers.IntegerField(source='student.id', read_only=True)
    username = serializers.CharField(source='student.username', read_only=True)
    student_name = serializers.SerializerMethodField()

    class Meta:
        model = StudentStageGrade
        fields = [
            'id',
            'student_id',
            'username',
            'student_name',
            'panel_score',
            'adviser_score',
            'peer_score',
            'final_grade',
        ]

    def get_student_name(self, obj):
        return display_name(obj.student)


class TeamGradeSerializer(serializers.ModelSerializer):
    schedule_id = serializers.IntegerField(source='schedule.id', read_only=True, allow_null=True)
    defense_stage_id = serializers.IntegerField(source='defense_stage.id', read_only=True, allow_null=True)
    pit_event_config_id = serializers.IntegerField(source='pit_event_config.id', read_only=True, allow_null=True)
    defense_status = serializers.CharField(source='schedule.status', read_only=True, allow_null=True)
    scheduled_date = serializers.DateField(source='schedule.scheduled_date', read_only=True, allow_null=True)
    room = serializers.CharField(source='schedule.room', read_only=True, allow_null=True)
    team_id = serializers.IntegerField(source='team.id', read_only=True)
    team_name = serializers.CharField(source='team.name', read_only=True)
    project_title = serializers.SerializerMethodField()
    workflow = serializers.SerializerMethodField()
    team_level = serializers.CharField(source='team.level', read_only=True)
    year_level = serializers.CharField(source='team.year_level', read_only=True)
    team_status = serializers.CharField(source='team.status', read_only=True)
    adviser_name = serializers.SerializerMethodField()
    leader_name = serializers.SerializerMethodField()
    semester_id = serializers.IntegerField(source='semester.id', read_only=True)
    display_semester = serializers.CharField(source='semester.display_name', read_only=True)
    weights = serializers.SerializerMethodField()
    result = serializers.CharField(read_only=True)
    panelists = serializers.SerializerMethodField()
    breakdowns = serializers.SerializerMethodField()
    panel_evaluation_scores = serializers.SerializerMethodField()
    panel_evaluators_submitted = serializers.SerializerMethodField()
    panel_evaluators_required = serializers.SerializerMethodField()
    peer_per_student = StudentStageGradeSerializer(source='student_grades', many=True, read_only=True)
    peer_rating_evidence = serializers.SerializerMethodField()
    published_by_name = serializers.SerializerMethodField()
    verdict_by_name = serializers.SerializerMethodField()
    attempt_history = GradeAttemptHistorySerializer(many=True, read_only=True)
    minutes_id = serializers.SerializerMethodField()
    minutes_status = serializers.SerializerMethodField()
    minutes_has_pdf = serializers.SerializerMethodField()
    peer_eval_complete = serializers.SerializerMethodField()
    peer_submissions_submitted = serializers.SerializerMethodField()
    peer_submissions_required = serializers.SerializerMethodField()
    peer_evaluators_done = serializers.SerializerMethodField()
    peer_evaluators_total = serializers.SerializerMethodField()
    panel_complete = serializers.SerializerMethodField()
    adviser_complete = serializers.SerializerMethodField()
    adviser_required = serializers.SerializerMethodField()
    peer_required = serializers.SerializerMethodField()
    panel_only_evaluation = serializers.BooleanField(read_only=True)
    is_officially_complete = serializers.SerializerMethodField()
    grading_ready = serializers.SerializerMethodField()
    missing_components = serializers.SerializerMethodField()
    rubric_target_type = serializers.SerializerMethodField()
    members = serializers.SerializerMethodField()

    class Meta:
        model = TeamGrade
        fields = [
            'id',
            'schedule_id',
            'defense_stage_id',
            'pit_event_config_id',
            'defense_status',
            'scheduled_date',
            'room',
            'team_id',
            'team_name',
            'project_title',
            'project_version',
            'workflow',
            'team_level',
            'year_level',
            'team_status',
            'leader_name',
            'adviser_name',
            'semester_id',
            'display_semester',
            'scope',
            'stage_label',
            'panel_score',
            'adviser_score',
            'peer_score',
            'final_grade',
            'weights',
            'attempt_count',
            'verdict',
            'verdict_remarks',
            'verdict_by_name',
            'verdict_at',
            'revision_deadline',
            'revisions_cleared_at',
            'outcome_metadata',
            'clearance_remarks',
            'redefense_verification_required',
            'redefense_verified_at',
            'compliance_review_date',
            'attempt_history',
            'minutes_id',
            'minutes_status',
            'minutes_has_pdf',
            'status',
            'result',
            'panelists',
            'breakdowns',
            'panel_evaluation_scores',
            'peer_per_student',
            'peer_rating_evidence',
            'members',
            'peer_eval_complete',
            'peer_submissions_submitted',
            'peer_submissions_required',
            'peer_evaluators_done',
            'peer_evaluators_total',
            'panel_complete',
            'panel_evaluators_submitted',
            'panel_evaluators_required',
            'adviser_complete',
            'adviser_required',
            'peer_required',
            'panel_only_evaluation',
            'is_officially_complete',
            'grading_ready',
            'missing_components',
            'rubric_target_type',
            'published_by_name',
            'published_at',
            'created_at',
            'updated_at',
            'panel_score_is_override',
            'adviser_score_is_override',
            'peer_score_is_override',
        ]

    # Per-evaluator evidence and workflow detail. Stage overview cards only read
    # completion flags and verdicts, so context={'summary': True} omits these.
    SUMMARY_EXCLUDED_FIELDS = ('workflow', 'breakdowns', 'panel_evaluation_scores', 'peer_per_student',
                               'peer_rating_evidence', 'members', 'panelists', 'attempt_history')

    def get_fields(self):
        fields = super().get_fields()
        if self.context.get('summary'):
            for name in self.SUMMARY_EXCLUDED_FIELDS:
                fields.pop(name, None)
        return fields

    def to_representation(self, instance):
        data = super().to_representation(instance)
        summary = bool(self.context.get('summary'))
        if instance.scope == TeamGrade.SCOPE_CAPSTONE:
            row = _closed_grade_term(instance.team_id, instance.semester_id, instance.project_version)
            if row:
                snapshot = row.snapshot
                for target, source in {'team_name': 'name', 'team_level': 'level',
                        'year_level': 'year_level', 'team_status': 'status',
                        'adviser_name': 'adviser_name', 'leader_name': 'leader_name',
                        'project_title': 'project_title'}.items():
                    if source in snapshot:
                        data[target] = snapshot[source]
                if 'members' in snapshot and not summary:
                    data['members'] = [{'id': member['student_id'], 'student_id': member['student_id'],
                        'username': member.get('username', ''), 'name': member.get('name', ''),
                        'is_leader': member.get('is_leader', False)} for member in snapshot['members']]
                data['read_only'] = True
        if instance.scope == TeamGrade.SCOPE_PIT:
            # Keep historical values in storage without presenting them as PIT decisions.
            data.update({
                'verdict': '',
                'verdict_remarks': '',
                'verdict_by_name': None,
                'verdict_at': None,
                'revision_deadline': None,
            })
            for attempt in data.get('attempt_history', []):
                attempt.update({
                    'verdict': '',
                    'verdict_remarks': '',
                    'verdict_by_name': None,
                    'verdict_at': None,
                    'revision_deadline': None,
                })
        from .student_visibility import student_assessment_payload
        actor = self.context.get('actor') or getattr(self.context.get('request'), 'user', None)
        return student_assessment_payload(data, actor, grade=instance)

    def get_peer_rating_evidence(self, obj):
        from .masterlist import can_view_peer_evidence
        request = self.context.get('request')
        if not request or not can_view_peer_evidence(request.user, obj.scope, obj.team.year_level):
            return []
        rows = obj.peer_evaluation_submissions.filter(is_void=False, attempt_number=obj.attempt_count).select_related('evaluator', 'evaluatee')
        return [{'id': row.pk, 'student_id': row.evaluatee_id, 'student_name': display_name(row.evaluatee),
                 'evaluator_name': display_name(row.evaluator), 'is_self': row.evaluator_id == row.evaluatee_id,
                 'rating': row.weighted_score, 'criteria': row.breakdown} for row in rows]

    def get_members(self, obj):
        if not obj.team_id:
            return []
        memberships = obj.team.memberships.all()
        if 'memberships' not in getattr(obj.team, '_prefetched_objects_cache', {}):
            memberships = memberships.select_related('student')
        return [
            {
                'id': m.student_id,
                'student_id': m.student_id,
                'name': display_name(m.student),
                'is_leader': m.is_leader,
            }
            for m in memberships
        ]

    def _active_breakdowns(self, obj):
        cache = getattr(self, '_breakdown_rows', {})
        if obj.pk in cache:
            return cache[obj.pk]
        # Filtering a related queryset would discard its prefetched rows.
        prefetched = getattr(obj, '_prefetched_objects_cache', {}).get('breakdowns')
        rows = (
            [row for row in prefetched if not row.is_void]
            if prefetched is not None
            else obj.breakdowns.filter(is_void=False).select_related('rubric', 'student', 'source_submission__panelist')
        )
        cache[obj.pk] = list(rows)
        self._breakdown_rows = cache
        return cache[obj.pk]

    def get_breakdowns(self, obj):
        return GradeBreakdownSerializer(self._active_breakdowns(obj), many=True,
            context={'legacy_panel_submissions': self._legacy_panel_submissions(obj)}).data

    def _legacy_panel_submissions(self, obj):
        from .services import guest_panelist_remark_key
        return {guest_panelist_remark_key(row.guest_name, row.guest_code): row
                for row in self._panel_submissions(obj) if row.guest_code_id}

    def get_panel_evaluation_scores(self, obj):
        from .services import panelist_percentage_from_breakdowns
        from .outcome_rules import policy_for, selected_key
        from .evaluator_identity import breakdown_identity
        legacy = self._legacy_panel_submissions(obj)
        groups = {}
        for row in self._active_breakdowns(obj):
            if row.evaluation_type == GradeBreakdown.EVAL_PANEL:
                if policy_for(obj.schedule).get('per_concept') and (
                    not row.source_submission_id or row.source_submission.concept_key != selected_key(obj.schedule)):
                    continue
                key = breakdown_identity(row, legacy)['panelist_key']
                if key is None:
                    continue
                groups.setdefault(key, []).append(row)
        values = []
        for key, rows in groups.items():
            panelist_key = key
            students = {row.student_id for row in rows if row.student_id is not None} or {None}
            for student_id in sorted(students, key=lambda value: value or 0):
                selected = [row for row in rows if row.student_id in (None, student_id)]
                percentage = panelist_percentage_from_breakdowns(selected)
                values.append({'panelist_key': panelist_key, 'student_id': student_id,
                               'percentage': str(percentage) if percentage is not None else None})
        return values

    def get_panel_evaluators_submitted(self, obj):
        return self._grading_readiness(obj)['panel_evaluators_submitted']

    def get_panel_evaluators_required(self, obj):
        return self._grading_readiness(obj)['panel_evaluators_required']

    def get_rubric_target_type(self, obj):
        if obj.schedule and obj.schedule.rubric:
            return obj.schedule.rubric.target_type
        return 'team'

    def get_adviser_name(self, obj):
        return display_name(obj.team.adviser)

    def get_leader_name(self, obj):
        return display_name(obj.team.leader)

    def get_weights(self, obj):
        return {
            'panel': obj.panel_weight,
            'adviser': obj.adviser_weight,
            'peer': obj.peer_weight,
        }

    def _panel_submissions(self, obj):
        cache = getattr(self, '_submission_rows', {})
        if obj.pk not in cache:
            cache[obj.pk] = [row for row in obj.panelist_submissions.all()
                             if not row.is_void and row.schedule_id == obj.schedule_id]
            self._submission_rows = cache
        return cache[obj.pk]

    def get_panelists(self, obj):
        from .evaluator_identity import public_guest_name
        if not obj.schedule_id:
            return []
        panelists = [
            {
                'id': assignment.panelist_id,
                'username': assignment.panelist.username,
                'name': display_name(assignment.panelist),
            }
            for assignment in obj.schedule.panel_assignments.all()
        ]
        # Access expiry controls login, not membership of the assessment roster.
        # Keep submitted identities after revocation and use IDs instead of access codes.
        submitted_guests = {row.guest_code_id: row for row in self._panel_submissions(obj) if row.guest_code_id}
        invitations = {str(item.pk): item for item in [
            *obj.schedule.guest_invitations.all(), *obj.schedule.guest_panelist_codes.all(),
        ]}
        for guest_id in sorted(invitations.keys() | submitted_guests.keys()):
            invitation = invitations.get(guest_id)
            submission = submitted_guests.get(guest_id)
            if not submission and (not invitation or not invitation.is_active):
                continue
            name = (invitation.evaluator.name if invitation and invitation.evaluator_id
                    else invitation.guest_name if invitation else submission.guest_name)
            # Older clients also use username as their column lookup key.
            panelists.append({'id': None, 'username': f'guest:{guest_id}', 'name': public_guest_name(name),
                              'panelist_key': f'guest:{guest_id}', 'is_external': True})
        return panelists

    def get_published_by_name(self, obj):
        return display_name(obj.published_by)

    def get_project_title(self, obj):
        return obj.project_title_snapshot or obj.team.project_title

    def get_workflow(self, obj):
        from .defense_workflow import workflow_payload
        actor = self.context.get('actor') or getattr(self.context.get('request'), 'user', None)
        return workflow_payload(obj, actor=actor)

    def get_verdict_by_name(self, obj):
        return display_name(obj.verdict_by) if obj.verdict_by else None

    def get_minutes_id(self, obj):
        try:
            if obj.schedule_id and hasattr(obj.schedule, 'minutes') and obj.schedule.minutes is not None:
                return obj.schedule.minutes.id
        except Exception:
            pass
        return None

    def get_minutes_status(self, obj):
        try:
            if obj.schedule_id and hasattr(obj.schedule, 'minutes') and obj.schedule.minutes is not None:
                return obj.schedule.minutes.status
        except Exception:
            pass
        return None

    def get_minutes_has_pdf(self, obj):
        try:
            if obj.schedule_id and hasattr(obj.schedule, 'minutes') and obj.schedule.minutes is not None:
                return bool(obj.schedule.minutes.pdf_file)
        except Exception:
            pass
        return False

    def get_peer_eval_complete(self, obj):
        from .peer_eval import is_team_peer_eval_complete

        return is_team_peer_eval_complete(obj)

    def get_peer_submissions_submitted(self, obj):
        from .peer_eval import peer_submission_count

        return peer_submission_count(obj)

    def get_peer_submissions_required(self, obj):
        from .peer_eval import required_peer_submission_count

        return 0 if obj.panel_only_evaluation else required_peer_submission_count(obj.team)

    def get_peer_evaluators_done(self, obj):
        return self._peer_summary(obj)['evaluators_done']

    def get_peer_evaluators_total(self, obj):
        return self._peer_summary(obj)['evaluators_total']

    def _peer_summary(self, obj):
        from .peer_eval import peer_completion_summary
        if obj.panel_only_evaluation:
            return {'evaluators_done': 0, 'evaluators_total': 0}
        if not hasattr(self, '_peer_summary_cache'):
            self._peer_summary_cache = {}
        if obj.pk not in self._peer_summary_cache:
            self._peer_summary_cache[obj.pk] = peer_completion_summary(obj)
        return self._peer_summary_cache[obj.pk]

    def _grading_readiness(self, obj):
        from .services import team_grading_readiness
        if not hasattr(self, '_readiness_cache'):
            self._readiness_cache = {}
        key = (obj.pk, obj.updated_at)
        if key not in self._readiness_cache:
            self._readiness_cache[key] = team_grading_readiness(obj, obj.semester, obj.scope)
        return self._readiness_cache[key]

    def get_panel_complete(self, obj):
        return self._grading_readiness(obj)['panel_complete']

    def get_adviser_complete(self, obj):
        return self._grading_readiness(obj)['adviser_complete']

    def get_adviser_required(self, obj):
        return self._grading_readiness(obj)['adviser_required']

    def get_peer_required(self, obj):
        return self._grading_readiness(obj)['peer_required']

    def get_is_officially_complete(self, obj):
        from .services import group_settings_for_grade

        return bool(group_settings_for_grade(obj).get('is_officially_complete'))

    def get_grading_ready(self, obj):
        return self._grading_readiness(obj)['ready']

    def get_missing_components(self, obj):
        return self._grading_readiness(obj)['missing_components']


class TeamGradeUpdateSerializer(serializers.Serializer):
    panel_score = serializers.DecimalField(
        max_digits=5,
        decimal_places=2,
        min_value=0,
        max_value=100,
        required=False,
        allow_null=True,
    )
    adviser_score = serializers.DecimalField(
        max_digits=5,
        decimal_places=2,
        min_value=0,
        max_value=100,
        required=False,
        allow_null=True,
    )
    peer_score = serializers.DecimalField(
        max_digits=5,
        decimal_places=2,
        min_value=0,
        max_value=100,
        required=False,
        allow_null=True,
    )
    status = serializers.ChoiceField(
        choices=[choice[0] for choice in TeamGrade.STATUS_CHOICES],
        required=False,
    )

    def validate(self, attrs):
        if not attrs:
            raise serializers.ValidationError('At least one score or status field is required.')

        # Block if editing disabled grading components
        grade = self.context['grade']
        if grade.panel_only_evaluation:
            errors = {field: 'This evaluation is not required for a panel-only concept hearing.'
                      for field in ('adviser_score', 'peer_score') if field in attrs}
            if errors:
                raise serializers.ValidationError(errors)
        if 'adviser_score' in attrs and grade.scope == TeamGrade.SCOPE_CAPSTONE:
            semester = grade.semester
            if not getattr(semester, 'capstone_adviser_grading_enabled', True):
                raise serializers.ValidationError({
                    'adviser_score': 'Adviser grading is disabled for this semester. Enable it in Evaluation Settings first.'
                })

        if attrs.get('status') == TeamGrade.STATUS_PUBLISHED:
            instance = self.context['grade']
            score_map = {
                'panel_score': instance.panel_score,
                'adviser_score': instance.adviser_score,
                'peer_score': instance.peer_score,
            }
            score_map.update({key: value for key, value in attrs.items() if key in score_map})
            missing = [
                field
                for field in instance.required_score_fields
                if score_map.get(field) is None
            ]
            if missing:
                raise serializers.ValidationError({'status': 'Only complete grades can be published.'})
        return attrs

    def save(self):
        grade = self.context['grade']
        for field in ['panel_score', 'adviser_score', 'peer_score']:
            if field in self.validated_data:
                setattr(grade, field, self.validated_data[field])
                setattr(grade, f'{field.split("_score")[0]}_score_is_override', True)
        if 'status' in self.validated_data and self.validated_data['status'] != TeamGrade.STATUS_PUBLISHED:
            grade.status = self.validated_data['status']
        grade.save()
        from .services import maybe_auto_finalize_passed_grade

        maybe_auto_finalize_passed_grade(grade)
        return grade


class GradeCenterOptionsSerializer(serializers.Serializer):
    statuses = serializers.ListField(child=serializers.CharField())
    year_levels = serializers.ListField(child=serializers.CharField())
    scopes = serializers.ListField(child=serializers.DictField())
