"""Authoritative Capstone continuity and preserved source-term evidence.

Calendar changes trigger review; official assessment evidence supplies outcomes.
Read projections never create rows. All writes are called inside transactions.
"""
from copy import copy
from hashlib import sha256
import json

from django.db import transaction
from django.db.models import Q
from django.utils import timezone
from rest_framework.exceptions import ValidationError
from defensys_backend.read_projection import read_memoize

from academic_period_management.models import Semester
from .models import StudentTeam, TeamStageProgress, TeamTermParticipation


def year_after(label):
    start, end = map(int, label.split('-'))
    return f'{start + 1}-{end + 1}'


def term_key(term):
    return (term.school_year.label, {Semester.FIRST: 1, Semester.SECOND: 2, Semester.SUMMER: 3}[term.label])


def transition_kind(source, target):
    if not source:
        return 'initial'
    if source.pk == target.pk:
        return 'same'
    if source.label == Semester.SECOND and target.label == Semester.FIRST and target.school_year.label == year_after(source.school_year.label):
        return 'continue'
    if source.label == Semester.FIRST and target.label == Semester.SECOND and target.school_year_id == source.school_year_id:
        return 'close_cycle'
    return 'exceptional'


@read_memoize(copy=True)
def configured_requirements(semester=None):
    from defense.stages.context import stages_for_semester
    from repository.deliverables.services import get_deliverable_definitions
    return [{'id': stage.pk, 'label': stage.label, 'order': stage.display_order,
             'presentation_only': False,
             'definitions': get_deliverable_definitions(stage.label, stage=stage),
             'updated_at': stage.updated_at.isoformat()}
            for stage in stages_for_semester(semester).filter(is_active=True)]


USED_GRADE_EVIDENCE = (Q(status='published') | ~Q(verdict='') | Q(schedule__isnull=False)
                       | Q(panel_score__isnull=False))


def lifecycle_prefetches():
    """Prefetches that let requirements_for/used_stage_ids/inherited_stage_ids
    answer from memory for every team in a list, instead of per-team queries."""
    from django.db.models import Prefetch
    from grading.grades.models import TeamGrade
    return (
        Prefetch('term_participations', queryset=TeamTermParticipation.objects.select_related(
            'semester__school_year'), to_attr='_overview_term_participations'),
        Prefetch('stage_progress', queryset=TeamStageProgress.all_objects.exclude(
            status=TeamStageProgress.STATUS_LOCKED).only('id', 'team_id', 'project_version', 'defense_stage_id'),
            to_attr='_overview_stage_progress'),
        Prefetch('grade_records', queryset=TeamGrade.all_objects.filter(USED_GRADE_EVIDENCE).only(
            'id', 'team_id', 'project_version', 'defense_stage_id'), to_attr='_overview_used_grades'),
    )


def used_stage_ids(team):
    """Stages with progress or grade evidence for the team's project version.

    Uses _overview_stage_progress/_overview_used_grades when a list view
    prefetched them, instead of two queries per team.
    """
    progress = getattr(team, '_overview_stage_progress', None)
    grades = getattr(team, '_overview_used_grades', None)
    if progress is not None and grades is not None:
        return ({row.defense_stage_id for row in progress if row.project_version == team.project_version}
                | {row.defense_stage_id for row in grades if row.project_version == team.project_version})
    used = set(TeamStageProgress.all_objects.filter(team=team, project_version=team.project_version)
               .exclude(status=TeamStageProgress.STATUS_LOCKED).values_list('defense_stage_id', flat=True))
    from grading.grades.models import TeamGrade
    used.update(TeamGrade.all_objects.filter(team=team, project_version=team.project_version).filter(
        USED_GRADE_EVIDENCE).values_list('defense_stage_id', flat=True))
    return used


