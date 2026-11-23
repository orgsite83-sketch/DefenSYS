from django.db.models import Q, Case, When, F, CharField
from django.shortcuts import get_object_or_404
from rest_framework import status
from rest_framework.permissions import BasePermission, IsAuthenticated
from rest_framework.response import Response
from defensys_backend.read_projection import ReadAPIView as APIView

from academic_period_management.serializers import SemesterSerializer
from defense.scheduler.models import DefenseSchedule
from defense.scheduler.progress import DISPLAY_STATUSES
from defense.scheduler.serializers import (
    DefenseScheduleSerializer,
    DefenseScheduleStatusSerializer,
    active_semester,
    schedule_queryset,
)
from authentication_access_control.scopes import (
    manageable_schedules_for, section_instructor_section_filters,
)
from authentication_access_control.workspaces import workspace_schedules_for
from user_management.permissions import CanManageModule


def board_queryset_for_user(user, *, workspace=''):
    # Faculty records retain independent assignment access. The operations
    # workspace must use cohort management authority instead of that union.
    return schedule_queryset(workspace_schedules_for(user, workspace))


def operations_status(status, workspace):
    # An assessed defense records the requirement; its re-demo booking has its own row.
    return 're_demo_required' if workspace == 'operations' and status == 're_demo_scheduled' else status


def display_status_for(schedule, actor=None, *, workspace=''):
    from defense.scheduler.progress import schedule_progress
    from grading.grades.student_visibility import student_assessment_payload
    status = student_assessment_payload(schedule_progress(schedule, reconcile_status=False),
        actor, schedule=schedule)['display_status']
    return operations_status(status, workspace)


def counts_payload(base_queryset, current_queryset=None, *, actor=None, workspace=''):
    current = current_queryset if current_queryset is not None else base_queryset
    from collections import Counter
    counts = Counter(display_status_for(s, actor, workspace=workspace) for s in current)
    return {'all': base_queryset.count(), 'filtered': len(current),
            **{key: counts[key] for key in DISPLAY_STATUSES},
            **({'awaiting_release': counts['awaiting_release']} if counts['awaiting_release'] else {}),
            'ongoing': counts['evaluating'], 'done': counts['completed']}


def stage_options(queryset):
    return sorted(
        set(
            queryset.order_by()
            .annotate(
                computed_stage_label=Case(
                    When(scope=DefenseSchedule.SCOPE_PIT, then=F('event_name')),
                    default=F('defense_stage__label'),
                    output_field=CharField(),
                )
            )
            .exclude(computed_stage_label__in=[None, ''])
            .values_list('computed_stage_label', flat=True)
            .distinct()
        )
    )


def adviser_options(queryset):
    from django.db.models import Count
    adviser_data = (
        queryset.filter(team__adviser__isnull=False)
        .values(
            'team__adviser__id',
            'team__adviser__first_name',
            'team__adviser__last_name',
            'team__adviser__username',
        )
        .annotate(total_schedules=Count('id'))
        .order_by('team__adviser__first_name', 'team__adviser__last_name')
    )
    result = []
    for item in adviser_data:
        first = item['team__adviser__first_name'] or ''
        last = item['team__adviser__last_name'] or ''
        name = f"{first} {last}".strip() or item['team__adviser__username']
        result.append({
            'id': item['team__adviser__id'],
            'name': name,
            'count': item['total_schedules'],
        })
    return result


def section_options(queryset):
    from django.db.models import Count
    section_data = (
        queryset.filter(team__section__isnull=False)
        .exclude(team__section='')
        .values('team__section')
        .annotate(total_schedules=Count('id'))
        .order_by('team__section')
    )
    return [
        {
            'name': item['team__section'],
            'count': item['total_schedules'],
        }
        for item in section_data
    ]


