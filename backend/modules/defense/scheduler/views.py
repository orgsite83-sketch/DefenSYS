from django.core.exceptions import ValidationError
from django.db import transaction
from django.db.models import F, Prefetch, Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import status, serializers as drf_serializers
from rest_framework.permissions import BasePermission, IsAuthenticated
from rest_framework.response import Response
from defensys_backend.read_projection import ReadAPIView as APIView, read_projection

from grading.grades.section_scoring import section_payload, require_section_client
from grading.grades.models import GradeBreakdown, TeamGrade, PanelistGradeSubmission
from grading.rubrics.models import Rubric
from grading.grades.services import (
    GradeContextService,
    guest_panelist_remark_key,
    panelist_remark_key_for_user,
    panelist_result_payload,
    previous_panel_attempt_results,
    require_grade_editable,
    submit_panelist_grade,
    weights_for_schedule,
)
from authentication_access_control.audit import audit_scope_metadata, log_high_impact_action
from authentication_access_control.guest_authentication import (
    GuestJWTAuthentication,
    IsGuestPanelist,
)
from authentication_access_control.models import SystemAuditLog
from authentication_access_control.scopes import manageable_schedules_for
from authentication_access_control.workspaces import workspace_schedules_for
from user_management.permissions import IsPanelist, CanManageModule
from user_management.models import GuestPanelistCode
from user_management.external_evaluators import invitation_payload

from .models import DefenseSchedule, SchedulePanelist, PitEventGradingConfig, PanelistEvaluationDraft
from .panelist_evaluation import (
    draft_payload, evaluation_context, grading_unavailable_reason,
    save_evaluation_draft, validate_evaluation_submissions,
    verdict_unavailable_reason, owner_evaluation_state, EvaluationDraftConflict, require_draft_version,
)
from academic_period_management.models import Semester
from student_teams.models import StudentTeam

from .pit_config import check_pit_event_locked, get_pit_event_config, pit_event_config_payload, upsert_pit_event_config
from defense.template_files import template_save
from .event_scope import pit_events_for_user, require_event_management, require_pit_year
from .serializers import (
    ConfirmSchedulePlanSerializer,
    DefenseScheduleSerializer,
    DefenseScheduleStatusSerializer,
    DefenseSchedulePatchSerializer,
    DefenseScheduleWriteSerializer,
    ScheduleImportConflictSerializer,
    GenerateSchedulePlanSerializer,
    active_semester,
    schedule_options_payload,
    schedule_queryset,
)


def counts_payload(queryset=None, base_queryset=None):
    base = base_queryset if base_queryset is not None else schedule_queryset()
    current = queryset if queryset is not None else base
    return {
        'all': base.count(),
        'filtered': current.count(),
        'scheduled': current.filter(status=DefenseSchedule.STATUS_SCHEDULED).count(),
        'done': current.filter(status=DefenseSchedule.STATUS_DONE).count(),
        'cancelled': current.filter(status=DefenseSchedule.STATUS_CANCELLED).count(),
        'archived': current.filter(status=DefenseSchedule.STATUS_ARCHIVED).count(),
    }


from .services import schedule_audit_values


def list_payload(queryset=None, base_queryset=None, user=None, include_options=True):
    base = base_queryset if base_queryset is not None else schedule_queryset()
    current = queryset if queryset is not None else base
    payload = {
        'schedules': DefenseScheduleSerializer(current, many=True).data,
        'counts': counts_payload(current, base_queryset=base),
    }
    if include_options:
        payload.update(schedule_options_payload(user=user))
    return payload


def filter_schedules(request, queryset=None):
    queryset = queryset if queryset is not None else schedule_queryset()
    search = request.query_params.get('search', '').strip()
    scope = request.query_params.get('scope', '').strip()
    status_filter = request.query_params.get('status', '').strip()
    date = request.query_params.get('date', '').strip()

    if search:
        queryset = queryset.filter(
            Q(team__name__icontains=search)
            | Q(team__project_title__icontains=search)
            | Q(room__icontains=search)
            | Q(event_name__icontains=search)
            | Q(defense_stage__label__icontains=search)
            | Q(panel_assignments__panelist__first_name__icontains=search)
            | Q(panel_assignments__panelist__last_name__icontains=search)
            | Q(panel_assignments__panelist__username__icontains=search)
        ).distinct()
    if scope:
        queryset = queryset.filter(scope=scope)
    if status_filter:
        queryset = queryset.filter(status=status_filter)
    if date:
        queryset = queryset.filter(scheduled_date=date)
    return queryset


class DefenseScheduleListCreateView(APIView):
    def get_permissions(self):
        if self.request.method == 'GET':
            return [IsAuthenticated()]
        return [CanManageModule()]

    def get(self, request):
        scoped = workspace_schedules_for(request.user, request.query_params.get('workspace'))
        if request.query_params.get('view') == 'import-conflicts':
            # Keep the same visibility rules, without loading grades, materials,
            # teams and picker options just to check appointment collisions.
            appointments = scoped.select_related(None).prefetch_related(None).select_related('team').prefetch_related(
                'panel_assignments',
            ).filter(status=DefenseSchedule.STATUS_SCHEDULED)
            return Response({'schedules': ScheduleImportConflictSerializer(appointments, many=True).data})
        base = schedule_queryset(scoped)
        can_manage = CanManageModule().has_permission(request, self)
        return Response(
            list_payload(
                filter_schedules(request, base),
                base_queryset=base,
                user=request.user,
                include_options=can_manage,
            )
        )

    def post(self, request):
        serializer = DefenseScheduleWriteSerializer(data=request.data, context={'request': request})
        serializer.is_valid(raise_exception=True)
        schedule = serializer.save()
        if request.query_params.get('response') == 'compact':
            # Imports acknowledge each committed slot; the client refreshes
            # the board once after the loop instead of rebuilding it per slot.
            return Response({'schedule_id': schedule.pk}, status=status.HTTP_201_CREATED)
        base = manageable_schedules_for(request.user)
        schedule = base.get(pk=schedule.pk)
        return Response(
            {
                'schedule': DefenseScheduleSerializer(schedule).data,
                'created_invitations': [invitation_payload(i) for i in GuestPanelistCode.objects.filter(schedules=schedule)],
                **list_payload(base_queryset=base, user=request.user),
            },
            status=status.HTTP_201_CREATED,
        )