@read_memoize(copy=True)
def requirements_for(team):
    """Freeze historical requirements; reconcile unstarted stages of open projects."""
    recorded = getattr(team, '_recorded_term', None)
    if recorded:
        return recorded.requirements
    prefetched = getattr(team, '_overview_term_participations', None)
    if prefetched == []:
        return configured_requirements(team.semester)
    if prefetched is not None:
        # Same row as the ordered query below: latest school year, then newest id.
        participation = max((p for p in prefetched if p.project_version == team.project_version),
                            key=lambda p: (p.semester.school_year.label, p.pk), default=None)
    else:
        participation = team.term_participations.filter(project_version=team.project_version).order_by('-semester__school_year__label', '-id').first()
    captured = participation.requirements if participation else []
    if captured and participation.closed_at:
        return captured
    current = configured_requirements(team.semester)
    if not captured:
        return current
    used = used_stage_ids(team)
    by_id = {item['id']: item for item in current}
    result = [item if item['id'] in used else by_id.get(item['id'], item) for item in captured
              if item['id'] in used or item['id'] in by_id]
    known = {item['id'] for item in result}
    from .capstone_context import inherited_stage_ids
    inherited = set(inherited_stage_ids(team))
    return sorted(result + [item for item in current if item['id'] not in known],
        key=lambda item: (item['id'] not in inherited, item['order']))


@read_memoize(copy=True)
def requirement_for_label(team, label):
    from defense.stages.context import setup_stage_ids
    from .capstone_context import inherited_stage_ids
    matches = [item for item in requirements_for(team) if item['label'] == label]
    current = setup_stage_ids(team.semester) - set(inherited_stage_ids(team))
    return next((item for item in matches if item['id'] in current), matches[0] if matches else None)


def evidence_team(team, grade, requirement=None):
    """Explicit source context without changing the team's database semester."""
    source = copy(team)
    source._state = copy(team._state)
    source._state.fields_cache = dict(team._state.fields_cache)
    source.semester = grade.semester
    source.project_version = grade.project_version
    source._assessment_semester_id = grade.semester_id
    source._prefetched_objects_cache = {}
    participation = team.term_participations.filter(semester=grade.semester).first()
    if participation:
        for field in ('name', 'project_title', 'level', 'year_level', 'section', 'adviser_id'):
            if field in participation.snapshot:
                setattr(source, field, participation.snapshot[field])
    if requirement:
        source._capstone_requirement = requirement
        source._projection_context = requirement
    return source


def latest_stage_assessment(team, stage_id):
    from grading.grades.models import TeamGrade
    grades = list(TeamGrade.all_objects.filter(team=team, project_version=team.project_version,
        scope='capstone', defense_stage_id=stage_id).select_related('semester__school_year', 'schedule', 'team', 'defense_stage'))
    return latest_assessment_from(grades)


def latest_assessment_from(grades):
    """Select the authoritative attempt from already-batched grade evidence."""
    # A new term's unscheduled empty row is a placeholder, not another attempt.
    substantive = [g for g in grades if g.verdict or g.status == 'published'
        or any(value is not None for value in (g.panel_score, g.adviser_score, g.peer_score))
        or (g.schedule_id and g.schedule.status != 'cancelled')]
    return max(substantive or grades, key=lambda g: (term_key(g.semester), g.updated_at, g.pk), default=None)


def stage_cleared(team, requirement, grade=None):
    from grading.grades.defense_workflow import passed_and_cleared, legacy_finalized_pass
    from repository.deliverables.services import required_complete, post_deliverables_complete
    grade = grade or latest_stage_assessment(team, requirement['id'])
    if not grade or grade.status != grade.STATUS_PUBLISHED or not grade.is_complete:
        return False
    source = evidence_team(team, grade, requirement)
    grade.team = source
    if not (passed_and_cleared(grade) or legacy_finalized_pass(grade)):
        return False
    label = grade.stage_label or grade.defense_stage.label
    if not required_complete(source, label):
        return False
    return post_deliverables_complete(source, label)


def project_outcome(team, requirements=None):
    from defense.scheduler.models import DefenseSchedule
    from grading.grades.models import TeamGrade
    requirements = requirements if requirements is not None else requirements_for(team)
    if not requirements:
        return 'needs_review', None, 'No reliable configured stage requirements are available.'
    if DefenseSchedule.objects.filter(team=team, project_version=team.project_version,
            scope='capstone', status=DefenseSchedule.STATUS_SCHEDULED).exists():
        return 'needs_review', None, 'A defense attempt is still open.'
    incomplete, failures = [], []
    for requirement in requirements:
        grade = latest_stage_assessment(team, requirement['id'])
        if grade and grade.status == TeamGrade.STATUS_PUBLISHED and (grade.verdict == TeamGrade.VERDICT_FAILED or grade.closed_as_failed):
            failures.append(grade)
        elif not stage_cleared(team, requirement, grade):
            incomplete.append(requirement['label'])
    if failures:
        grade = max(failures, key=lambda g: (term_key(g.semester), g.updated_at, g.pk))
        return 'failed', grade, 'Official Failed assessment recorded.'
    if incomplete:
        return 'needs_review', None, 'Required grading or clearance is incomplete: ' + ', '.join(incomplete)
    return 'completed', None, 'All applicable stages are passed and cleared.'


