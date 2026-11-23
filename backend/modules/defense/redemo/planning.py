"""Re-demo projections for the shared scheduler and panel assignments."""
from datetime import datetime, timedelta

from django.core.exceptions import ValidationError

from . import services


def session_id(appointment):
    return f'redemo:{appointment.source.schedule.defense_stage_id}:{appointment.scheduled_date}:{appointment.room}'


def source_for_grade(grade):
    if not grade or not grade.schedule_id or grade.verdict != 'approved_with_revisions':
        return None
    from grading.grades.outcome_models import DefenseOutcome
    source = DefenseOutcome.objects.filter(schedule_id=grade.schedule_id,
        grade_id=grade.pk, verdict='approved_with_revisions').select_related(
        'schedule__team', 'schedule__semester', 'grade').prefetch_related(
        're_demos', 'schedule__panel_assignments').first()
    if not source or not source.demo_requirements:
        return None
    try:
        services._current(source)
    except ValidationError:
        return None
    return source if services.outstanding(source) else None


def source_roster(source):
    # Scheduling always starts from the current project/intake's continuing
    # adviser roster. Historical hearing replacements are fallback evidence only.
    from defense.scheduler.capstone_planning import current_assignment, roster_payload
    assignment = current_assignment(source.schedule.team)
    if assignment is not None:
        return roster_payload(assignment)
    from user_management.models import GuestPanelistCode
    from django.db.models import Q
    panel = list(source.schedule.panel_assignments.all())
    return {'chair_panelist_id': next((p.panelist_id for p in panel if p.is_chair), None),
        'panelist_ids': [p.panelist_id for p in panel],
        'external_evaluator_ids': sorted(set(GuestPanelistCode.objects.filter(
            Q(schedules=source.schedule) | Q(defense_schedule=source.schedule),
            is_active=True).exclude(evaluator_id=None).values_list('evaluator_id', flat=True))),
        'documenter_id': source.schedule.documenter_id}


def ready_team_ids(teams, stages):
    """Count current, unbooked demonstrations using the booking eligibility rules."""
    from django.db.models import F
    from grading.grades.models import TeamGrade

    grades = TeamGrade.objects.filter(team__in=teams, scope='capstone',
        semester_id=F('team__semester_id'), project_version=F('team__project_version'),
        defense_stage__in=stages, verdict='approved_with_revisions',
        schedule__official_outcome__isnull=False).exclude(
        schedule__official_outcome__demo_requirements=[])
    ready = set()
    for grade in grades:
        source = source_for_grade(grade)
        if source and services.team_progress(source)['can_schedule']:
            ready.add(grade.team_id)
    return ready


def assigned_teams(actor):
    """Use typed activity IDs so a verification can never enter grading routes."""
    query = services.visible(actor).exclude(status='cancelled')
    if not getattr(actor, 'is_guest_panelist', False):
        query = query.filter(panelists=actor)
    rows = []
    for appointment in query.select_related('source__schedule__team__adviser').prefetch_related(
            'source__schedule__team__memberships__student'):
        item = services.serialize(appointment, actor, include_panel_review=True)
        schedule, team = appointment.source.schedule, appointment.source.schedule.team
        end = datetime.combine(appointment.scheduled_date, appointment.start_time) + timedelta(minutes=appointment.slot_duration)
        rows.append({'id': team.pk, 'schedule_id': item['activity_id'],
            'activity_id': item['activity_id'], 'activity_type': 're_demo',
            'source_schedule_id': schedule.pk, 're_demo_id': appointment.pk,
            're_demo': item, 'session_id': session_id(appointment),
            'session_label': 'Re-demo', 'session_start_time': appointment.start_time.isoformat(),
            'session_end_time': end.time().isoformat(), 'semester_id': schedule.semester_id,
            'display_semester': schedule.semester.display_name, 'defense_stage_id': schedule.defense_stage_id,
            'scope': schedule.scope, 'is_capstone': True, 'name': team.name,
            'project_title': schedule.project_title_snapshot or team.project_title or '',
            'adviser_name': (team.adviser.get_full_name() or team.adviser.username) if team.adviser_id else '',
            'section': team.section or '', 'year_level': team.year_level or '',
            'defense_stage': schedule.stage_label, 'scheduled_date': item['scheduled_date'],
            'start_time': item['start_time'], 'room': item['room'],
            'schedule_status': appointment.status, 'is_completed': appointment.status == 'done',
            'display_status': 'completed' if appointment.status == 'done' else 're_demo_scheduled',
            'grading_available': False, 'can_issue_verdict': False,
            'is_chair': actor.pk == appointment.chair_id and not getattr(actor, 'is_guest_panelist', False),
            'members': [{'id': m.student_id, 'name': m.student.get_full_name() or m.student.username,
                'is_leader': m.student_id == team.leader_id} for m in team.memberships.all()]})
    bounds = {}
    for row in rows:
        start, end = bounds.get(row['session_id'], (row['start_time'], row['session_end_time']))
        bounds[row['session_id']] = (min(start, row['start_time']), max(end, row['session_end_time']))
    for row in rows:
        row['session_start_time'], row['session_end_time'] = bounds[row['session_id']]
    return rows