class PitEventConfigLookupView(APIView):
    permission_classes = [CanManageModule]

    def get(self, request):
        semester_id = request.query_params.get('semester_id')
        if semester_id:
            semester = get_object_or_404(Semester.objects.select_related('school_year'), pk=semester_id)
        else:
            semester = active_semester()
            if semester is None:
                return Response(
                    {'detail': 'No active semester is configured.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )

        from authentication_access_control.scopes import is_pit_lead_only, _pit_year
        pit_lead = is_pit_lead_only(request.user)
        pit_year = _pit_year(request.user) if pit_lead else None
        if pit_lead and not pit_year:
            return Response({'detail': 'Your account is not assigned to a PIT year level.'}, status=403)

        event_name = request.query_params.get('event_name', '').strip()
        if not event_name:
            configs = pit_events_for_user(request.user, semester=semester).select_related('panel_rubric', 'peer_rubric').prefetch_related('deliverables').order_by('event_name')
            allowed = set(pit_events_for_user(request.user).values_list('semester_id', flat=True))
            current = active_semester()
            if current:
                allowed.add(current.pk)
            return Response({'configs': [pit_event_config_payload(c) for c in configs],
                'history_semesters': [{'id': t.pk, 'label': t.display_name} for t in
                    Semester.objects.filter(pk__in=allowed).select_related('school_year')
                        .exclude(pk=current.pk if current else None)
                        .order_by('-school_year__label', 'label')]})

        config = get_pit_event_config(semester, event_name)
        if config:
            require_event_management(request.user, config)
        if config is None:
            default_config = {
                'id': None,
                'event_name': event_name,
                'year_level': pit_year or '',
                'panel_rubric_id': None,
                'panel_rubric_name': None,
                'peer_rubric_id': None,
                'peer_rubric_name': None,
                'panel_weight': 80,
                'peer_weight': 20,
                'is_officially_complete': False,
                'peer_grading_enabled': True,
                'concept_config': {},
                'archive_file_template': '',
                'deliverables': [],
            }
            return Response({'config': default_config})
        return Response({'config': pit_event_config_payload(config)})

    @transaction.atomic
    def delete(self, request):
        config_id = request.query_params.get('config_id')
        if not config_id:
            return Response(
                {'detail': 'config_id query parameter is required.'},
                status=status.HTTP_400_BAD_REQUEST,
            )
        config = get_object_or_404(PitEventGradingConfig.objects.select_for_update(), pk=config_id)
        require_event_management(request.user, config)

        is_locked, lock_reason = check_pit_event_locked(config)
        if is_locked:
            return Response(
                {'detail': f'Cannot delete PIT event configuration "{config.event_name}": {lock_reason}'},
                status=status.HTTP_409_CONFLICT,
            )

        from .pit_config import pit_event_audit_values
        log_high_impact_action(category=SystemAuditLog.CATEGORY_SCHEDULING,
            action='pit_event.delete', target=config, old_values=pit_event_audit_values(config),
            new_values={'scope': 'pit', 'year_level': config.year_level, 'deleted': True},
            request=request, strict=True)
        config.delete()
        return Response({'success': True}, status=status.HTTP_200_OK)

    @template_save(pit=True)
    def post(self, request):
        event_name = request.data.get('event_name', '').strip()
        if not event_name:
            return Response(
                {'detail': 'event_name is required.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        from authentication_access_control.scopes import is_pit_lead_only, _pit_year
        pit_lead = is_pit_lead_only(request.user)
        if pit_lead:
            pit_year = _pit_year(request.user)
            if not pit_year:
                return Response(
                    {'detail': 'Your account is not assigned to a PIT year level.'},
                    status=status.HTTP_403_FORBIDDEN,
                )
            if request.data.get('year_level') and request.data['year_level'] != pit_year:
                return Response(
                    {'detail': 'PIT Leads can manage only their assigned year level.'},
                    status=status.HTTP_403_FORBIDDEN,
                )
        else:
            pit_year = request.data.get('year_level', '')

        semester_id = request.data.get('semester_id')
        if semester_id:
            semester = get_object_or_404(Semester.objects.select_related('school_year'), pk=semester_id)
        else:
            semester = active_semester()
            if semester is None:
                return Response(
                    {'detail': 'No active semester is configured.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )

        panel_rubric_id = request.data.get('panel_rubric_id')
        peer_rubric_id = request.data.get('peer_rubric_id')
        
        try:
            panel_weight = int(request.data.get('panel_weight'))
            peer_weight = int(request.data.get('peer_weight'))
        except (TypeError, ValueError):
            return Response(
                {'detail': 'panel_weight and peer_weight must be integers.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        archive_file_template = request.data.get('archive_file_template')
        event_code = request.data.get('event_code')
        deliverables = request.data.get('deliverables')
        if deliverables is not None and not isinstance(deliverables, list):
            return Response(
                {'detail': 'deliverables must be a list.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        # Retrieve Rubrics (optional)
        panel_rubric = Rubric.objects.filter(pk=panel_rubric_id).first() if panel_rubric_id else None
        peer_rubric = Rubric.objects.filter(pk=peer_rubric_id).first() if peer_rubric_id else None

        if pit_lead:
            rubric_check = Q(created_by=request.user) | Q(created_by__isnull=True)
            if pit_year:
                rubric_check |= Q(created_by__pit_lead_year=pit_year)
            if panel_rubric_id and not Rubric.objects.filter(rubric_check, pk=panel_rubric_id).exists():
                return Response(
                    {'detail': 'Selected Panel Rubric is not permitted for your PIT year level.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            if peer_rubric_id and not Rubric.objects.filter(rubric_check, pk=peer_rubric_id).exists():
                return Response(
                    {'detail': 'Selected Peer Rubric is not permitted for your PIT year level.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )

        peer_grading_enabled = request.data.get('peer_grading_enabled')
        if peer_grading_enabled is not None:
            if isinstance(peer_grading_enabled, str):
                peer_grading_enabled = peer_grading_enabled.strip().lower() in ('true', '1', 'yes')
            else:
                peer_grading_enabled = bool(peer_grading_enabled)

        try:
            require_pit_year(pit_year)
            if 'config_id' in request.data and request.data['config_id'] is None:
                raise ValidationError({'config_id': 'Choose a valid PIT event to edit.'})
            config = upsert_pit_event_config(
                semester=semester,
                event_name=event_name,
                year_level=pit_year,
                config_id=request.data.get('config_id'),
                user=request.user,
                request=request,
                event_code=event_code,
                panel_rubric=panel_rubric,
                peer_rubric=peer_rubric,
                panel_weight=panel_weight,
                peer_weight=peer_weight,
                archive_file_template=archive_file_template,
                deliverables=deliverables,
                peer_grading_enabled=peer_grading_enabled,
                concept_config=request.data.get('concept_config'),
                shared_deliverables=request.data.get('shared_deliverables'),
                project_setup_policy=request.data.get('project_setup_policy'),
            )
            return Response({'config': pit_event_config_payload(config)}, status=status.HTTP_200_OK)
        except ValidationError as e:
            return Response(
                {'detail': e.message if hasattr(e, 'message') else str(e)},
                status=status.HTTP_400_BAD_REQUEST,
            )


class DefenseScheduleGeneratePlanView(APIView):
    permission_classes = [CanManageModule]

    def post(self, request):
        if request.data.get('planning_mode') == 'adviser_auto':
            from .capstone_planning import preview_plan
            with read_projection():
                return Response(preview_plan(request.user, request.data))
        # A preview is read-only, despite using POST for its configuration.
        # Reuse pure domain reads only within this request; confirmation still
        # validates again against fresh data before committing any schedules.
        with read_projection():
            serializer = GenerateSchedulePlanSerializer(data=request.data, context={'request': request})
            serializer.is_valid(raise_exception=True)
            slots = serializer.generate_slots()
            payload = {
                'slots': slots,
                'slot_count': sum(slot.get('session_key') is not None for slot in slots),
                'unassigned_count': sum(slot.get('session_key') is None for slot in slots),
            }
            if request.query_params.get('response') != 'compact':
                payload.update(schedule_options_payload(user=request.user))
            return Response(payload)


class DefenseScheduleConfirmPlanView(APIView):
    permission_classes = [CanManageModule]

    def post(self, request):
        if request.data.get('planning_mode') == 'adviser_auto':
            from .capstone_planning import confirm_plan
            batch = confirm_plan(request.user, request.data)
            ids = list(batch.schedules.order_by('pk').values_list('pk', flat=True))
            from defense.redemo.models import ReDemoAppointment
            import uuid
            demos = list(ReDemoAppointment.objects.filter(request_id__in=[
                uuid.uuid5(batch.pk, f're_demo:{pk}') for pk in batch.inputs.get('team_ids', [])
            ]).values_list('pk', flat=True))
            invitations = GuestPanelistCode.objects.filter(schedules__pk__in=ids).distinct()
            return Response({'batch_id': str(batch.pk), 'schedule_ids': ids, 're_demo_ids': demos,
                'activity_ids': [f'defense:{pk}' for pk in ids] + [f'redemo:{pk}' for pk in demos],
                'created_count': len(ids) + len(demos),
                'created_invitations': [invitation_payload(item) for item in invitations]}, status=201)
        serializer = ConfirmSchedulePlanSerializer(data=request.data, context={'request': request})
        serializer.is_valid(raise_exception=True)
        schedules = serializer.save()
        if request.query_params.get('response') == 'compact':
            # The batch has committed. Return its acknowledgement and guest
            # access details without serializing the entire operations board.
            schedule_ids = [schedule.pk for schedule in schedules]
            invitations = GuestPanelistCode.objects.filter(schedules__pk__in=schedule_ids).distinct().select_related(
                'evaluator',
            ).prefetch_related(Prefetch('schedules', queryset=DefenseSchedule.objects.select_related('team', 'defense_stage')))
            return Response({
                'created_count': len(schedule_ids),
                'schedule_ids': schedule_ids,
                'created_invitations': [invitation_payload(item) for item in invitations],
            }, status=status.HTTP_201_CREATED)
        base = manageable_schedules_for(request.user)
        schedules = base.filter(pk__in=[schedule.pk for schedule in schedules])
        return Response(
            {
                'schedules_created': DefenseScheduleSerializer(schedules, many=True).data,
                'created_count': schedules.count(),
                'created_invitations': [invitation_payload(i) for i in GuestPanelistCode.objects.filter(schedules__in=schedules).distinct()],
                **list_payload(base_queryset=base, user=request.user),
            },
            status=status.HTTP_201_CREATED,
        )


class CapstoneSchedulingWorkspaceView(APIView):
    permission_classes = [CanManageModule]

    def get(self, request):
        from .capstone_planning import workspace
        return Response(workspace(request.user, request.query_params.get('semester_id')))

    def post(self, request):
        from .capstone_planning import save_assignments
        return Response(save_assignments(request.user, request.data))


class DefenseScheduleDetailView(APIView):
    permission_classes = [CanManageModule]

    def get_object(self, schedule_id):
        return get_object_or_404(manageable_schedules_for(self.request.user), pk=schedule_id)

    def patch(self, request, schedule_id):
        schedule = self.get_object(schedule_id)
        serializer = DefenseSchedulePatchSerializer(
            data=request.data,
            context={'schedule': schedule, 'request': request},
        )
        serializer.is_valid(raise_exception=True)
        schedule = serializer.save()
        base = manageable_schedules_for(request.user)
        schedule = base.get(pk=schedule.pk)
        return Response({
            'schedule': DefenseScheduleSerializer(schedule).data,
            **list_payload(base_queryset=base, user=request.user),
        })

    def delete(self, request, schedule_id):
        schedule = self.get_object(schedule_id)
        from .services import delete_schedule
        delete_schedule(schedule, actor=request.user, request=request)
        base = manageable_schedules_for(request.user)
        return Response(list_payload(base_queryset=base, user=request.user), status=status.HTTP_200_OK)


def _grade_weights_payload(schedule, raw_weights):
    payload = {
        'panel': raw_weights['panel_weight'],
        'peer': raw_weights['peer_weight'],
    }
    if schedule.scope == DefenseSchedule.SCOPE_CAPSTONE:
        payload['adviser'] = raw_weights.get('adviser_weight', 0)
    return payload


def _panel_rubric_payload(rubric, grade_weights):
    from grading.grades.section_scoring import section_definitions
    if rubric is None:
        return None
    return {
        'id': rubric.id,
        'name': rubric.name,
        'status': rubric.status,
        'evaluation_type': rubric.evaluation_type,
        'scale': rubric.scale,
        'scope': rubric.scope,
        'context_label': rubric.context_label,
        'display_semester': rubric.semester.display_name,
        'target_type': rubric.target_type,
        'scoring_sections': section_definitions(rubric),
        'criteria': [
            {
                'id': criterion.id,
                'name': criterion.name,
                'max_score': criterion.max_score,
                'scale': criterion.scale,
                'description': criterion.description,
                'target_type': criterion.target_type,
                'section': criterion.section or '',
                'weight': float(criterion.weight) if criterion.weight is not None else 0.0,
            }
            for criterion in rubric.criteria.order_by('display_order', 'id')
        ],
        'weights': grade_weights,
    }


# Verdicts close schedules without removing the panel's assignment or read access.
PANELIST_ASSIGNMENT_STATUSES = (
    DefenseSchedule.STATUS_SCHEDULED,
    DefenseSchedule.STATUS_DONE,
    DefenseSchedule.STATUS_ARCHIVED,
)


def _panelist_has_schedule_assignment(user, team_id, schedule_id=None, *, include_completed=False):
    qs = SchedulePanelist.objects.filter(
        panelist=user,
        schedule__team_id=team_id,
        schedule__status__in=(PANELIST_ASSIGNMENT_STATUSES if include_completed
                             else (DefenseSchedule.STATUS_SCHEDULED,)),
    )
    if schedule_id is not None:
        qs = qs.filter(schedule_id=schedule_id)
    return qs.exists()


class PanelistAssignmentsView(APIView):
    """
    API endpoint for panelists to view their assigned defense schedules.
    Returns teams and rubrics assigned to the authenticated panelist.
    """
    permission_classes = [IsAuthenticated, IsPanelist]

    def get(self, request):
        panelist_id = request.user.id
        requested_id = request.query_params.get('panelist_id', '').strip()
        if requested_id:
            try:
                if int(requested_id) != panelist_id:
                    return Response(
                        {'detail': 'You do not have permission to view another panelist\'s assignments.'},
                        status=status.HTTP_403_FORBIDDEN,
                    )
            except ValueError:
                return Response(
                    {'detail': 'panelist_id must be a valid integer.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )

        schedules = (
            schedule_queryset()
            .filter(
                panel_assignments__panelist_id=panelist_id,
                status__in=PANELIST_ASSIGNMENT_STATUSES,
            )
            .select_related('rubric__semester', 'semester', 'defense_stage')
            .prefetch_related('team__memberships__student', 'rubric__criteria')
            .distinct()
            .order_by('scheduled_date', 'start_time', 'team__name')
        )

        submitted_subs = (
            PanelistGradeSubmission.objects.filter(panelist_id=panelist_id, is_void=False)
            .select_related('schedule')
            .prefetch_related('criterion_scores', 'section_scores')
        )
        sub_map = {}
        for sub in submitted_subs:
            sub_map.setdefault(sub.schedule_id, []).append(sub)

        # Get set of schedule IDs where this panelist is designated as chair
        chair_schedule_ids = set(
            SchedulePanelist.objects.filter(
                schedule_id__in=[s.id for s in schedules],
                panelist_id=panelist_id,
                is_chair=True,
            ).values_list('schedule_id', flat=True)
        )

        team_grades = (
            TeamGrade.objects.filter(schedule_id__in=[s.id for s in schedules])
            .with_relations()
        )
        grade_map = {tg.schedule_id: tg for tg in team_grades}
        drafts = {
            draft.schedule_id: draft for draft in PanelistEvaluationDraft.objects.filter(
                schedule__in=schedules, panelist_id=panelist_id,
            )
        }

        teams_data = []
        rubrics_data = []
        seen_rubric_ids = set()

        for schedule in schedules:
            subs = sub_map.get(schedule.id, [])
            from .panelist_evaluation import evaluation_complete
            is_posted = evaluation_complete(schedule, subs)

            submissions_data = []
            for sub in subs:
                submissions_data.append({
                    'student_id': sub.student_id,
                    'concept_key': sub.concept_key,
                    'remarks': sub.remarks or '',
                    'section_scores': section_payload(sub),
                    'criteria_scores': [
                        {
                            'criterion_id': cs.criterion_id,
                            'score': float(cs.score),
                            'max_score': float(cs.max_score_snapshot),
                        }
                        for cs in sub.criterion_scores.all()
                    ],
                })

            is_chair = schedule.id in chair_schedule_ids
            team_grade = grade_map.get(schedule.id)

            team_payload = _team_assignment_payload(
                schedule,
                is_posted=is_posted,
                submissions=submissions_data,
                is_chair=is_chair,
                team_grade=team_grade,
                actor=request.user,
            )
            team_payload['draft'] = None if is_posted else draft_payload(
                drafts.get(schedule.id), team_payload['draft_context'],
            )
            teams_data.append(team_payload)

            if schedule.rubric_id and schedule.rubric_id not in seen_rubric_ids:
                rubrics_data.append(team_payload.get('panel_rubric'))
                seen_rubric_ids.add(schedule.rubric_id)

        from defense.redemo.planning import assigned_teams
        teams_data.extend(assigned_teams(request.user))
        return Response({
            'teams': teams_data,
            'rubrics': [item for item in rubrics_data if item is not None],
            'schedules_count': len(teams_data),
        })


class PanelistResultsView(APIView):
    """Completed panel grades for the authenticated panelist (Results tab)."""

    permission_classes = [IsAuthenticated, IsPanelist]

    def get(self, request):
        panelist_key = panelist_remark_key_for_user(request.user)
        grade_ids = (
            GradeBreakdown.objects.filter(
                evaluation_type=GradeBreakdown.EVAL_PANEL,
                is_void=False,
                remarks__startswith=panelist_key,
            )
            .values_list('team_grade_id', flat=True)
            .distinct()
        )
        team_grades = (
            TeamGrade.objects.filter(id__in=grade_ids)
            .with_relations()
            .order_by('-schedule__scheduled_date', '-schedule__start_time', 'team__name')
        )

        results = []
        for grade in team_grades:
            if not _panelist_has_schedule_assignment(
                request.user,
                grade.team_id,
                grade.schedule_id,
                include_completed=True,
            ):
                continue
            item = panelist_result_payload(grade, panelist_key)
            if item:
                results.append(item)

        previous = PanelistGradeSubmission.objects.filter(
            panelist=request.user, schedule__panel_assignments__panelist=request.user,
            schedule__status__in=PANELIST_ASSIGNMENT_STATUSES, is_void=False,
        ).exclude(schedule_id=F('team_grade__schedule_id')).select_related(
            'schedule__team', 'schedule__semester__school_year', 'schedule__defense_stage', 'student',
        ).prefetch_related('criterion_scores', 'section_scores').distinct()
        results.extend(previous_panel_attempt_results(previous))
        results.sort(
            key=lambda row: (
                row.pop('_sort_date', None) or '',
                str(row.pop('_sort_time', None) or ''),
                row.get('teamName', ''),
            ),
            reverse=True,
        )

        return Response({'results': results})


class PanelistGradeSubmissionView(APIView):
    """
    API endpoint for panelists to submit their grades for a team.
    Creates or updates grade breakdown entries for the panelist's evaluation.
    """
    permission_classes = [IsAuthenticated, IsPanelist]

    def post(self, request):
        team_id = request.data.get('team_id')
        schedule_id = request.data.get('schedule_id')
        body_panelist_id = request.data.get('panelist_id')

        submissions_payload = request.data.get('submissions')
        if not submissions_payload:
            criteria_scores = request.data.get('criteria_scores', [])
            remarks = request.data.get('remarks', '')
            if not criteria_scores:
                return Response(
                    {'detail': 'team_id and criteria_scores or submissions are required.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            submissions_payload = [{
                'student_id': None,
                'criteria_scores': criteria_scores,
                'remarks': remarks,
            }]

        if not team_id:
            return Response(
                {'detail': 'team_id is required.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if not isinstance(submissions_payload, list) or not submissions_payload:
            return Response(
                {'detail': 'submissions must be a non-empty list.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if body_panelist_id is not None and str(body_panelist_id) != str(request.user.id):
            return Response(
                {'detail': 'You do not have permission to submit grades for another panelist.'},
                status=status.HTTP_403_FORBIDDEN,
            )

        try:
            from academic_period_management.models import Semester

            panelist = request.user

            try:
                team = StudentTeam.objects.get(id=team_id)
            except StudentTeam.DoesNotExist:
                return Response(
                    {'detail': 'Team not found.'},
                    status=status.HTTP_404_NOT_FOUND,
                )

            schedule = None
            if schedule_id:
                schedule = (
                    schedule_queryset()
                    .filter(pk=schedule_id, team=team)
                    .first()
                )
            if schedule is None:
                schedule = (
                    schedule_queryset()
                    .filter(
                        team=team,
                        panel_assignments__panelist=panelist,
                        status=DefenseSchedule.STATUS_SCHEDULED,
                    )
                    .first()
                )

            if not _panelist_has_schedule_assignment(
                panelist,
                team.id,
                schedule.id if schedule else None,
            ):
                return Response(
                    {'detail': 'You are not assigned to grade this team.'},
                    status=status.HTTP_403_FORBIDDEN,
                )

            if schedule is None:
                return Response({'detail': 'A defense schedule is required for grading.'}, status=400)
            reason = grading_unavailable_reason(schedule)
            if reason:
                return Response({'detail': reason}, status=400)
            if request.data.get('evaluation_context') and request.data['evaluation_context'] != evaluation_context(schedule, schedule.grade_records.first()):
                return Response({'detail': 'This evaluation has changed. Refresh the assignment before submitting.'}, status=400)
            require_section_client(schedule, request.data, panelist=panelist)
            submissions_payload = validate_evaluation_submissions(schedule, submissions_payload)

            from .panelist_evaluation import owner_evaluation_complete, existing_submission_matches
            if owner_evaluation_complete(schedule, panelist=panelist):
                return Response({'detail': 'Your grades have already been submitted and locked.'}, status=400)

            if not team.semester:
                return Response(
                    {'detail': 'This team has no semester assigned.'},
                    status=status.HTTP_400_BAD_REQUEST
                )
            semester = team.semester

            if schedule:
                team_grade = GradeContextService.get_for_panel_submission(schedule, panelist=panelist)
            else:
                team_grade, _created = GradeContextService.get_or_create_unscheduled_team(
                    team=team,
                )

            if team_grade.status in TeamGrade.LOCKED_STATUSES:
                return Response(
                    {'detail': 'Grades for this team have already been finalized and cannot be changed.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )

            try:
                require_grade_editable(team_grade)
            except ValidationError as e:
                return Response(
                    {'detail': e.message if hasattr(e, 'message') else str(e)},
                    status=status.HTTP_400_BAD_REQUEST,
                )

            target_type = 'team'
            if schedule and schedule.rubric:
                target_type = schedule.rubric.target_type

            is_individual = (target_type == 'individual')
            is_both = (target_type == 'both')

            memberships = list(team.memberships.select_related('student').all())
            team_student_ids = {m.student_id for m in memberships}

            from django.db import transaction
            with transaction.atomic():
                StudentTeam.objects.select_for_update().get(pk=team.pk)
                schedule = DefenseSchedule.objects.select_for_update().get(pk=schedule.pk)
                submissions_payload = validate_evaluation_submissions(schedule, submissions_payload)
                require_draft_version(schedule, request.data, panelist=panelist)
                for item in submissions_payload:
                    if existing_submission_matches(schedule, item, panelist=panelist):
                        continue
                    student_id = item.get('student_id')
                    student = None
                    if is_individual:
                        if student_id in (None, ''):
                            return Response(
                                {'detail': 'student_id is required for individual rubric grading.'},
                                status=status.HTTP_400_BAD_REQUEST,
                            )
                        try:
                            student_id_int = int(student_id)
                        except (TypeError, ValueError):
                            return Response(
                                {'detail': 'student_id must be an integer.'},
                                status=status.HTTP_400_BAD_REQUEST,
                            )
                        if student_id_int not in team_student_ids:
                            return Response(
                                {'detail': f'Student with ID {student_id} is not a member of this team.'},
                                status=status.HTTP_400_BAD_REQUEST,
                            )
                        student = next(m.student for m in memberships if m.student_id == student_id_int)
                    elif is_both:
                        if student_id not in (None, ''):
                            try:
                                student_id_int = int(student_id)
                            except (TypeError, ValueError):
                                return Response(
                                    {'detail': 'student_id must be an integer.'},
                                    status=status.HTTP_400_BAD_REQUEST,
                                )
                            if student_id_int not in team_student_ids:
                                return Response(
                                    {'detail': f'Student with ID {student_id} is not a member of this team.'},
                                    status=status.HTTP_400_BAD_REQUEST,
                                )
                            student = next(m.student for m in memberships if m.student_id == student_id_int)

                    item_criteria_scores = item.get('criteria_scores', [])
                    item_remarks = item.get('remarks', '')

                    submit_panelist_grade(
                        schedule,
                        team_grade,
                        item_criteria_scores,
                        panelist=panelist,
                        expected_context=request.data.get('evaluation_context'),
                        remarks=item_remarks,
                        student=student,
                        concept_key=item.get('concept_key', ''),
                        section_scores=item.get('section_scores', []),
                    )

            from .panelist_evaluation import retire_submitted_draft
            retire_submitted_draft(schedule, panelist=panelist)
            team_grade.refresh_from_db()
            return Response({
                'success': True,
                'message': 'Grades submitted successfully',
                'evaluation': owner_evaluation_state(schedule, panelist=panelist),
                'team_grade_id': team_grade.id,
                'panel_score': float(team_grade.panel_score) if team_grade.panel_score is not None else None,
            }, status=status.HTTP_201_CREATED)

        except ValidationError as e:
            errors = e.message_dict if hasattr(e, 'message_dict') else {'detail': e.messages[0] if e.messages else str(e)}
            if isinstance(errors, dict) and 'detail' not in errors and 'error' not in errors:
                first_key = list(errors.keys())[0]
                first_val = errors[first_key]
                first_msg = first_val[0] if isinstance(first_val, list) else first_val
                errors['detail'] = f"{first_key}: {first_msg}"
            return Response(
                errors,
                status=status.HTTP_400_BAD_REQUEST,
            )
        except Exception as e:
            return Response(
                {'detail': f'Failed to submit grades: {str(e)}'},
                status=status.HTTP_500_INTERNAL_SERVER_ERROR
            )


def _team_assignment_payload(schedule, is_posted=False, submissions=None, is_chair=False, team_grade=None, actor=None):
    from .sessions import session_context
    from grading.grades.serializers import TeamGradeSerializer
    from grading.grades.outcome_rules import concept_keys
    from .grading_workspace import payload as grading_workspace_payload
    from .progress import schedule_progress
    team = schedule.team
    progress = schedule_progress(schedule, reconcile_status=False)
    unavailable_reason = grading_unavailable_reason(schedule, team_grade)
    is_capstone = schedule.scope == DefenseSchedule.SCOPE_CAPSTONE
    uses_verdict = team_grade.uses_defense_verdict if team_grade else is_capstone
    verdict_reason = verdict_unavailable_reason(schedule, team_grade) if uses_verdict else ''
    raw_weights = weights_for_schedule(schedule)
    grade_weights = _grade_weights_payload(schedule, raw_weights)
    panel_rubric = _panel_rubric_payload(schedule.rubric, grade_weights)

    verdict = None
    verdict_remarks = ''
    verdict_by_name = ''
    revision_deadline = None
    attempt_count = 1
    grade_id = None
    from grading.grades.models import GradeAttemptHistory
    attempt = team_grade or GradeAttemptHistory.objects.filter(schedule=schedule).select_related('verdict_by').order_by('-pk').first()
    if attempt:
        verdict = ('failed' if attempt.outcome_metadata.get('closure', {}).get('failed') else attempt.verdict or '') if uses_verdict else ''
        verdict_remarks = (attempt.verdict_remarks or '') if uses_verdict else ''
        if uses_verdict and attempt.verdict_by:
            verdict_by_name = (
                f"{attempt.verdict_by.first_name} {attempt.verdict_by.last_name}".strip()
                or attempt.verdict_by.username
            )
        revision_deadline = (
            attempt.revision_deadline.isoformat()
            if uses_verdict and attempt.revision_deadline
            else None
        )
        attempt_count = (team_grade.attempt_count if team_grade else attempt.attempt_number) or 1
        grade_id = team_grade.id if team_grade else attempt.team_grade_id

    from repository.deliverables.services import stage_payload
    stage_info = stage_payload(team, schedule.stage_label)
    raw_defense_materials = [
        item for item in stage_info.get('pre', [])
        if item.get('is_defense_material', False) and item.get('uploaded')
    ]
    defense_materials = []
    from repository.deliverables.models import ConceptRound
    hearing = ConceptRound.objects.filter(schedule=schedule).first()
    required_keys = set(concept_keys(schedule))
    if hearing and hearing.verdict:
        material_groups = [g for g in hearing.documents_snapshot if g.get('is_defense_material')]
        for group in material_groups:
            for file in group['files']:
                name = group.get('document_labels', {}).get(file.get('slot_key'), group.get('label', 'Defense material'))
                defense_materials.append({**file, 'name': name, 'label': name, 'is_defense_material': True})
    else:
        for item in raw_defense_materials:
            sub = item.get('submission') or {}
            files = sub.get('files') or [sub]
            labels = {slot['key']: slot['label'] for slot in item.get('document_slots', [])}
            for file in files:
                name = labels.get(file.get('slot_key'), item.get('label') or 'Defense material')
                defense_materials.append({**item, **file, 'name': name, 'label': name})

    if hearing and hearing.section_round_id and hearing.section_round.selected_key:
        selected_key = hearing.section_round.selected_key
        for material in defense_materials:
            key = str(material.get('slot_key', '')).split(':')[0]
            material['is_selected_concept'] = key == selected_key
            if key == selected_key:
                material['name'] = material['label'] = f'Selected system · {material["name"]}'
        defense_materials.sort(key=lambda material: not material.get('is_selected_concept', False))

    leader_name = ''
    if getattr(team, 'leader', None):
        leader_name = f"{team.leader.first_name} {team.leader.last_name}".strip() or team.leader.username

    adviser_name = ''
    instructor_name = ''
    if schedule.scope == DefenseSchedule.SCOPE_CAPSTONE:
        if getattr(team, 'adviser', None):
            adviser_name = f"{team.adviser.first_name} {team.adviser.last_name}".strip() or team.adviser.username
    else:
        if getattr(team, 'section', None) and getattr(team, 'semester', None):
            try:
                from user_management.models import SectionInstructorAssignment
                from student_teams.team_levels import normalize_year_level
                assignment = SectionInstructorAssignment.objects.filter(
                    semester=team.semester,
                    year_level=normalize_year_level(getattr(team, 'year_level', '') or ''),
                    section=team.section,
                    is_active=True
                ).select_related('faculty').first()
                if assignment and assignment.faculty:
                    instructor_name = f"{assignment.faculty.first_name} {assignment.faculty.last_name}".strip() or assignment.faculty.username
            except Exception:
                pass
        if not instructor_name and getattr(team, 'adviser', None):
            instructor_name = f"{team.adviser.first_name} {team.adviser.last_name}".strip() or team.adviser.username

    return {
        'id': team.id,
        'schedule_id': schedule.id,
        'session_id': str(schedule.session_id),
        **session_context(schedule),
        'semester_id': schedule.semester_id,
        'display_semester': schedule.semester.display_name,
        'defense_stage_id': schedule.defense_stage_id,
        'scope': schedule.scope,
        'is_capstone': schedule.scope == DefenseSchedule.SCOPE_CAPSTONE,
        'event_name': schedule.event_name or '',
        'name': team.name,
        'project_title': schedule.project_title_snapshot or team.project_title or '',
        'leader_name': leader_name,
        'leader_id': getattr(team, 'leader_id', None),
        'adviser_name': adviser_name,
        'instructor_name': instructor_name,
        'section': getattr(team, 'section', '') or '',
        'year_level': getattr(team, 'year_level', '') or '',
        'defense_stage': schedule.stage_label,
        'scheduled_date': schedule.scheduled_date.isoformat(),
        'start_time': schedule.start_time.strftime('%H:%M'),
        'room': schedule.room,
        'grade_weights': grade_weights,
        'panel_rubric': panel_rubric,
        'assessment_policy': schedule.assessment_policy,
        'assessment_concepts': [c for c in hearing.concepts if c['key'] in required_keys]
            if hearing and schedule.assessment_policy.get('per_concept') else [],
        'is_posted': is_posted,
        'is_submitted': is_posted,
        'schedule_status': schedule.status,
        'display_status': progress['display_status'],
        'is_completed': progress['is_completed'],
        'server_date': timezone.localdate().isoformat(),
        'grading_available': not is_posted and not unavailable_reason,
        'grading_unavailable_reason': unavailable_reason,
        'evaluation_context': evaluation_context(schedule, team_grade),
        'draft_context': evaluation_context(schedule, team_grade, include_scope=False),
        'can_issue_verdict': uses_verdict and is_chair and not verdict_reason,
        'verdict_unavailable_reason': verdict_reason if uses_verdict and is_chair else '',
        'submissions': submissions or [],
        'defense_materials': defense_materials,
        'grading_workspace': grading_workspace_payload(schedule, hearing, actor, defense_materials),
        'is_chair': is_chair,
        'verdict': verdict,
        'verdict_remarks': verdict_remarks,
        'verdict_by_name': verdict_by_name,
        'revision_deadline': revision_deadline,
        'redefense_verification_required': team_grade.redefense_verification_required if team_grade else False,
        'grade_record': TeamGradeSerializer(team_grade, context={'actor': actor}).data if team_grade and team_grade.schedule_id == schedule.pk else None,
        'attempt_count': attempt_count,
        'grade_id': grade_id,
        'members': [
            {
                'id': m.student_id,
                'name': f'{m.student.first_name} {m.student.last_name}'.strip() or m.student.username,
                'username': m.student.username,
                'is_leader': m.student_id == getattr(team, 'leader_id', None),
            }
            for m in team.memberships.all()
        ],
    }


class GuestPanelistResultsView(APIView):
    """Completed panel grades for a guest panelist (Results tab)."""

    authentication_classes = [GuestJWTAuthentication]
    permission_classes = [IsGuestPanelist]

    def get(self, request):
        principal = request.user
        submissions = PanelistGradeSubmission.objects.filter(guest_code_id=str(principal.guest_code_id), schedule_id__in=principal.schedule_ids)
        grade_ids = (
            submissions
            .values_list('team_grade_id', flat=True)
            .distinct()
        )
        team_grades = (
            TeamGrade.objects.filter(
                id__in=grade_ids,
                schedule_id__in=principal.schedule_ids,
            )
            .select_related('team', 'team__leader', 'schedule')
            .prefetch_related(
                'breakdowns',
                'student_grades',
                'student_grades__student',
                'team__memberships',
                'team__memberships__student',
            )
        )

        results = []
        for grade in team_grades:
            snapshot = submissions.filter(team_grade=grade).first()
            panelist_key = guest_panelist_remark_key(snapshot.guest_name, snapshot.guest_code)
            item = panelist_result_payload(grade, panelist_key)
            if item:
                results.append(item)

        previous = submissions.filter(is_void=False).exclude(schedule_id=F('team_grade__schedule_id')).select_related(
            'schedule__team', 'schedule__semester__school_year', 'schedule__defense_stage', 'student',
        ).prefetch_related('criterion_scores', 'section_scores')
        results.extend(previous_panel_attempt_results(previous))
        return Response({'results': results})


class GuestPanelistAssignmentsView(APIView):
    """Only the confirmed defenses assigned to this invitation."""

    authentication_classes = [GuestJWTAuthentication]
    permission_classes = [IsGuestPanelist]

    def get(self, request):
        principal = request.user
        schedules = (
            schedule_queryset()
            .filter(
                pk__in=principal.schedule_ids,
                status__in=PANELIST_ASSIGNMENT_STATUSES,
            )
            .select_related('rubric__semester', 'semester', 'defense_stage', 'team')
            .prefetch_related('team__memberships__student', 'rubric__criteria')
            .order_by('scheduled_date', 'start_time', 'pk')
        )
        teams = [self.assignment_payload(schedule, principal) for schedule in schedules]
        from defense.redemo.planning import assigned_teams
        teams.extend(assigned_teams(principal))
        return Response({'teams': teams, 'rubrics': [t['panel_rubric'] for t in teams if t.get('panel_rubric')], 'schedules_count': len(teams)})

    def assignment_payload(self, schedule, principal):
        subs = list(
            PanelistGradeSubmission.objects.filter(
                schedule=schedule,
                guest_code_id=principal.guest_code_id,
                is_void=False,
            ).prefetch_related('criterion_scores', 'section_scores')
        )
        from .panelist_evaluation import evaluation_complete
        is_posted = evaluation_complete(schedule, subs)
        team_grade = schedule.grade_records.select_related('verdict_by').first()

        submissions_data = []
        for sub in subs:
            submissions_data.append({
                'student_id': sub.student_id,
                    'concept_key': sub.concept_key,
                'remarks': sub.remarks or '',
                'section_scores': section_payload(sub),
                    'criteria_scores': [
                    {
                        'criterion_id': cs.criterion_id,
                        'score': float(cs.score),
                        'max_score': float(cs.max_score_snapshot),
                    }
                    for cs in sub.criterion_scores.all()
                ],
            })

        team_payload = _team_assignment_payload(
            schedule,
            is_posted=is_posted,
            submissions=submissions_data,
            team_grade=team_grade,
            actor=principal,
        )
        draft = PanelistEvaluationDraft.objects.filter(
            schedule=schedule, guest_code_id=principal.guest_code_id,
        ).first()
        team_payload['draft'] = None if is_posted else draft_payload(
            draft, team_payload['draft_context'],
        )
        return team_payload


class GuestPanelistGradeSubmissionView(APIView):
    """Submit panel grades for the guest's assigned defense schedule."""

    authentication_classes = [GuestJWTAuthentication]
    permission_classes = [IsGuestPanelist]

    def post(self, request):
        principal = request.user
        team_id = request.data.get('team_id')
        schedule_id = request.data.get('schedule_id')

        submissions_payload = request.data.get('submissions')
        if not submissions_payload:
            criteria_scores = request.data.get('criteria_scores', [])
            remarks = request.data.get('remarks', '')
            if not criteria_scores:
                return Response(
                    {'detail': 'team_id and criteria_scores or submissions are required.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            submissions_payload = [{
                'student_id': None,
                'criteria_scores': criteria_scores,
                'remarks': remarks,
            }]

        if not team_id:
            return Response(
                {'detail': 'team_id is required.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if not isinstance(submissions_payload, list) or not submissions_payload:
            return Response(
                {'detail': 'submissions must be a non-empty list.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        schedule_id = schedule_id or (principal.schedule_ids[0] if len(principal.schedule_ids) == 1 else None)
        if str(schedule_id) not in {str(i) for i in principal.schedule_ids}:
            return Response(
                {'detail': 'You are not assigned to grade this schedule.'},
                status=status.HTTP_403_FORBIDDEN,
            )

        try:
            team_id = int(team_id)
        except (ValueError, TypeError):
            return Response({'detail': 'team_id must be a valid ID.'}, status=400)

        try:
            schedule = (
                schedule_queryset()
                .filter(
                    pk=schedule_id,
                    team_id=team_id,
                    status=DefenseSchedule.STATUS_SCHEDULED,
                )
                .first()
            )
            if schedule is None:
                return Response(
                    {'detail': 'You are not assigned to grade this team.'},
                    status=status.HTTP_403_FORBIDDEN,
                )
            team = schedule.team

            reason = grading_unavailable_reason(schedule)
            if reason:
                return Response({'detail': reason}, status=400)
            if request.data.get('evaluation_context') and request.data['evaluation_context'] != evaluation_context(schedule, schedule.grade_records.first()):
                return Response({'detail': 'This evaluation has changed. Refresh the assignment before submitting.'}, status=400)
            require_section_client(schedule, request.data, guest_code_id=str(principal.guest_code_id))
            submissions_payload = validate_evaluation_submissions(schedule, submissions_payload)

            from .panelist_evaluation import owner_evaluation_complete, existing_submission_matches
            if owner_evaluation_complete(schedule, guest_code_id=principal.guest_code_id):
                return Response({'detail': 'Your grades have already been submitted and locked.'}, status=400)

            if not team.semester:
                return Response(
                    {'detail': 'This team has no semester assigned.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            semester = team.semester

            team_grade = GradeContextService.get_for_guest_panel_submission(schedule, guest=principal)

            if team_grade.status in TeamGrade.LOCKED_STATUSES:
                return Response(
                    {'detail': 'Grades for this team have already been finalized and cannot be changed.'},
                    status=status.HTTP_400_BAD_REQUEST,
                )

            try:
                require_grade_editable(team_grade)
            except ValidationError as e:
                return Response(
                    {'detail': e.message if hasattr(e, 'message') else str(e)},
                    status=status.HTTP_400_BAD_REQUEST,
                )

            target_type = 'team'
            if schedule and schedule.rubric:
                target_type = schedule.rubric.target_type

            is_individual = (target_type == 'individual')
            is_both = (target_type == 'both')

            memberships = list(team.memberships.select_related('student').all())
            team_student_ids = {m.student_id for m in memberships}

            from django.db import transaction
            with transaction.atomic():
                StudentTeam.objects.select_for_update().get(pk=team.pk)
                schedule = DefenseSchedule.objects.select_for_update().get(pk=schedule.pk)
                submissions_payload = validate_evaluation_submissions(schedule, submissions_payload)
                require_draft_version(schedule, request.data, guest_code_id=str(principal.guest_code_id))
                for item in submissions_payload:
                    if existing_submission_matches(schedule, item, guest_code_id=principal.guest_code_id):
                        continue
                    student_id = item.get('student_id')
                    student = None
                    if is_individual:
                        if student_id in (None, ''):
                            return Response(
                                {'detail': 'student_id is required for individual rubric grading.'},
                                status=status.HTTP_400_BAD_REQUEST,
                            )
                        try:
                            student_id_int = int(student_id)
                        except (TypeError, ValueError):
                            return Response(
                                {'detail': 'student_id must be an integer.'},
                                status=status.HTTP_400_BAD_REQUEST,
                            )
                        if student_id_int not in team_student_ids:
                            return Response(
                                {'detail': f'Student with ID {student_id} is not a member of this team.'},
                                status=status.HTTP_400_BAD_REQUEST,
                            )
                        student = next(m.student for m in memberships if m.student_id == student_id_int)
                    elif is_both:
                        if student_id not in (None, ''):
                            try:
                                student_id_int = int(student_id)
                            except (TypeError, ValueError):
                                return Response(
                                    {'detail': 'student_id must be an integer.'},
                                    status=status.HTTP_400_BAD_REQUEST,
                                )
                            if student_id_int not in team_student_ids:
                                return Response(
                                    {'detail': f'Student with ID {student_id} is not a member of this team.'},
                                    status=status.HTTP_400_BAD_REQUEST,
                                )
                            student = next(m.student for m in memberships if m.student_id == student_id_int)

                    item_criteria_scores = item.get('criteria_scores', [])
                    item_remarks = item.get('remarks', '')

                    submit_panelist_grade(
                        schedule,
                        team_grade,
                        item_criteria_scores,
                        guest=principal,
                        expected_context=request.data.get('evaluation_context'),
                        remarks=item_remarks,
                        student=student,
                        concept_key=item.get('concept_key', ''),
                        section_scores=item.get('section_scores', []),
                    )

            from .panelist_evaluation import retire_submitted_draft
            retire_submitted_draft(schedule, guest_code_id=principal.guest_code_id)
            team_grade.refresh_from_db()
            return Response({
                'success': True,
                'message': 'Grades submitted successfully',
                'evaluation': owner_evaluation_state(schedule, guest_code_id=str(principal.guest_code_id)),
                'team_grade_id': team_grade.id,
                'panel_score': float(team_grade.panel_score) if team_grade.panel_score is not None else None,
            }, status=status.HTTP_201_CREATED)

        except ValidationError as e:
            return Response(
                e.message_dict if hasattr(e, 'message_dict') else {'detail': e.messages},
                status=status.HTTP_400_BAD_REQUEST,
            )
        except Exception as e:
            return Response(
                {'detail': f'Failed to submit grades: {str(e)}'},
                status=status.HTTP_500_INTERNAL_SERVER_ERROR,
            )


class PanelistEvaluationDraftView(APIView):
    permission_classes = [IsAuthenticated, IsPanelist]

    def get(self, request):
        try:
            schedule_id = int(request.query_params.get('schedule_id'))
        except (ValueError, TypeError):
            return Response({'detail': 'A valid schedule_id is required.'}, status=400)
        schedule = get_object_or_404(
            schedule_queryset().filter(panel_assignments__panelist=request.user),
            pk=schedule_id,
        )
        return Response(owner_evaluation_state(schedule, panelist=request.user))

    def post(self, request):
        try:
            schedule_id = int(request.data.get('schedule_id'))
        except (ValueError, TypeError):
            return Response({'detail': 'A valid schedule_id is required.'}, status=400)
        schedule = get_object_or_404(
            schedule_queryset().filter(panel_assignments__panelist=request.user),
            pk=schedule_id,
        )
        try:
            draft = save_evaluation_draft(schedule, request.data, panelist=request.user)
        except EvaluationDraftConflict as exc:
            return Response({'detail': ' '.join(exc.messages), 'draft': exc.draft}, status=409)
        except ValidationError as exc:
            return Response({'detail': ' '.join(exc.messages)}, status=400)
        return Response({'draft': draft})


class GuestPanelistEvaluationDraftView(APIView):
    authentication_classes = [GuestJWTAuthentication]
    permission_classes = [IsGuestPanelist]

    def get(self, request):
        principal = request.user
        schedule_id = request.query_params.get('schedule_id')
        if str(schedule_id) not in {str(i) for i in principal.schedule_ids}:
            return Response({'detail': 'You are not assigned to this defense.'}, status=403)
        schedule = get_object_or_404(schedule_queryset(), pk=schedule_id)
        return Response(owner_evaluation_state(schedule, guest_code_id=str(principal.guest_code_id)))

    def post(self, request):
        principal = request.user
        schedule_id = request.data.get('schedule_id')
        if str(schedule_id) not in {str(i) for i in principal.schedule_ids}:
            return Response({'detail': 'You are not assigned to this defense.'}, status=403)
        schedule = get_object_or_404(schedule_queryset(), pk=schedule_id, status=DefenseSchedule.STATUS_SCHEDULED)
        try:
            draft = save_evaluation_draft(schedule, request.data, guest=principal)
        except EvaluationDraftConflict as exc:
            return Response({'detail': ' '.join(exc.messages), 'draft': exc.draft}, status=409)
        except ValidationError as exc:
            return Response({'detail': ' '.join(exc.messages)}, status=400)
        return Response({'draft': draft})


class DefenseScheduleVerdictView(APIView):
    """
    API endpoint for the panel chair or an administrator to issue the official defense verdict.
    """
    permission_classes = [IsAuthenticated]

    def patch(self, request, schedule_id):
        schedule = get_object_or_404(DefenseSchedule, id=schedule_id)

        from authentication_access_control.scopes import is_admin_user
        is_admin = is_admin_user(request.user)
        is_chair = schedule.panel_assignments.filter(
            panelist=request.user,
            is_chair=True,
        ).exists()

        if not (is_admin or is_chair):
            return Response(
                {'detail': 'Only the panel chair or an administrator can issue defense verdicts.'},
                status=status.HTTP_403_FORBIDDEN,
            )

        verdict = request.data.get('verdict')
        valid_verdicts = [v[0] for v in TeamGrade.VERDICT_CHOICES]
        if not verdict or verdict not in valid_verdicts:
            return Response(
                {
                    'detail': f'Invalid verdict "{verdict}". Must be one of: {", ".join(valid_verdicts)}.',
                    'valid_verdicts': valid_verdicts,
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        from grading.grades.services import GradeContextService, _apply_team_result_from_grade
        from grading.grades.serializers import TeamGradeSerializer

        team_grade = schedule.grade_records.first()
        if not team_grade:
            team_grade, _created, _changed = GradeContextService.get_or_create_for_schedule(schedule)

        reason = verdict_unavailable_reason(schedule, team_grade)
        if reason:
            return Response(
                {'detail': reason},
                status=status.HTTP_400_BAD_REQUEST,
            )

        verdict_remarks = (request.data.get('verdict_remarks') or '').strip()
        revision_deadline = request.data.get('revision_deadline')
        parsed_deadline = None
        if revision_deadline:
            from django.utils.dateparse import parse_date
            parsed_deadline = parse_date(str(revision_deadline).strip())
            if not parsed_deadline:
                return Response(
                    {'detail': 'Invalid revision_deadline format (YYYY-MM-DD expected).'},
                    status=status.HTTP_400_BAD_REQUEST,
                )

        from grading.grades.defense_workflow import record_verdict
        try:
            team_grade = record_verdict(team_grade, actor=request.user, verdict=verdict,
                remarks=verdict_remarks, deadline=parsed_deadline,
                verification_required=drf_serializers.BooleanField().run_validation(request.data.get('redefense_verification_required', False)),
                concept_decisions=request.data.get('concept_decisions'),
                replacement_concepts_required=drf_serializers.BooleanField().run_validation(request.data.get('replacement_concepts_required', False)))
        except ValidationError as exc:
            return Response({'detail': ' '.join(exc.messages)}, status=status.HTTP_400_BAD_REQUEST)
        except PermissionError as exc:
            return Response({'detail': str(exc)}, status=status.HTTP_403_FORBIDDEN)


        return Response({
            'success': True,
            'message': f'Defense verdict "{verdict}" recorded successfully.',
            'team_grade': TeamGradeSerializer(team_grade).data,
        }, status=status.HTTP_200_OK)