def team_snapshot(team):
    from .serializers import display_name
    from repository.section_concepts.redefense_direction import independent
    members = [{'student_id': m.student_id, 'username': m.student.username,
                'name': display_name(m.student), 'is_leader': m.is_leader}
               for m in team.memberships.select_related('student').all()]
    return {'id': team.pk, 'name': team.name, 'project_title': team.project_title,
            'project_version': team.project_version, 'project_pending': team.project_pending,
            'project_direction': 'independent' if independent(team) else 'default',
            'setup_pending': team.setup_pending, 'level': team.level, 'year_level': team.year_level,
            'section': team.section, 'semester_id': team.semester_id, 'semester': team.semester.label,
            'school_year': team.semester.school_year.label, 'display_semester': team.semester.display_name,
            'leader_id': team.leader_id, 'leader_name': display_name(team.leader), 'leader_username': team.leader.username,
            'adviser_id': team.adviser_id, 'adviser_name': display_name(team.adviser),
            'adviser_username': team.adviser.username if team.adviser else None,
            'member_ids': [m['student_id'] for m in members], 'members': members, 'member_count': len(members),
            'deliverable_count': team.deliverable_submissions.count(),
            'status': team.status, 'capstone_phase': team.capstone_phase,
            'current_defense_stage': team.current_defense_stage, 'ready_for_stage': team.ready_for_stage,
            'is_capstone': True, 'created_at': team.created_at.isoformat(), 'updated_at': team.updated_at.isoformat()}


@transaction.atomic
def capture_participation(team, *, requirements=None):
    current = StudentTeam.objects.select_for_update().only('semester_id', 'project_version').get(pk=team.pk)
    if (current.semester_id, current.project_version) != (team.semester_id, team.project_version):
        raise ValidationError('The team term or project changed. Refresh before continuing.')
    row, _ = TeamTermParticipation.objects.select_for_update().get_or_create(team=team, semester=team.semester,
        defaults={'project_version': team.project_version})
    if row.closed_at:
        raise ValidationError('This term participation is closed. Use the historical correction process.')
    row.project_version = team.project_version
    row.is_extended = False
    row.requirements = requirements if requirements is not None else requirements_for(team)
    baseline = row.snapshot.get('inherited_stage_ids')
    section_policy = row.snapshot.get('continuation_sections')
    row.snapshot = team_snapshot(team)
    if baseline is not None:
        row.snapshot['inherited_stage_ids'] = baseline
    if section_policy is not None:
        row.snapshot['continuation_sections'] = section_policy
    row.save()
    return row


def historical_payload(row):
    from grading.grades.models import TeamGrade
    payload = dict(row.snapshot)
    payload.update({'id': row.team_id, 'semester_id': row.semester_id, 'semester': row.semester.label,
        'school_year': row.semester.school_year.label, 'display_semester': row.semester.display_name,
        'project_version': row.project_version, 'term_status': 'historical', 'is_editable': False,
        'participation_id': row.pk, 'capstone_outcome': row.outcome,
        'status': {'completed': 'Completed', 'failed': 'Failed', 'needs_review': 'Needs review'}.get(row.outcome, payload.get('status', 'Pending')),
        'defense_context': {'is_pit': False, 'current_stage': payload.get('current_defense_stage'),
                            'stage_status': row.outcome, 'deliverable_count': payload.get('deliverable_count', 0)},
        'stage_requirements': row.requirements,
        'assessments': list(TeamGrade.all_objects.filter(team_id=row.team_id, semester_id=row.semester_id)
            .order_by('project_version', 'id').values('id', 'project_version', 'project_title_snapshot',
                'defense_stage_id', 'stage_label', 'status', 'verdict', 'final_grade'))})
    from .participation import member_participation
    from user_management.academic_records.models import StudentAcademicRecord
    from .capstone_context import phase_for, phase_label
    enrolled = set(StudentAcademicRecord.objects.filter(semester=row.semester,
        student_id__in=payload.get('member_ids', [])).values_list('student_id', flat=True))
    payload['members'] = [dict(member, id=member['student_id'],
        is_enrolled=member['student_id'] in enrolled,
        capstone_participation=member_participation(row.team, member['student_id']))
        for member in payload.get('members', [])]
    payload['phase'] = phase_for(row.team, row.semester)
    payload['phase_label'] = phase_label(payload['phase'])
    payload['record_key'] = f'{row.team_id}:{row.semester_id}'
    return payload