def board_rows(request, base):
    """Project verification bookings into the ordinary, authorized session list."""
    params = request.query_params
    query = services.visible(request.user).filter(source__schedule_id__in=base.values('pk'))
    for key, field in [('scope', 'source__schedule__scope'), ('stage', 'source__schedule__defense_stage__label'),
            ('section', 'source__schedule__team__section'), ('schedule_id', 'source__schedule_id')]:
        if params.get(key):
            query = query.filter(**{field: params[key]})
    adviser = params.get('adviser', '')
    if adviser.isdigit():
        query = query.filter(source__schedule__team__adviser_id=int(adviser))
    rows = []
    for appointment in query.select_related('source__schedule__team__adviser'):
        schedule, team = appointment.source.schedule, appointment.source.schedule.team
        item = services.serialize(appointment, request.user)
        display = ('cancelled' if appointment.status == 'cancelled' else 'completed'
            if appointment.status == 'done' else appointment.operation_state
            if appointment.operation_state != 'normal' else 're_demo_scheduled')
        expected = {'done': 'completed', 'ongoing': 'evaluating'}.get(params.get('status'), params.get('status'))
        if expected and display != expected:
            continue
        search = params.get('search', '').casefold().strip()
        if search and search not in ' '.join([team.name, schedule.project_title_snapshot or team.project_title or '',
                appointment.room, schedule.stage_label, 're-demo',
                team.adviser.get_full_name() if team.adviser_id else '',
                *[p.get_full_name() or p.username for p in appointment.panelists.all()]]).casefold():
            continue
        if adviser and not adviser.isdigit() and (not team.adviser_id or
                adviser.casefold() not in f'{team.adviser.get_full_name()} {team.adviser.username}'.casefold()):
            continue
        from authentication_access_control.scopes import manageable_schedules_for
        can_manage = manageable_schedules_for(request.user).filter(pk=schedule.pk).exists()
        panels = [{'panelist_id': p.pk, 'id': p.pk, 'name': p.get_full_name() or p.username,
            'is_chair': p.pk == appointment.chair_id, 'panelist': p.pk} for p in appointment.panelists.all()]
        from user_management.models import ExternalEvaluator
        from user_management.external_evaluators import evaluator_payload
        external = [evaluator_payload(e) for e in ExternalEvaluator.objects.filter(pk__in=appointment.external_ids)]
        rows.append({**item, 'id': item['activity_id'], 'session_id': session_id(appointment),
            'session_label': 'Re-demo', 'scope': schedule.scope,
            'project_title': schedule.project_title_snapshot or team.project_title or '',
            'team_level': team.level, 'year_level': team.year_level, 'section': team.section,
            'adviser_id': team.adviser_id,
            'adviser_name': (team.adviser.get_full_name() or team.adviser.username) if team.adviser_id else '',
            'defense_stage_id': schedule.defense_stage_id, 'defense_stage_label': schedule.stage_label,
            'event_name': '', 'display_status': display, 'grade_id': None, 'grade_status': '',
            'panelists': panels, 'panelist_ids': [p['panelist_id'] for p in panels],
            'chair_panelist_id': appointment.chair_id, 'external_evaluator_ids': appointment.external_ids,
            'external_evaluators': external, 'documenter': appointment.documenter_id,
            'documenter_id': appointment.documenter_id,
            'documenter_name': item['documenter_name'], 'minutes_required': item['uses_minutes'],
            'minutes_status': item['minutes_status'],
            'assessment': {'activity_type': 're_demo', 'requirements': appointment.requirements},
            'can_manage': can_manage,
            'can_edit': appointment.status == 'scheduled' and item['minutes_status'] in (None, 'draft'),
            'can_reschedule': appointment.status == 'scheduled' and item['minutes_status'] in (None, 'draft'),
            'can_delete': False})
    return rows