def filter_board_queryset(request, queryset):
    # A faculty account may have several duties. A workspace's team calendar
    # must not inherit unrelated panel, documenter, or PIT-lead assignments.
    workspace = request.query_params.get('workspace', '').strip()
    if 'schedule_id' in request.query_params:
        from rest_framework import serializers
        schedule_id = serializers.IntegerField(min_value=1).run_validation(request.query_params['schedule_id'])
        queryset = queryset.filter(pk=schedule_id)
    if workspace == 'adviser':
        queryset = queryset.filter(scope='capstone', team__adviser=request.user, semester__is_active=True)
    elif workspace == 'instructor':
        from student_teams.models import StudentTeam
        assigned = StudentTeam.objects.filter(section_instructor_section_filters(request.user))
        queryset = queryset.filter(scope='pit', team__in=assigned, semester__is_active=True)
    search = request.query_params.get('search', '').strip()
    stage = request.query_params.get('stage', '').strip()
    status_filter = request.query_params.get('status', '').strip()
    scope = request.query_params.get('scope', '').strip()
    adviser = request.query_params.get('adviser', '').strip()
    section = request.query_params.get('section', '').strip()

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
            | Q(team__adviser__first_name__icontains=search)
            | Q(team__adviser__last_name__icontains=search)
            | Q(team__section__icontains=search)
        ).distinct()
    if stage:
        queryset = queryset.filter(Q(defense_stage__label=stage) | Q(event_name=stage))
    if adviser:
        if adviser.isdigit():
            queryset = queryset.filter(team__adviser_id=int(adviser))
        else:
            queryset = queryset.filter(
                Q(team__adviser__first_name__icontains=adviser)
                | Q(team__adviser__last_name__icontains=adviser)
                | Q(team__adviser__username__icontains=adviser)
            )
    if section:
        queryset = queryset.filter(team__section__iexact=section)
    if status_filter:
        expected = {'ongoing': 'evaluating', 'done': 'completed'}.get(status_filter, status_filter)
        ids = [s.pk for s in queryset if display_status_for(s, request.user, workspace=workspace) == expected]
        queryset = queryset.filter(pk__in=ids)
    if scope:
        queryset = queryset.filter(scope=scope)
    return queryset


def schedule_change_payload(log):
    from defense.scheduler.operations import change_details
    details = log.new_values.get('change_details') or change_details(log.old_values, log.new_values)
    return {'id': log.pk, 'created_at': log.created_at.isoformat(),
            'actor': (log.actor.get_full_name() or log.actor.username) if log.actor else 'Former administrator',
            'reason': log.reason, 'changes': details,
            'summary': ', '.join(d['label'] for d in details) + ' updated'}


def latest_schedule_changes(queryset):
    from authentication_access_control.models import SystemAuditLog
    from django.db.models import OuterRef, Subquery
    from django.db.models.functions import Cast
    from django.conf import settings
    queryset = queryset.annotate(_audit_key=Cast('pk', CharField()))
    latest = SystemAuditLog.objects.filter(target_type='DefenseSchedule', target_id=OuterRef('_audit_key'),
        action__in=['schedule.operational_change', 'schedule.material_deadline_extended', 'schedule.late_upload_opened']).order_by('-created_at', '-pk')
    if settings.DEBUG:
        from datetime import datetime, timezone
        from django.db.models import DateTimeField, Value
        from django.db.models.functions import Coalesce
        from defense.scheduler.services import DEMO_PANELIST_SETUP_ACTION
        # Demo setup establishes a presentation baseline. Preserve full history
        # and keep showing any real operational changes made after that baseline.
        baseline = SystemAuditLog.objects.filter(target_type='DefenseSchedule',
            target_id=OuterRef('_audit_key'), action=DEMO_PANELIST_SETUP_ACTION,
        ).order_by('-created_at', '-pk').values('created_at')[:1]
        queryset = queryset.annotate(_demo_baseline=Coalesce(Subquery(baseline),
            Value(datetime(1970, 1, 1, tzinfo=timezone.utc)), output_field=DateTimeField()))
        latest = latest.filter(created_at__gt=OuterRef('_demo_baseline'))
    ids = queryset.annotate(_latest_audit=Subquery(latest.values('pk')[:1])).values_list('_latest_audit', flat=True)
    return {log.target_id: schedule_change_payload(log) for log in SystemAuditLog.objects.filter(pk__in=ids).select_related('actor')}