def build_capstone_review(source, target):
    """Preview normal movement only. Missing future enrollment is informational."""
    from grading.grades.models import TeamGrade
    from user_management.academic_records.models import StudentAcademicRecord
    from .participation import failure_for, intake_for, roster_ids
    from django.contrib.auth import get_user_model
    from defense.scheduler.models import DefenseSchedule
    from repository.deliverables.models import DeliverableSubmission, DeliverableSubmissionFile
    from .section_years import enrollment_section_issue
    kind = transition_kind(source, target)
    teams = StudentTeam.objects.filter(semester=source, level__icontains='Capstone') if source else StudentTeam.objects.none()
    rows, fingerprints = [], []
    for team in teams.select_related('semester__school_year', 'intake_semester__school_year', 'leader', 'adviser').order_by('name', 'pk'):
        requirements = requirements_for(team)
        roster = roster_ids(team)
        enrollment = list(StudentAcademicRecord.objects.filter(semester_id=target.pk, student_id__in=roster).order_by('pk').values('student_id', 'year_level', 'section')) if target.pk else []
        pending_enrollment = len(enrollment) != len(roster)
        destination, can_include, outcome = 'needs_review', False, 'needs_review'
        reason = team.participation_review_reason
        failed = failure_for(team)
        prior = team.term_participations.filter(project_version=team.project_version, closed_at__isnull=False, outcome='failed').exists()
        if failed or prior:
            destination, outcome = 'failed_history', 'failed'
            reason = 'Finalized Failed. Returning students join a new Capstone 1 intake.'
        elif reason:
            pass
        elif kind == 'continue':
            intake = intake_for(team)
            grades = list(TeamGrade.all_objects.filter(team=team, project_version=team.project_version,
                semester=source, scope='capstone').filter(Q(schedule__isnull=False) | Q(status='published') |
                ~Q(verdict='') | Q(panel_score__isnull=False)).select_related('defense_stage'))
            if not intake or intake.pk != source.pk:
                reason = 'The original intake and participation require review.'
            elif not requirements or not grades:
                reason = 'No reliable completed source-term assessment is recorded.'
            else:
                stage_ids = {g.defense_stage_id for g in grades}
                stage_ids.update(team.stage_progress.filter(semester=source,
                    project_version=team.project_version).exclude(status='locked').values_list('defense_stage_id', flat=True))
                # All prerequisites through the last evidenced source stage
                # apply, including an endorsed but unfinished source stage.
                positions = [i for i, requirement in enumerate(requirements) if requirement['id'] in stage_ids]
                applicable = requirements[:max(positions) + 1] if positions else []
                open_hearing = team.defense_schedules.filter(project_version=team.project_version, status='scheduled').exists() if hasattr(team, 'defense_schedules') else False
                from defense.scheduler.models import DefenseSchedule
                open_hearing = open_hearing or DefenseSchedule.objects.filter(team=team, project_version=team.project_version, status='scheduled', scope='capstone').exists()
                unfinished = [r['label'] for r in applicable if not stage_cleared(team, r)]
                if open_hearing or unfinished or not stage_ids <= {r['id'] for r in applicable}:
                    reason = 'Source-term assessment or clearance is incomplete' + (': ' + ', '.join(unfinished) if unfinished else '.')
                elif set(get_user_model().objects.filter(pk__in=roster, is_active=True, role='student').values_list('pk', flat=True)) != roster:
                    reason = 'A continuing member has an inactive or invalid student account.'
                elif any(r['year_level'] != '4th Year' for r in enrollment):
                    reason = 'An existing destination enrollment does not match fourth-year continuation.'
                elif any(enrollment_section_issue(r['section'], r['year_level'], target) for r in enrollment):
                    reason = 'An existing destination enrollment section does not match fourth-year continuation.'
                elif len({r['section'] for r in enrollment if r['section']}) > 1:
                    reason = 'Destination enrollment sections conflict. Review the official roster.'
                elif target.pk and StudentTeam.objects.filter(semester=target, level__icontains='Capstone').exclude(pk=team.pk).filter(Q(leader_id__in=roster) | Q(memberships__student_id__in=roster)).exists():
                    reason = 'A member already belongs to another Capstone team in the destination term.'
                else:
                    destination, can_include, outcome = 'continue', True, 'open'
                    reason = ''
        elif kind == 'close_cycle':
            outcome, _, reason = project_outcome(team, requirements)
            destination = 'history' if outcome == 'completed' else 'needs_review'
        else:
            reason = 'This switch does not provide normal consecutive-term continuation.'
        row = {'team_id': team.pk, 'name': team.name, 'project_title': team.project_title,
            'project_version': team.project_version, 'outcome': outcome, 'destination': destination,
            'can_include': can_include, 'pending_enrollment': pending_enrollment, 'reason': reason}
        if can_include:
            from .continuation_sections import transition_section_plan
            row['section_progression'] = transition_section_plan(team, source, target)
        rows.append(row)
        fingerprints.append({'team': team_snapshot(team), 'row': row, 'requirements': requirements,
            'enrollment': enrollment,
            'students': list(get_user_model().objects.filter(pk__in=roster).order_by('pk').values('id', 'is_active', 'role')),
            'grades': list(TeamGrade.all_objects.filter(team=team, project_version=team.project_version).order_by('pk').values('id', 'semester_id', 'status', 'verdict', 'updated_at', 'outcome_metadata')),
            'schedules': list(DefenseSchedule.objects.filter(team=team, project_version=team.project_version).order_by('pk').values('id', 'status', 'updated_at')),
            'progress': list(team.stage_progress.order_by('pk').values('id', 'status', 'updated_at')),
            'documents': list(DeliverableSubmission.all_objects.filter(team=team, project_version=team.project_version).order_by('pk').values('id', 'status', 'file_name', 'reviewed_at', 'revision_review_unlocked')),
            'files': list(DeliverableSubmissionFile.objects.filter(submission__team=team,
                submission__project_version=team.project_version).order_by('pk').values('id', 'status', 'reviewed_at'))})
    counts = {key: sum(r['destination'] == key for r in rows) for key in ('history', 'failed_history', 'continue', 'needs_review')}
    revision = sha256(json.dumps({'source': source.pk if source else None,
        'target': [target.school_year_id, target.label, target.starts_on, target.ends_on],
        'kind': kind, 'teams': fingerprints}, sort_keys=True, default=str).encode()).hexdigest()
    return {'kind': kind, 'teams': rows, 'counts': counts, 'total': len(rows), 'revision': revision,
            'requires_review': bool(rows)}


def apply_capstone_transition(source, target, review, *, actor, log):
    """Activate only eligible normal continuation; failed/closed work stays historical."""
    from .participation import confirm_roster, roster_ids
    if review['kind'] not in ('continue', 'close_cycle'):
        return []
    applied = []
    # Resolve the complete outgoing cohort before changing any live shared
    # membership. Otherwise later teams see earlier teams in the new semester.
    prepared = {}
    for item in review['teams']:
        team = StudentTeam.objects.select_for_update(of=('self',)).select_related(
            'semester__school_year', 'intake_semester__school_year').get(pk=item['team_id'])
        requirements = requirements_for(team)
        cleared = [r['id'] for r in requirements if stage_cleared(team, r)] if item['can_include'] else []
        prepared[team.pk] = (requirements, cleared)
    for item in review['teams']:
        team = StudentTeam.objects.select_for_update(of=('self',)).select_related('semester__school_year', 'intake_semester__school_year', 'leader', 'adviser').get(pk=item['team_id'])
        requirements, cleared = prepared[team.pk]
        old = team.term_participations.filter(semester=source).first()
        if not old or not old.closed_at:
            old = capture_participation(team, requirements=requirements)
        if item['can_include']:
            if team.term_participations.filter(semester=target).exists():
                raise ValidationError('This team already has destination-term participation. Refresh the preview.')
            confirm_roster(team, roster_ids(team), actor=actor)
            team.refresh_from_db()
            team.semester = target
            team.level, team.year_level = StudentTeam.LEVEL_4_CAPSTONE, '4th Year'
            # Save the destination team with its destination section in the same
            # write; a carried third-year label is never a valid temporary state.
            from .section_years import capstone_section_issue
            section_plan = item['section_progression']
            if section_plan['section']:
                team.section = section_plan['section']
            elif capstone_section_issue(team.section, team.year_level):
                team.section = ''
            team.capstone_phase = StudentTeam.PHASE_ACTIVE
            next_stage = next((r for r in requirements if r['id'] not in cleared), None)
            from defense.stages.models import DefenseStage
            team.current_defense_stage = (DefenseStage.objects.filter(pk=next_stage['id']).values_list('label', flat=True).first() or next_stage['label']) if next_stage else None
            team.ready_for_stage = None
            team.save()
        # Keep the source participation open through the destination save. Closing
        # it first temporarily removes this ongoing project from adviser workload,
        # so capacity validation mistakes continuation for an additional assignment.
        if not old.closed_at:
            old.outcome, old.closed_at, old.transition = item['outcome'], timezone.now(), log
            old.save()
        if item['can_include']:
            new = capture_participation(team, requirements=requirements)
            new.transition = log
            new.snapshot['inherited_stage_ids'] = cleared
            new.save(update_fields=['snapshot', 'transition', 'updated_at'])
            from .continuation_sections import apply_transition_sections
            apply_transition_sections(team, source, target, new,
                item['section_progression'], actor=actor)
            from .history_events import record_team_event
            record_team_event(team, 'capstone.continued', actor=actor,
                old_values={'semester_id': source.pk, 'phase': 'capstone_1'},
                values={'source_semester_id': source.pk, 'destination_semester_id': target.pk,
                    'transition_id': log.pk, 'inherited_stage_ids': cleared, 'phase': 'capstone_2'})
            applied.append(team.pk)
        elif item['outcome'] in ('failed', 'completed'):
            from .participation import close_placements
            close_placements(team, item['outcome'])
            from .history_events import record_team_event
            record_team_event(team, 'capstone.participation_closed', actor=actor,
                values={'outcome': item['outcome'], 'transition_id': log.pk})
    return applied