def board_payload(request, queryset=None, *, workspace=None):
    workspace = request.query_params.get('workspace', '').strip() if workspace is None else workspace
    base = board_queryset_for_user(request.user, workspace=workspace)
    current = queryset if queryset is not None else base
    # Assessment fields reuse the same fully loaded grade rows for this request.
    current = current.select_related('documenter', 'minutes')
    manageable_ids = set(manageable_schedules_for(request.user).filter(
        pk__in=current.values('pk'),
    ).values_list('pk', flat=True)) if workspace in ('', 'operations', 'pit_lead') else set()
    schedules = DefenseScheduleSerializer(current, many=True, context={
        'request': request,
        'latest_changes': latest_schedule_changes(current.filter(pk__in=manageable_ids)),
    }).data
    for row in schedules:
        row['can_manage'] = row['id'] in manageable_ids
        row['display_status'] = operations_status(row['display_status'], workspace)
    semester = active_semester()
    # Summary totals and picker options share the selected program, while
    # legacy `all` retains its authorized-workspace meaning for other callers.
    scope = request.query_params.get('scope', '').strip()
    scoped = base.filter(scope=scope) if scope in ('capstone', 'pit') else base
    counts = counts_payload(base, current, actor=request.user, workspace=workspace)
    counts['scope_total'] = scoped.count() if scope else counts['all']
    from defense.redemo.planning import board_rows
    demo_rows = board_rows(request, base)
    schedules = list(schedules) + demo_rows
    from defense.redemo.services import visible as visible_re_demos
    authorized_demos = visible_re_demos(request.user).filter(source__schedule_id__in=base.values('pk'))
    counts['all'] += authorized_demos.count()
    counts['filtered'] += len(demo_rows)
    counts['scope_total'] += (authorized_demos.filter(source__schedule__scope=scope).count()
        if scope in ('capstone', 'pit') else authorized_demos.count())
    for row in demo_rows:
        key = row['display_status']
        counts[key] = counts.get(key, 0) + 1
        if key == 'completed':
            counts['done'] += 1
    return {
        'schedules': schedules,
        'counts': counts,
        'stage_options': stage_options(scoped),
        'advisers': adviser_options(scoped),
        'sections': section_options(scoped),
        'statuses': DISPLAY_STATUSES,
        'scopes': [
            {'value': key, 'label': label}
            for key, label in DefenseSchedule.SCOPE_CHOICES
        ],
        'active_semester': SemesterSerializer(semester).data if semester else None,
    }


class DefenseBoardListView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        workspace = request.query_params.get('workspace', '').strip()
        queryset = filter_board_queryset(request, board_queryset_for_user(request.user, workspace=workspace))
        return Response(board_payload(request, queryset))


class DefenseBoardOperationsView(APIView):
    permission_classes = [CanManageModule]

    def get(self, request):
        from defense.scheduler.serializers import schedule_options_payload
        from defense.scheduler.operations import deletion_preview
        if request.query_params.get('history_for'):
            from rest_framework import serializers
            schedule_id = serializers.IntegerField(min_value=1).run_validation(request.query_params['history_for'])
            managed = board_queryset_for_user(request.user, workspace='operations')
            schedule = get_object_or_404(managed, pk=schedule_id)
            from authentication_access_control.models import SystemAuditLog
            schedules = managed.filter(session_id=schedule.session_id, semester_id=schedule.semester_id,
                scope=schedule.scope, defense_stage_id=schedule.defense_stage_id,
                event_name__iexact=schedule.event_name) if request.query_params.get('session') == '1' else managed.filter(pk=schedule.pk)
            names = {str(s.pk): s.team.name for s in schedules}
            logs = SystemAuditLog.objects.filter(target_type='DefenseSchedule', target_id__in=names,
                action__in=['schedule.operational_change', 'schedule.material_deadline_extended', 'schedule.late_upload_opened']).select_related('actor')[:100]
            return Response({'history': [{**schedule_change_payload(log), 'schedule_id': int(log.target_id), 'team_name': names[log.target_id]} for log in logs]})
        payload = schedule_options_payload(user=request.user)
        if request.query_params.get('management') == '1':
            semester = active_semester()
            schedules = manageable_schedules_for(request.user).filter(semester=semester) if semester else DefenseSchedule.objects.none()
            if not (request.user.role == 'admin' or request.user.is_superuser):
                schedules = schedules.filter(scope='pit') if request.user.is_pit_lead else DefenseSchedule.objects.none()
            payload.update(deletion_preview(list(schedules.order_by('scheduled_date', 'start_time', 'pk'))))
            payload['active_semester'] = SemesterSerializer(semester).data if semester else None
        return Response(payload)

    def post(self, request):
        from defense.scheduler.operations import OperationSerializer, execute_operation
        serializer = OperationSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        result = execute_operation(request.user, serializer.validated_data, request=request)
        return Response(result)


class DefenseBoardDetailView(APIView):
    permission_classes = [CanManageModule]

    def get_object(self, request, schedule_id):
        return get_object_or_404(manageable_schedules_for(request.user), pk=schedule_id)

    def patch(self, request, schedule_id):
        schedule = self.get_object(request, schedule_id)
        serializer = DefenseScheduleStatusSerializer(
            data=request.data,
            context={'schedule': schedule, 'request': request},
        )
        serializer.is_valid(raise_exception=True)
        schedule = serializer.save()
        schedule = board_queryset_for_user(request.user).get(pk=schedule.pk)
        return Response({
            'schedule': DefenseScheduleSerializer(schedule).data,
            **board_payload(request, workspace='operations'),
        })

    def delete(self, request, schedule_id):
        schedule = self.get_object(request, schedule_id)
        from defense.scheduler.services import delete_schedule
        delete_schedule(schedule, actor=request.user, request=request)
        return Response(board_payload(request, workspace='operations'), status=status.HTTP_200_OK)