def teams_in_recorded_term(queryset, semester):
    return queryset.filter(Q(semester=semester) | Q(term_participations__semester=semester)).distinct()


def filter_recorded_team_field(queryset, semester, field, value, *, lookup='exact'):
    rows = TeamTermParticipation.objects.filter(semester=semester, closed_at__isnull=False)
    matching = rows.filter(**{f'snapshot__{field}__{lookup}': value}).values('team_id')
    return queryset.filter(Q(pk__in=matching) |
        (Q(**{f'{field}__{lookup}': value}) & ~Q(pk__in=rows.values('team_id'))))


@read_memoize
def _closed_rows_by_team():
    rows = {}
    for row in TeamTermParticipation.objects.filter(closed_at__isnull=False).select_related(
            'semester__school_year'):
        rows.setdefault(row.team_id, []).append(row)
    return rows


def closed_term_rows(team_id):
    """Closed participation rows of a team in model order, or None outside a GET.

    Closed rows are durable history and few per team. During a GET one query
    serves every team on the page; callers fall back to their own query when
    this returns None.
    """
    from defensys_backend.read_projection import projection_active
    if not projection_active():
        return None
    return _closed_rows_by_team().get(team_id, [])


def closed_term_row(team_id, semester_id):
    """The closed participation row of a team's term ((team, semester) is unique)."""
    rows = closed_term_rows(team_id)
    if rows is not None:
        return next((row for row in rows if row.semester_id == semester_id), None)
    return TeamTermParticipation.objects.filter(team_id=team_id, semester_id=semester_id,
        closed_at__isnull=False).first()


def recorded_team(team, semester):
    row = closed_term_row(team.pk, getattr(semester, 'pk', semester)) if semester is not None else None
    if not row:
        return team
    source = copy(team)
    source._state = copy(team._state)
    source._state.fields_cache = dict(team._state.fields_cache)
    for field in ('name', 'project_title', 'level', 'year_level', 'section', 'leader_id', 'adviser_id',
                  'status', 'capstone_phase', 'current_defense_stage', 'ready_for_stage'):
        if field in row.snapshot:
            setattr(source, field, row.snapshot[field])
    source.semester, source.project_version = semester, row.project_version
    source._recorded_term = row
    source._assessment_semester_id = semester.pk
    source._projection_context = row.requirements
    return source
