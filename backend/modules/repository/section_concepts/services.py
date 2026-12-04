"""Transactional ownership, review and selection rules for a shared section system."""
from copy import deepcopy
from pathlib import Path
from hashlib import sha256
import json

from django.contrib.auth import get_user_model
from django.core.exceptions import ValidationError
from django.db import transaction
from django.db.models import Q
from defensys_backend.read_projection import read_memoize
from django.utils import timezone

from authentication_access_control.audit import log_high_impact_action
from authentication_access_control.models import SystemAuditLog
from .models import (SectionConceptProject, SectionProjectTeam, SectionConceptRound,
                     SectionSystemConcept, SectionConceptPaper)

KEYS = ('c1', 'c2', 'c3')


def round_keys(round):
    """The persisted system rows capture this hearing's configured count."""
    return sorted(round.systems.values_list('key', flat=True), key=lambda k: int(k[1:]))


def admin(user):
    return bool(user and (getattr(user, 'is_superuser', False) or getattr(user, 'role', '') == 'admin'))


def is_pm(user, project):
    return getattr(user, 'role', '') == 'student' and user.pk == project.project_manager_id


def is_reviewer(user, project):
    from .acknowledgments import pit_reviewer_id
    if (not project.pit_event_config_id and getattr(user, 'role', '') == 'faculty'
            and user.is_active and active_links(project).filter(team__adviser=user).exists()):
        return True
    reviewer_id = pit_reviewer_id(project) if project.pit_event_config_id else project.reviewer_id
    return admin(user) or (getattr(user, 'role', '') == 'faculty' and user.pk == reviewer_id)


@read_memoize
def effective_reviewer(project):
    if not project.pit_event_config_id:
        return project.reviewer
    from .acknowledgments import pit_reviewer_id
    reviewer_id = pit_reviewer_id(project)
    if reviewer_id == project.reviewer_id:
        return project.reviewer
    from django.contrib.auth import get_user_model
    return get_user_model().objects.filter(pk=reviewer_id).first()


def context_fields(context):
    return {'pit_event_config': context} if hasattr(context, 'event_name') else {'defense_stage': context}


def latest(project):
    return project.rounds.order_by('-number', '-pk').first()


def project_for(team, context):
    if context is None or not getattr(team, 'pk', None):
        return None
    from .redefense_direction import independent
    if independent(team):
        return None
    key = (type(context).__name__, context.pk, team.project_version, team.semester_id, team.section, team.year_level)
    cache = getattr(team, '_section_concept_projects', {})
    if key in cache:
        return cache[key]
    project = SectionConceptProject.objects.filter(**context_fields(context),
        section__semester_id=team.semester_id, section__section=team.section,
        section__year_level=team.year_level, team_links__team=team,
        team_links__project_version=team.project_version).select_related(
            'section__semester', 'project_manager', 'reviewer', 'defense_stage', 'pit_event_config').first()
    cache[key] = project
    team._section_concept_projects = cache
    return project


def active_links(project):
    from django.db.models import F
    from .redefense_direction import independent_team_ids
    return project.team_links.filter(project_version=F('team__project_version'),
        team__semester_id=project.section.semester_id, team__section=project.section.section,
        team__year_level=project.section.year_level).exclude(
        team_id__in=independent_team_ids()).select_related('team__semester', 'team__adviser')


def can_manage(user, project):
    if admin(user):
        return True
    if getattr(user, 'role', '') != 'faculty':
        return False
    if project.pit_event_config_id and getattr(user, 'is_pit_lead', False) and (
            getattr(user, 'pit_lead_year', '') == project.section.year_level):
        return True
    if not project.pit_event_config_id:
        return False
    from user_management.models import SectionInstructorAssignment
    return SectionInstructorAssignment.objects.filter(faculty=user,
        semester_id=project.section.semester_id, year_level=project.section.year_level,
        section=project.section.section, is_active=True).exists()


def can_read(user, project):
    if not user or not user.is_authenticated:
        return False
    if not getattr(user, 'is_guest_panelist', False):
        if admin(user) or can_manage(user, project) or is_reviewer(user, project) or user.pk == project.project_manager_id:
            return True
        if active_links(project).filter(Q(team__memberships__student=user) | Q(team__adviser=user)).exists():
            return True
        if not project.pit_event_config_id:
            from .continuation import participants, recorded_access
            if recorded_access(user, project):
                return True
            if any(team.adviser_id == user.pk or team.leader_id == user.pk or
                    team.memberships.filter(student=user).exists() for team in participants(project)):
                return True
    schedules = project.rounds.values_list('schedules__pk', flat=True)
    from defense.scheduler.models import DefenseSchedule
    candidates = DefenseSchedule.objects.filter(Q(pk__in=schedules) |
        Q(concept_round__section_round__project=project)).exclude(status='cancelled')
    if getattr(user, 'is_guest_panelist', False):
        from user_management.models import GuestPanelistCode
        from user_management.external_evaluators import invitation_is_available, invitation_schedule_ids
        invitation = GuestPanelistCode.objects.select_related('evaluator').filter(
            pk=user.guest_code_id, code=user.guest_code, is_active=True).first()
        return bool(invitation and invitation_is_available(invitation) and candidates.filter(
            pk__in=invitation_schedule_ids(invitation), status='scheduled').exists())
    return candidates.filter(Q(panel_assignments__panelist=user) | Q(documenter=user)).exists()


def visible_projects(user, *, team_id=None):
    # Apply exactly the same ownership rules to lists and direct/private file access.
    projects = SectionConceptProject.objects.select_related('section__semester', 'reviewer',
        'project_manager', 'defense_stage', 'pit_event_config').order_by('-pk')
    if team_id is not None:
        from .redefense_direction import independent_team_ids
        if independent_team_ids().filter(source_round__team_id=team_id).exists():
            return []
        from django.db.models import F
        projects = projects.filter(team_links__team_id=team_id,
            team_links__project_version=F('team_links__team__project_version'),
            section__semester_id=F('team_links__team__semester_id'),
            section__section=F('team_links__team__section'),
            section__year_level=F('team_links__team__year_level')).distinct()
    result = [p for p in projects if can_read(user, p)]
    if team_id is not None:
        from student_teams.models import StudentTeam
        from .continuation import approved_source
        team = StudentTeam.objects.filter(pk=team_id).select_related('semester__school_year').first()
        source = approved_source(team) if team else None
        if source and source[0].pk not in {p.pk for p in result} and can_read(user, source[0]):
            result.append(source[0])
    return result


def require_active(project):
    from student_teams.term_scope import get_active_semester
    active = get_active_semester()
    if not project.section.semester.is_active or not active or active.pk != project.section.semester_id:
        raise PermissionError('Historical section concepts are read-only.')
    if project.pit_event_config_id and project.pit_event_config.is_officially_complete:
        raise PermissionError('This PIT event is complete; reopen it before changing its concepts.')
    if project.defense_stage_id and project.defense_stage.grading_configs.filter(
            semester_id=project.section.semester_id, is_officially_complete=True).exists():
        raise PermissionError('This Capstone stage is complete; reopen it before changing its concepts.')


def writable(project):
    try:
        require_active(project)
        return True
    except PermissionError:
        return False


def audit(actor, action, target, **values):
    log_high_impact_action(category=SystemAuditLog.CATEGORY_REPOSITORY,
        action=f'section_concepts.{action}', target=target, actor=actor,
        new_values=values, strict=True)


def locked_round(project):
    SectionConceptProject.objects.select_for_update().get(pk=project.pk)
    return SectionConceptRound.objects.select_for_update().filter(project=project).order_by('-number').first()


def editable(round):
    if round.verdict or round.module_rounds.filter(schedule__isnull=False).exclude(schedule__status='cancelled').exists():
        raise ValidationError('These proposals are attached to a hearing. Use the next revision round for changes.')


def correcting(round, key):
    return bool(round.verdict == 'approved_with_revisions' and not round.revisions_cleared_at and
                round.selected_key == key)


def invalidate(round, *, modules=False):
    round.endorsed_at, round.endorsed_by, round.endorsement_snapshot = None, None, {}
    round.save(update_fields=['endorsed_at', 'endorsed_by', 'endorsement_snapshot'])
    if modules:
        from repository.deliverables.concepts import invalidate_clearance
        for module_round in round.module_rounds.filter(schedule__isnull=True).select_related('team'):
            invalidate_clearance(module_round.team, round.project.context.label)


@read_memoize(copy=True)
def snapshot(round):
    from .shared_deliverables import content_snapshot, for_round
    profile = for_round(round)
    teams = ([{'team_id': item['id'], 'project_version': item['version']} for item in profile['team_snapshot']]
        if profile and profile.get('historical') else list(active_links(round.project).order_by('team_id').values('team_id', 'project_version')))
    return {'teams': teams,
        'shared_documents': content_snapshot(round),
        'systems': sorted(round.systems.values('id', 'key', 'title', 'confirmed'), key=lambda s: int(s['key'][1:])),
        'papers': list(SectionConceptPaper.objects.filter(concept__round=round, purpose='proposal', is_current=True).order_by(
            'concept__key').values('id', 'concept_id', 'revision', 'status'))}


def shared_clearance(round, *, state=None):
    """Current title confirmation and paper acceptance clear the shared set.

    Panel-requested revisions retain their explicit clearance, including the
    version snapshot. Legacy endorsement records remain available for auditing.
    """
    if not round or round.verdict in ('for_redefense', 'failed', 'project_rejected'):
        return False
    state = state if state is not None else snapshot(round)
    if round.verdict == 'approved_with_revisions':
        stored = round.endorsement_snapshot
        comparable = state
        if 'shared_documents' not in stored and all(row['legacy'] for row in state['shared_documents']):
            comparable = {key: value for key, value in state.items() if key != 'shared_documents'}
        return bool(round.revisions_cleared_at and stored == comparable)
    from .shared_deliverables import round_complete
    systems = state['systems']
    return bool(systems and {s['key'] for s in systems} == set(round_keys(round))
        and all(s['confirmed'] and s['title'].strip() for s in systems)
        and round_complete(round))


@read_memoize(copy=True)
def review_summary(round, *, team=None, actor=None):
    """Read-only section facts shared by team summaries and review surfaces."""
    state = snapshot(round)
    progress = {'required': len(state['systems']),
        'names_confirmed': sum(bool(s['confirmed'] and s['title'].strip()) for s in state['systems']),
        'papers_uploaded': len(state['papers']),
        'papers_accepted': sum(p['status'] == 'accepted' for p in state['papers'])}
    from .shared_deliverables import document_progress, for_round
    profile = for_round(round)
    if profile:
        progress.update(document_progress(profile))
    cleared = shared_clearance(round, state=state)
    from .shared_deliverables import round_complete
    statuses = [p['status'] for p in state['shared_documents']]
    code, label = (
        ('failed', 'Shared system not approved') if round.verdict in ('failed', 'project_rejected') else
        ('revisions_pending', 'Shared system revisions pending') if round.verdict == 'approved_with_revisions' and not round.revisions_cleared_at else
        ('replacement_concepts_needed', 'Replacement shared papers needed') if round.verdict == 'for_redefense' else
        ('selected', 'Shared system revisions cleared') if round.verdict == 'approved_with_revisions' and cleared else
        ('selected', 'Shared system selected') if round.verdict == 'approved' and cleared else
        ('cleared', 'Shared papers cleared for hearing') if cleared else
        ('changes_requested', 'Shared paper corrections requested') if 'rejected' in statuses else
        ('awaiting_files', 'Shared documents awaiting upload') if not round_complete(round, accepted=False) else
        ('needs_review', 'Shared papers awaiting review') if 'pending' in statuses else
        ('needs_review', 'Shared titles awaiting confirmation'))
    from .acknowledgments import summary as acknowledgment_summary
    reviewers = review_faculty(round.project)
    acknowledgment = acknowledgment_summary(round, team=team, actor=actor)
    from repository import title_workflow
    if title_workflow.enabled(round):
        acknowledgment.update(acknowledged=True, acknowledgment_required=False,
            can_acknowledge=False, can_review_shared_context=False)
        if not round.verdict:
            title_rows = [{'title_review': s.title_review or {'state': 'draft'}} for s in round.systems.all()]
            title_status, title_label = title_workflow.next_status(title_rows)
            code, label = title_status, title_label
    return {'project_id': round.project_id, 'round_id': round.pk, 'round': round.number,
        'title_workflow_version': round.title_workflow_version,
        'section': round.project.section.section, 'stage_label': round.project.context.label,
        'cleared': cleared, 'status': code, 'status_label': label,
        'review_progress': progress, 'systems': state['systems'],
        'project_manager_name': round.project.project_manager.get_full_name() or round.project.project_manager.username,
        'reviewer_name': ', '.join(r['name'] for r in reviewers) if reviewers else 'Section instructor assignment needed',
        **acknowledgment}


def review_token(round):
    return sha256(json.dumps({'snapshot': snapshot(round), 'titles': list(round.systems.order_by('key').values('key', 'title_review')), 'version': round.title_workflow_version}, sort_keys=True).encode()).hexdigest()


@transaction.atomic
def configure(actor, teams, context, data):
    """Explicit activation only; display system names never enable this workflow."""
    from student_teams.models import SectionAssignment, StudentTeam
    from student_teams.formation_access import require_formation_scope, is_manager
    from user_management.models import SectionInstructorAssignment
    from user_management.academic_records.models import StudentAcademicRecord
    from repository.deliverables.models import ConceptRound
    if not teams or not context or not context.concept_config.get('enabled'):
        raise ValidationError('Enable concept selection on the selected stage/event first.')
    anchor = teams[0]
    from .redefense_direction import independent
    if any(independent(team) for team in teams):
        raise ValidationError('A chair-authorized independent team cannot be added back to shared proposals.')
    require_formation_scope(actor, anchor.semester, anchor.level, anchor.section)
    if not anchor.section or any((t.section, t.semester_id, t.year_level, t.is_pit) != (
            anchor.section, anchor.semester_id, anchor.year_level, anchor.is_pit) for t in teams):
        raise ValidationError('Shared-system teams must belong to one section, year, program and semester.')
    from repository.deliverables.concepts import require_context
    require_context(anchor, context)
    if anchor.is_pit and context.is_officially_complete:
        raise ValidationError('A completed event cannot receive a shared-system project.')
    mode = data.get('title_mode', 'student_proposed')
    if mode not in ('student_proposed', 'faculty_provided'):
        raise ValidationError('Choose student-proposed or faculty-provided proposal names.')
    manager_id, reviewer_id = data.get('project_manager_id'), data.get('reviewer_id')
    manager = get_user_model().objects.filter(pk=manager_id, role='student', is_active=True).first()
    enrolled = manager and (StudentAcademicRecord.objects.filter(student=manager,
        semester=anchor.semester, year_level=anchor.year_level, section=anchor.section).exists() or
        StudentTeam.objects.filter(semester=anchor.semester, year_level=anchor.year_level,
            section=anchor.section, memberships__student=manager).exists())
    if not enrolled:
        raise ValidationError('Choose an active student project manager enrolled in this section.')
    if anchor.is_pit:
        assigned = list(SectionInstructorAssignment.objects.filter(semester=anchor.semester,
            year_level=anchor.year_level, section=anchor.section, is_active=True,
            faculty__is_active=True).values_list('faculty_id', flat=True).distinct())
        reviewer_id = assigned[0] if len(assigned) == 1 else reviewer_id
        if reviewer_id not in assigned:
            raise ValidationError('Assign an active section instructor before configuring shared proposals.')
    reviewer = get_user_model().objects.filter(pk=reviewer_id, role='faculty', is_active=True).first()
    if not reviewer:
        raise ValidationError('Choose an active faculty reviewer for the shared system.')
    if not is_manager(actor) and not SectionInstructorAssignment.objects.filter(faculty=reviewer,
            semester=anchor.semester, year_level=anchor.year_level, section=anchor.section, is_active=True).exists():
        raise PermissionError('The reviewer must be an assigned instructor for this section.')
    section, _ = SectionAssignment.objects.get_or_create(semester=anchor.semester, section=anchor.section,
        defaults={'year_level': anchor.year_level, 'project_manager': manager})
    section = SectionAssignment.objects.select_for_update().get(pk=section.pk)
    if section.year_level != anchor.year_level:
        raise ValidationError('The section contains a different year level.')
    project = SectionConceptProject.objects.select_for_update().filter(section=section, **context_fields(context)).first()
    created = project is None
    added = False
    if project:
        require_active(project)
        if (project.project_manager_id, project.reviewer_id, project.title_mode) != (manager.pk, reviewer.pk, mode):
            raise ValidationError('This shared project already exists. Reassign its responsibilities in its workspace.')
        round = latest(project)
    else:
        project = SectionConceptProject.objects.create(section=section, **context_fields(context),
            project_manager=manager, reviewer=reviewer, title_mode=mode)
        require_active(project)
        from repository.title_workflow import new_version
        round = SectionConceptRound.objects.create(project=project, title_workflow_version=new_version())
        from student_teams.concept_policy import proposal_keys
        SectionSystemConcept.objects.bulk_create([SectionSystemConcept(round=round, key=k,
            title=section.system_name if k == 'c1' else '')
            for k in proposal_keys(context.concept_config.get('required_count', 3))])
    for team in teams:
        if project.team_links.filter(team=team, project_version=team.project_version).exists():
            continue
        editable(round)
        existing = ConceptRound.objects.filter(team=team, project_version=team.project_version,
            **context_fields(context)).order_by('-number').first()
        if existing or team.deliverable_submissions.filter(stage_label=context.label).exists():
            raise ValidationError(f'{team.name} already has concept work. Use a new project or an unstarted concept event.')
        SectionProjectTeam.objects.create(project=project, team=team, project_version=team.project_version)
        team._section_concept_projects = {}
        added = True
        team.project_pending = True
        team.save(update_fields=['project_pending', 'updated_at'])
    if created or added:
        invalidate(round)
    audit(actor, 'configured', project, team_ids=[t.pk for t in teams], context=context.pk,
          project_manager_id=manager.pk, reviewer_id=reviewer.pk, title_mode=mode)
    if anchor.is_pit:
        from student_teams.pit_rosters import pin
        pin(anchor, context)
    return project


def policy_for(team, context):
    project = project_for(team, context)
    if not project:
        return None
    round = latest(project)
    from student_teams.concept_policy import supplied_title
    keys = round_keys(round)
    return {**context.concept_config, 'mode': 'proposals', 'required_count': len(keys),
        'concept_keys': keys, 'assigned_title': '', 'seed_title': supplied_title(team, context),
        'source': 'section_system', 'section_project_id': project.pk, 'section_round_id': round.pk,
        'title_mode': project.title_mode, 'system_concepts': sorted(round.systems.values('id', 'key', 'title'), key=lambda s: int(s['key'][1:]))}


@read_memoize(copy=True)
def review_faculty(project):
    if project.pit_event_config_id:
        reviewer = effective_reviewer(project)
        users = [reviewer] if reviewer else []
    else:
        ids = active_links(project).filter(team__adviser__is_active=True).values_list('team__adviser_id', flat=True)
        users = get_user_model().objects.filter(Q(pk=project.reviewer_id) | Q(pk__in=ids),
            role='faculty', is_active=True).order_by('pk')
    return [{'id': u.pk, 'name': u.get_full_name() or u.username, 'username': u.username, 'avatar': u.avatar.url if u.avatar else None} for u in users]


@transaction.atomic
def reconcile_requirements(project, actor, *, expected_count=None):
    require_active(project)
    if not can_manage(actor, project):
        raise PermissionError('Only authorized section management can update the configured count.')
    round = locked_round(project)
    editable(round)
    context = type(project.context).objects.select_for_update().get(pk=project.context.pk)
    count = context.concept_config.get('required_count', 3)
    if expected_count is not None and expected_count != count:
        raise ValidationError('The configured count changed. Refresh and review it again.')
    if round.number != 1 or round.schedules.exists():
        raise ValidationError('Existing hearings and replacement sets retain their requirements.')
    from student_teams.concept_policy import proposal_keys
    from repository.deliverables.concepts import reconcile_initial_requirements
    keys = proposal_keys(count)
    old_keys = round_keys(round)
    if set(old_keys) - set(keys):
        raise ValidationError('This would remove existing shared concepts. Use a reviewed new project instead.')
    for link in active_links(project):
        current = link.team.concept_rounds.filter(**context_fields(project.context),
            project_version=link.project_version).order_by('-number').first()
        if current and (current.schedule_id or current.verdict or current.number != 1):
            raise ValidationError('Every participating team must have an undecided, unscheduled initial set.')
    SectionSystemConcept.objects.bulk_create([SectionSystemConcept(round=round, key=k) for k in keys if k not in old_keys])
    for link in active_links(project):
        reconcile_initial_requirements(link.team, context, actor, expected_count=count)
    invalidate(round)
    audit(actor, 'count_reconciled', round, old_keys=old_keys, concept_keys=keys)


def team_display(team, label=None):
    from .redefense_direction import independent
    if independent(team):
        return {'system_name': '', 'project_manager_name': '', 'section_project_id': None}
    projects = SectionConceptProject.objects.filter(team_links__team=team,
        team_links__project_version=team.project_version, section__semester_id=team.semester_id,
        section__section=team.section).select_related('project_manager')
    context_label = label or team.current_defense_stage
    if context_label:
        projects = projects.filter(Q(defense_stage__label=context_label) | Q(pit_event_config__event_name=context_label))
    for project in projects:
        round = latest(project)
        selected = round.systems.filter(key=round.selected_key).first() if round.selected_key else None
        return {'system_name': selected.title if selected else '',
                'project_manager_name': project.project_manager.get_full_name() or project.project_manager.username,
                'section_project_id': project.pk}
    if team.is_capstone and not getattr(team, '_recorded_term', None):
        from .continuation import approved_source, section_for, has_recorded_source
        source = approved_source(team)
        if source:
            section = section_for(team, source)
            manager = section.project_manager or source[0].project_manager
            return {'system_name': source[2].title,
                'project_manager_name': manager.get_full_name() or manager.username,
                'section_project_id': source[0].pk}
        if has_recorded_source(team):
            return {'system_name': '', 'project_manager_name': '', 'section_project_id': None}
    if context_label:
        from repository.deliverables.concepts import stage_for
        from .shared_deliverables import resolve
        profile = resolve(team, stage_for(team, context_label))
        if profile and profile['round'] and profile['round'].selected_key:
            selected = next((s for s in profile['systems'] if s['key'] == profile['round'].selected_key), None)
            if selected:
                return {'system_name': selected['title'],
                    'project_manager_name': profile['manager'].get_full_name() or profile['manager'].username,
                    'section_project_id': profile['project'].pk}
    return {}


def module_blocker(team, context, current):
    from .redefense_direction import independent
    if independent(team):
        return ''
    project = project_for(team, context)
    if not project:
        from student_teams.models import SectionAssignment
        from student_teams.concept_policy import context_key
        from .imported import source_context_key
        if source_context_key(team) == context_key(context) and SectionAssignment.objects.filter(semester_id=team.semester_id, section=team.section,
                year_level=team.year_level, project_manager__isnull=False).exclude(system_name='').exists():
            return 'The section Project Manager must open the imported shared system proposals before module endorsement.'
        return ''
    round = latest(project)
    if not current or current.section_round_id != round.pk:
        return 'Submit this team’s modules for the current section system proposals.'
    if round.verdict == 'for_redefense':
        return 'The section needs replacement system concepts.'
    from repository import title_workflow
    if title_workflow.enabled(current):
        return '' if all(title_workflow.accepted(c, title_workflow.parent_for(current, c['key'])) for c in current.concepts) else 'Accept every required module title and its current system connection.'
    if not all(c.get('faculty_confirmed') for c in current.concepts):
        return 'The instructor/adviser must confirm the required module names and system connections.'
    return ''


def scheduling_blocker(team, context, current):
    project = project_for(team, context)
    if project and current and current.section_round_id == latest(project).pk and not shared_clearance(latest(project)):
        return 'Confirm the shared system titles and accept their current papers before scheduling.'
    blocker = module_blocker(team, context, current)
    if blocker:
        return blocker
    project = project_for(team, context)
    if not project:
        return ''
    round = latest(project)
    if not shared_clearance(round):
        return 'Confirm the shared system titles and accept their current papers before scheduling.'
    # Retain already scheduled/historical approvals; acknowledgment gates new slots.
    if current and current.schedule_id and current.schedule.status != 'cancelled':
        return ''
    from repository.title_workflow import enabled
    if enabled(round):
        return ''
    from .acknowledgments import acknowledged, required_faculty_id
    if not acknowledged(round, required_faculty_id(team, project)):
        return 'The team’s assigned adviser/instructor must review and acknowledge the current shared system proposals before scheduling.'
    return ''


def can_edit_module_titles(user, team, context, current):
    project = project_for(team, context)
    if not project:
        return True
    if user is None:
        return False
    faculty = can_manage(user, project) or (getattr(user, 'role', '') == 'faculty' and team.adviser_id == user.pk)
    if all(c.get('faculty_confirmed') for c in current.concepts) and not faculty:
        return False
    return faculty or (getattr(user, 'role', '') == 'student' and team.leader_id == user.pk)


def module_title_metadata(user, team, context):
    project = project_for(team, context)
    confirmed = bool(project and user and (can_manage(user, project) or (
        getattr(user, 'role', '') == 'faculty' and team.adviser_id == user.pk)))
    return {'faculty_confirmed': confirmed} if project else {}


@transaction.atomic
def save_system_titles(project, actor, titles, *, confirm_key=None):
    require_active(project)
    round = locked_round(project)
    editable(round)
    from repository.title_workflow import enabled as title_first
    if title_first(round):
        raise ValidationError('Use Submit system title or the assigned reviewer title-review actions.')
    faculty = can_manage(actor, project) or is_reviewer(actor, project)
    if not faculty and not is_pm(actor, project):
        raise PermissionError('Only the designated project manager can propose names; faculty confirms official names.')
    keys = round_keys(round)
    if confirm_key is not None:
        if not faculty:
            raise PermissionError('Only assigned faculty can confirm a system name.')
        if confirm_key not in keys:
            raise ValidationError('Choose a system from the current proposal round.')
        keys = [confirm_key]
    if not isinstance(titles, list) or len(titles) != len(keys) or {c.get('key') for c in titles if isinstance(c, dict)} != set(keys):
        raise ValidationError(f'Enter one title for each of the {len(keys)} shared system proposals.')
    keyed = {c['key']: c for c in titles}
    changed = False
    changed_keys = set()
    for concept in round.systems.all():
        if concept.key not in keyed:
            continue
        title = keyed[concept.key].get('title', '')
        if not isinstance(title, str) or not title.strip() or len(title.strip()) > 255:
            raise ValidationError('Every system proposal needs a title of up to 255 characters.')
        if concept.confirmed and not faculty and title.strip() != concept.title:
            raise PermissionError('A faculty-confirmed system name can only be changed by assigned faculty.')
        if ((concept.title, concept.confirmed) != (title.strip(), faculty or concept.confirmed)
                or concept.title_review.get('state') == 'changes_requested'):
            if concept.title != title.strip():
                if concept.title.strip():
                    changed_keys.add(concept.key)
                # Acceptance belongs to the reviewed title and file version.
                for paper in concept.papers.filter(is_current=True, status='accepted'):
                    audit(actor, 'paper_review_invalidated', paper, reason='System title changed',
                        previous_title=concept.title, title=title.strip(),
                        reviewed_by=paper.reviewed_by_id,
                        reviewed_at=paper.reviewed_at.isoformat() if paper.reviewed_at else None)
                    paper.status, paper.reviewed_by, paper.reviewed_at = 'pending', None, None
                    paper.save(update_fields=['status', 'reviewed_by', 'reviewed_at'])
            concept.title, concept.confirmed = title.strip(), faculty or concept.confirmed
            if concept.title_review:
                from repository import title_workflow
                concept.title_review = title_workflow.new_review(concept.title_review, concept.title, {}, actor)
                if faculty:
                    concept.title_review.update(state='accepted', reviewed_by=actor.pk,
                        reviewed_at=timezone.now().isoformat())
            concept.save(update_fields=['title', 'confirmed', 'title_review'])
            changed = True
    if changed_keys:
        from .shared_deliverables import invalidate_title_reviews
        invalidate_title_reviews(round, changed_keys, actor)
    if changed:
        invalidate(round, modules=bool(changed_keys))
        if changed_keys:
            for module_round in round.module_rounds.filter(schedule__isnull=True):
                for module in module_round.concepts:
                    if module['key'] in changed_keys:
                        module['faculty_confirmed'] = False
                        module.pop('faculty_confirmed_by', None)
                        module.pop('faculty_confirmed_at', None)
                module_round.save(update_fields=['concepts'])
    audit(actor, 'system_names_saved', round, systems=list(round.systems.values('key', 'title', 'confirmed')))


@transaction.atomic
def confirm_system_title(project, actor, key, title=None):
    """Confirm one current proposal without approving its neighbours or files."""
    current = locked_round(project)
    concept = current.systems.filter(key=key).first() if current else None
    if not concept:
        raise ValidationError('Choose a system from the current proposal round.')
    save_system_titles(project, actor, [{'key': key, 'title': concept.title if title is None else title}],
                       confirm_key=key)


@transaction.atomic
def upload(project, actor, key, file, *, purpose='proposal'):
    require_active(project)
    round = locked_round(project)
    if getattr(actor, 'role', None) == 'student':
        from grading.grades.student_visibility import require_student_release
        for link in active_links(project).filter(team__memberships__student=actor):
            require_student_release(actor, link.team, project.context)
    if purpose not in ('proposal', 'final'):
        raise ValidationError('Choose a proposal or approved concept paper.')
    if purpose == 'final':
        from repository.deliverables.concept_completion import post_defense_state
        link = active_links(project).first()
        state = post_defense_state(link.team, project.context) if link else None
        if not state or not state['unlocked'] or key != round.selected_key:
            raise ValidationError((state or {}).get('reason') or 'Upload the selected system paper after the section defense is complete.')
    else:
        editable(round)
    if not is_pm(actor, project):
        raise PermissionError('The assigned project manager submits the shared section papers.')
    if file is None or Path(file.name).suffix.lower() != '.pdf' or file.size > 25 * 1024 * 1024:
        raise ValidationError('Upload a PDF concept paper of up to 25 MB.')
    header = file.read(5)
    file.seek(0)
    if header != b'%PDF-':
        raise ValidationError('The uploaded file must contain a PDF document.')
    concept = round.systems.filter(key=key).first()
    if not concept:
        raise ValidationError('Choose a system proposal in this section round.')
    prior = concept.papers.filter(purpose=purpose, is_current=True).first()
    from repository.title_workflow import system_guard
    title_context = system_guard(concept) if purpose == 'proposal' else {}
    if prior and prior.status == 'accepted':
        raise ValidationError('Ask the reviewer to request corrections before replacing an accepted paper.')
    revision = (concept.papers.filter(purpose=purpose).order_by('-revision').values_list('revision', flat=True).first() or 0) + 1
    repository_name = Path(file.name).name
    if purpose == 'final':
        from . import shared_deliverables
        profile = shared_deliverables.for_round(round)
        if profile:
            definition = next((d for d in profile['definitions'] if d.get('legacy_purpose') == 'final'),
                {'deliverable_type': 'post', 'label': 'Approved concept paper', 'file_format': 'pdf'})
            repository_name = shared_deliverables.archive_file_name(profile, definition, repository_name)
            file.name = repository_name
    concept.papers.filter(purpose=purpose, is_current=True).update(is_current=False)
    row = SectionConceptPaper.objects.create(concept=concept, purpose=purpose, file=file, file_name=repository_name,
        revision=revision, uploaded_by=actor, title_review_context=title_context)
    if purpose == 'proposal':
        invalidate(round)
    audit(actor, 'paper_uploaded', row, round_id=round.pk, key=key, revision=revision, purpose=purpose)
    return row


@transaction.atomic
def review(project, actor, paper_id, status, feedback='', revision_scope='paper'):
    require_active(project)
    round = locked_round(project)
    row = SectionConceptPaper.objects.filter(pk=paper_id, concept__round=round, is_current=True).first()
    if not row:
        raise ValidationError('Review the current paper version from this section round.')
    if row.purpose == 'final':
        from repository.deliverables.concept_completion import post_defense_state
        link = active_links(project).first()
        state = post_defense_state(link.team, project.context) if link else None
        if not state or not state['unlocked'] or row.concept.key != round.selected_key:
            raise ValidationError((state or {}).get('reason') or 'Review the final paper for the selected system.')
        if row.status == 'accepted':
            raise ValidationError('This final paper is already archived.')
    else:
        editable(round)
    if not is_reviewer(actor, project):
        raise PermissionError('Only the designated system reviewer can accept these papers.')
    if status not in ('accepted', 'rejected') or not isinstance(feedback, str) or len(feedback) > 5000:
        raise ValidationError('Choose acceptance or corrections and enter valid feedback.')
    if status == 'rejected' and not feedback.strip():
        raise ValidationError('Explain the requested corrections.')
    if status == 'accepted' and row.purpose == 'proposal':
        from repository.title_workflow import system_guard, file_acceptance
        file_acceptance(row, system_guard(row.concept, accepting=True))
    if status == 'rejected' and row.purpose == 'proposal':
        from repository import title_workflow
        if title_workflow.enabled(round):
            title_workflow.revise_file(round, row.concept.key, actor, feedback, row, revision_scope, 'legacy')
    row.status, row.feedback = status, feedback.strip()
    row.reviewed_by, row.reviewed_at = actor, timezone.now()
    row.save(update_fields=['status', 'feedback', 'reviewed_by', 'reviewed_at'])
    if row.purpose == 'proposal':
        invalidate(round)
    elif status == 'accepted' and round.verdict == 'approved_with_revisions' and not round.revisions_cleared_at:
        from .shared_deliverables import round_complete
        if round_complete(round, 'post'):
            clear_revisions(project, actor, feedback.strip() or 'Accepted the approved shared system concept paper and verified the required corrections.')
    audit(actor, 'paper_reviewed', row, status=status, feedback=feedback)


@transaction.atomic
def clear_revisions(project, actor, remarks):
    require_active(project)
    round = locked_round(project)
    if not is_reviewer(actor, project):
        raise PermissionError('Only the designated system reviewer can clear shared system revisions.')
    if not correcting(round, round.selected_key):
        raise ValidationError('This system has no outstanding shared revision clearance.')
    if not isinstance(remarks, str) or not remarks.strip() or len(remarks) > 5000:
        raise ValidationError('Record how the panel’s shared system revisions were satisfied.')
    paper = SectionConceptPaper.objects.filter(concept__round=round, concept__key=round.selected_key, purpose='final',
        is_current=True, status='accepted').first()
    from .shared_deliverables import round_complete
    if not round_complete(round, 'post'):
        raise ValidationError('Review and accept all required shared post-defense documents first.')
    from student_teams.models import StudentTeam
    # A concurrent module verdict locks its team before reading shared clearance.
    # Lock participants before reading their grades to avoid applying stale outcomes.
    list(StudentTeam.objects.select_for_update().filter(pk__in=active_links(project).values('team_id')).order_by('pk'))
    round.revisions_cleared_by, round.revisions_cleared_at = actor, timezone.now()
    round.revision_notes, round.endorsement_snapshot = remarks.strip(), snapshot(round)
    round.endorsed_at, round.endorsed_by = round.revisions_cleared_at, actor
    round.save(update_fields=['revisions_cleared_by', 'revisions_cleared_at', 'revision_notes',
        'endorsement_snapshot', 'endorsed_at', 'endorsed_by'])
    from grading.grades.services import _apply_team_result_from_grade, maybe_auto_finalize_passed_grade
    for schedule in round.schedules.all():
        grade = schedule.grade_records.first()
        if grade:
            _apply_team_result_from_grade(grade)
            maybe_auto_finalize_passed_grade(grade, user=actor)
    audit(actor, 'shared_revisions_cleared', round, remarks=remarks, paper_id=paper.pk if paper else None)


_ROUND_NOT_LOADED = object()


def module_pass_allowed(grade):
    if not grade.schedule_id:
        return True
    # Bulk readers (curriculum analytics) attach the round in one query to avoid
    # a query per grade; every other caller loads it here as before.
    current = getattr(grade, '_section_concept_round', _ROUND_NOT_LOADED)
    if current is _ROUND_NOT_LOADED:
        from repository.deliverables.models import ConceptRound
        current = ConceptRound.objects.filter(schedule_id=grade.schedule_id,
            section_round__isnull=False).select_related('section_round').first()
    if not current:
        return True
    shared = current.section_round
    return bool(shared.selected_key and (shared.verdict == 'approved' or (
        shared.verdict == 'approved_with_revisions' and shared.revisions_cleared_at)))


def completion_blocker(context, semester):
    from repository.deliverables.concepts import latest_round
    for project in SectionConceptProject.objects.filter(**context_fields(context), section__semester=semester):
        links = list(active_links(project))
        if not links:
            continue
        round = latest(project)
        if not round.selected_key or (round.verdict == 'approved_with_revisions' and not round.revisions_cleared_at):
            return f'{project.section.section} still needs its shared system decision or shared revision clearance.'
        for link in links:
            from repository.deliverables.services import latest_stage_grade
            from grading.grades.stage_closure import eligible_failure
            grade = latest_stage_grade(link.team, context.label)
            if grade and (grade.closed_as_failed or eligible_failure(grade)):
                continue
            current = latest_round(link.team, context)
            if not current or current.verdict not in ('approved', 'approved_with_revisions', 'failed', 'project_rejected'):
                return f'{link.team.name} still needs its corresponding module hearing outcome.'
    return ''


@transaction.atomic
def endorse(project, actor):
    # Compatibility for older clients; new clients use automatic clearance.
    require_active(project)
    round = locked_round(project)
    editable(round)
    if not is_reviewer(actor, project):
        raise PermissionError('Only the designated system reviewer can endorse the section papers.')
    if round.systems.exclude(confirmed=True).exists() or round.systems.filter(title='').exists():
        raise ValidationError('Faculty must confirm all required system names before endorsement.')
    if SectionConceptPaper.objects.filter(concept__round=round, purpose='proposal', is_current=True, status='accepted').count() != len(round_keys(round)):
        raise ValidationError('Accept all required current system concept papers before endorsement.')
    round.endorsed_by, round.endorsed_at = actor, timezone.now()
    round.endorsement_snapshot = snapshot(round)
    round.save(update_fields=['endorsed_by', 'endorsed_at', 'endorsement_snapshot'])
    audit(actor, 'endorsed', round, snapshot=round.endorsement_snapshot)


@transaction.atomic
def confirm_modules(project, actor, team_id, titles):
    from repository.deliverables.concepts import save_titles
    link = active_links(project).filter(team_id=team_id).first()
    if not link or not (can_manage(actor, project) or (
            getattr(actor, 'role', '') == 'faculty' and link.team.adviser_id == actor.pk)):
        raise PermissionError('Only the assigned section faculty or this team’s adviser can confirm its modules.')
    require_active(project)
    save_titles(link.team, project.context, titles, actor=actor)
    audit(actor, 'module_names_confirmed', project, team_id=team_id)


def available_schedules(round):
    from defense.scheduler.models import DefenseSchedule
    # A schedule owns one module round; old attempts never substitute for a new attempt.
    return DefenseSchedule.objects.filter(concept_round__section_round=round).exclude(status='cancelled').select_related('team')


@transaction.atomic
def schedule_hearing(project, actor, schedule_ids):
    require_active(project)
    if not (can_manage(actor, project) or decision_allowed(latest(project), actor)):
        raise PermissionError('Only assigned faculty or the scoped lead can assemble this section hearing.')
    round = locked_round(project)
    if round.verdict:
        raise ValidationError('This section hearing already has a system decision.')
    if not shared_clearance(round):
        raise ValidationError('Endorse the current shared system papers before assembling the hearing.')
    if not isinstance(schedule_ids, list) or not schedule_ids or len(set(schedule_ids)) != len(schedule_ids):
        raise ValidationError('Choose exactly one current defense schedule per participating team.')
    schedules = list(available_schedules(round).select_for_update().filter(pk__in=schedule_ids).order_by('pk'))
    expected = set(active_links(project).values_list('team_id', flat=True))
    if len(schedules) != len(schedule_ids) or len(schedules) != len(expected) or {s.team_id for s in schedules} != expected:
        raise ValidationError('Include exactly one schedule for every participating team in this section round.')
    if len({s.scheduled_date for s in schedules}) != 1 or len({s.room for s in schedules}) != 1:
        raise ValidationError('Schedule the section teams on the same day and in the same room.')
    chairs = [s.panel_assignments.filter(is_chair=True).values_list('panelist_id', flat=True).first() for s in schedules]
    if not chairs[0] or len(set(chairs)) != 1:
        raise ValidationError('Assign the same faculty panel chair to all section team schedules.')
    from repository.deliverables.concepts import latest_round
    for schedule in schedules:
        current = latest_round(schedule.team, project.context)
        if not current or current.schedule_id != schedule.pk or scheduling_blocker(schedule.team, project.context, current):
            raise ValidationError('Each scheduled module set must match the current cleared section proposals.')
    round.schedules.set(schedules)
    round.chair_id = chairs[0]
    round.save(update_fields=['chair'])
    audit(actor, 'hearing_assembled', round, schedule_ids=schedule_ids, chair_id=round.chair_id)


def decision_allowed(round, actor):
    if getattr(actor, 'is_guest_panelist', False):
        return False
    if admin(actor):
        return True
    if round.project.pit_event_config_id:
        from student_teams.team_levels import normalize_year_level
        if (getattr(actor, 'role', '') == 'faculty' and getattr(actor, 'is_pit_lead', False)
                and normalize_year_level(getattr(actor, 'pit_lead_year', '')) == normalize_year_level(round.project.section.year_level)):
            return True
    schedules = list(round.schedules.all()) or list(available_schedules(round))
    expected = set(active_links(round.project).values_list('team_id', flat=True))
    return bool(getattr(actor, 'role', '') == 'faculty' and schedules and len(schedules) == len(expected)
        and {s.team_id for s in schedules} == expected and all(
        s.status != 'cancelled' and s.panel_assignments.filter(panelist=actor, is_chair=True).exists() for s in schedules))


def selection_blocker(round):
    if round.verdict:
        return 'The section system decision has already been recorded.'
    linked_schedules = list(round.schedules.all())
    # The decision operation assembles an unstarted hearing from the captured
    # module schedules. Its read-only preflight must consider that same set;
    # requiring persisted links here hides the action that would create them.
    schedules = linked_schedules or list(available_schedules(round))
    expected = set(active_links(round.project).values_list('team_id', flat=True))
    if not schedules or len(schedules) != len(expected) or {s.team_id for s in schedules} != expected:
        return 'Every participating team needs a current defense schedule for this shared-system round.'
    chairs = [s.panel_assignments.filter(is_chair=True).values_list('panelist_id', flat=True).first() for s in schedules]
    if not chairs[0] or len(set(chairs)) != 1:
        return 'Assign the same current faculty chair to every participating team.'
    if len({s.scheduled_date for s in schedules}) != 1 or len({s.room for s in schedules}) != 1:
        return 'The participating schedules must share the hearing date and room.'
    if not shared_clearance(round):
        return 'Confirm and accept the current shared proposals before the hearing.'
    from defense.scheduler.panelist_evaluation import grading_unavailable_reason, roster_unavailable_reason
    from repository.deliverables.concepts import latest_round
    for schedule in schedules:
        current = latest_round(schedule.team, round.project.context)
        if not current or current.schedule_id != schedule.pk or current.section_round_id != round.pk:
            return 'A participating team has a different current defense attempt. Reassemble the hearing.'
        if not linked_schedules:
            reason = scheduling_blocker(schedule.team, round.project.context, current)
            if reason:
                return f'{schedule.team.name}: {reason}'
        if schedule.project_version != schedule.team.project_version or schedule.semester_id != round.project.section.semester_id:
            return 'A participating schedule belongs to a different project or academic period.'
        if roster_unavailable_reason(schedule):
            return 'Correct the assigned panel roster before starting the shared presentation.'
        grade = schedule.grade_records.first()
        reason = grading_unavailable_reason(schedule, grade)
        if reason:
            return f'{schedule.team.name}: {reason}'
    return ''


@transaction.atomic
def start_presentation(project, actor):
    require_active(project)
    round = locked_round(project)
    if not decision_allowed(round, actor):
        raise PermissionError('Only the current section chair or authorized Lead/admin can start this hearing.')
    if not round.schedules.exists():
        schedule_hearing(project, actor, list(available_schedules(round).values_list('pk', flat=True)))
        round.refresh_from_db()
    blocker = selection_blocker(round)
    if blocker:
        raise ValidationError(blocker)
    if not round.presentation_started_at:
        round.presentation_started_at, round.presentation_started_by = timezone.now(), actor
        round.chair_id = round.schedules.first().panel_assignments.filter(is_chair=True).values_list('panelist_id', flat=True).first()
        round.save(update_fields=['presentation_started_at', 'presentation_started_by', 'chair'])
        audit(actor, 'presentation_started', round)
    return round


@transaction.atomic
def decide(project, actor, decisions, verdict, remarks, *, team_outcomes=None):
    require_active(project)
    round = locked_round(project)
    if not decision_allowed(round, actor):
        raise PermissionError('Only the assigned PIT Lead or Panel Chair can select a PIT system; Capstone uses the common panel chair. Administrators may manage either scope.')
    if round.verdict:
        raise ValidationError('The section system decision has already been recorded.')
    expected = set(active_links(project).values_list('team_id', flat=True))
    from student_teams.models import StudentTeam
    # Match submissions and stage closure: teams before their schedules.
    list(StudentTeam.objects.select_for_update().filter(pk__in=expected).order_by('pk'))
    if not round.presentation_started_at:
        start_presentation(project, actor)
        round.refresh_from_db()
    schedules = list(round.schedules.select_for_update().exclude(status='cancelled').order_by('pk'))
    if not schedules or len(schedules) != len(expected) or {s.team_id for s in schedules} != expected:
        raise ValidationError('Assemble a current hearing containing all participating section teams first.')
    if not shared_clearance(round):
        raise ValidationError('The shared papers are not cleared. Review the current titles and papers first.')
    from defense.scheduler.panelist_evaluation import assessment_unavailable_reason
    from grading.grades.services import GradeContextService
    candidates = {}
    for schedule in schedules:
        grade, _, _ = GradeContextService.get_or_create_for_schedule(schedule)
        reason = assessment_unavailable_reason(schedule, grade, action='recording the module outcome')
        if reason and verdict == 'for_redefense':
            raise ValidationError(f'{schedule.team.name}: {reason}')
        candidates[schedule.team_id] = (schedule, grade, reason)
    from repository.deliverables.pit_decisions import review_token
    from repository.deliverables.concepts import latest_round
    outcomes = team_outcomes or []
    if not isinstance(outcomes, list) or len({o.get('team_id') for o in outcomes if isinstance(o, dict)}) != len(outcomes):
        raise ValidationError('Record each already-presented team outcome once.')
    for item in outcomes:
        if not isinstance(item, dict) or item.get('team_id') not in candidates:
            raise ValidationError('Choose a current participating team for each module outcome.')
        schedule, grade, reason = candidates[item['team_id']]
        from grading.grades.outcome_rules import automatic_outcomes
        if automatic_outcomes(schedule):
            raise ValidationError('Module outcomes are automatic for this hearing. Record only the section system choice.')
        current = latest_round(schedule.team, project.context)
        if reason or current.verdict:
            raise ValidationError(f'{schedule.team.name}: {reason or "A module outcome is already recorded."}')
        if item.get('review_token') != review_token(current):
            raise ValidationError('The module papers or assessment changed. Refresh the section hearing.')
        if item.get('verdict') not in ('approved', 'approved_with_revisions'):
            raise ValidationError('Approve the assessed module or record its required revisions. Other outcomes stay in team grading.')
        if not isinstance(item.get('remarks', ''), str) or len(item.get('remarks', '')) > 5000:
            raise ValidationError('Enter valid module feedback.')
    if verdict not in ('approved', 'approved_with_revisions', 'for_redefense'):
        raise ValidationError('Approve one system or request a new section concept hearing.')
    if not isinstance(remarks, str) or len(remarks) > 5000 or (verdict != 'approved' and not remarks.strip()):
        raise ValidationError('Record the required changes or reason for another hearing.')
    from repository.deliverables.concepts import validate_decisions
    candidate = type('SystemSet', (), {'concepts': [{'key': s.key, 'title': s.title} for s in round.systems.all()]})()
    systems, replacement, selected = validate_decisions(candidate, decisions, verdict, False)
    if verdict == 'for_redefense' and not all(s['decision'] == 'rejected' for s in systems):
        raise ValidationError('Reject all system proposals to request a replacement section set.')
    for item in systems:
        round.systems.filter(key=item['key']).update(decision=item['decision'], remarks=item['remarks'])
    round.verdict, round.remarks = verdict, remarks.strip()
    round.selected_key = selected[0]['key'] if selected else ''
    round.decided_by, round.decided_at = actor, timezone.now()
    round.decision_snapshot = {**snapshot(round), 'systems': systems,
        'teams': list(active_links(project).values('team_id', 'project_version')),
        'schedule_ids': [s.pk for s in schedules]}
    round.save()
    if round.selected_key and verdict in ('approved', 'approved_with_revisions'):
        from repository.deliverables.concepts import latest_round as team_latest_round
        selected_titles = {}
        for link in active_links(project):
            team = link.team
            current = team_latest_round(team, project.context)
            if current and current.concepts:
                module = next((c for c in current.concepts if c.get('key') == round.selected_key), None)
                if module and module.get('title'):
                    selected_titles[team.pk] = module['title']
                    team.project_title = module['title']
                    team.project_pending = False
                    team.save(update_fields=['project_title', 'project_pending', 'updated_at'])
        for s in schedules:
            grade = s.grade_records.first()
            if grade and selected_titles.get(s.team_id):
                grade.project_title_snapshot = selected_titles[s.team_id]
                grade.save(update_fields=['project_title_snapshot', 'updated_at'])
        for item in outcomes:
            schedule, grade, _ = candidates[item['team_id']]
            module_verdict, notes = item['verdict'], item.get('remarks', '').strip()
            module_decisions = [{'key': key, 'decision': module_verdict if key == round.selected_key else 'not_selected',
                'remarks': notes if key == round.selected_key else ''} for key in round_keys(round)]
            from grading.grades.outcome_rules import automatic_outcomes
            if project.pit_event_config_id and not automatic_outcomes(grade.schedule):
                from repository.deliverables.pit_decisions import record_decision
                current = team_latest_round(schedule.team, project.context)
                record_decision(schedule.team, project.context, actor, module_decisions,
                    token=review_token(current), reason=notes, module_review=True)
            else:
                from grading.grades.defense_workflow import record_verdict
                from grading.grades.outcome_rules import automatic_outcomes
                if not automatic_outcomes(grade.schedule):
                    record_verdict(grade, actor=actor, verdict=module_verdict, remarks=notes, concept_decisions=module_decisions)
    if verdict == 'for_redefense':
        # Apply the ordinary per-team re-defense machinery so assessments and evidence
        # retain their established lifecycle; the system decision never creates passes.
        from grading.grades.defense_workflow import record_verdict
        for schedule in schedules:
            grade = schedule.grade_records.first()
            decisions = [{'key': key, 'decision': 'rejected', 'remarks': remarks, 'next_action': 'replace'} for key in round_keys(round)]
            from grading.grades.outcome_rules import automatic_outcomes
            if automatic_outcomes(grade.schedule):
                from grading.grades.automatic_outcomes import resolve_outcome
                resolve_outcome(grade)
            elif project.pit_event_config_id:
                from repository.deliverables.pit_decisions import record_decision, review_token
                current = schedule.concept_round
                record_decision(schedule.team, project.context, actor, decisions,
                                token=review_token(current), reason=remarks, module_review=True)
            else:
                from grading.grades.outcome_rules import automatic_outcomes
                if automatic_outcomes(grade.schedule):
                    from grading.grades.automatic_outcomes import resolve_outcome
                    resolve_outcome(grade)
                else:
                    record_verdict(grade, actor=actor, verdict='for_redefense', remarks=remarks,
                        concept_decisions=decisions, replacement_concepts_required=True)
        next_round = SectionConceptRound.objects.create(project=project, number=round.number + 1, title_workflow_version=round.title_workflow_version)
        SectionSystemConcept.objects.bulk_create([SectionSystemConcept(round=next_round, key=key) for key in round_keys(round)])
        for module_round in round.module_rounds.filter(schedule__isnull=True):
            module_round.section_round = next_round
            module_round.policy_snapshot = {**module_round.policy_snapshot, 'section_round_id': next_round.pk,
                'system_concepts': list(next_round.systems.values('id', 'key', 'title'))}
            module_round.save(update_fields=['section_round', 'policy_snapshot'])
    if round.selected_key:
        from grading.grades.automatic_outcomes import resolve_outcome
        for schedule in schedules:
            grade = schedule.grade_records.first()
            if grade:
                resolve_outcome(grade)
    audit(actor, 'system_decided', round, verdict=verdict, selected_key=round.selected_key, remarks=remarks)


def validate_module_decision(grade, current, concepts, *, outcome=None):
    if not current.section_round_id:
        return
    round = current.section_round
    if (outcome if outcome is not None else grade.verdict) == 'for_redefense' and round.verdict == 'for_redefense':
        return
    if not round.selected_key:
        raise ValidationError('The section panel chair must select the shared system before module decisions.')
    for c in concepts:
        if c.get('decision') in ('approved', 'approved_with_revisions') and c['key'] != round.selected_key:
            raise ValidationError('Approve only the module linked to the section’s selected system.')


@transaction.atomic
def reassign(project, actor, manager_id, reviewer_id):
    require_active(project)
    if not can_manage(actor, project):
        raise PermissionError('Only assigned section faculty or the scoped lead can reassign responsibilities.')
    from student_teams.formation_access import is_manager
    from user_management.academic_records.models import StudentAcademicRecord
    from user_management.models import SectionInstructorAssignment
    SectionConceptProject.objects.select_for_update().get(pk=project.pk)
    manager = get_user_model().objects.filter(pk=manager_id, role='student', is_active=True).first()
    if project.pit_event_config_id:
        from .acknowledgments import pit_instructors
        assigned = list(pit_instructors(project))
        reviewer_id = assigned[0] if len(assigned) == 1 else reviewer_id
        if reviewer_id not in assigned:
            raise ValidationError('Assign an active instructor for this section before reassigning its shared review.')
    reviewer = get_user_model().objects.filter(pk=reviewer_id, role='faculty', is_active=True).first()
    if not manager or not StudentAcademicRecord.objects.filter(student=manager,
        semester_id=project.section.semester_id, section=project.section.section,
        year_level=project.section.year_level).exists():
        raise ValidationError('Choose an enrolled student project manager from this section.')
    if not reviewer or (not is_manager(actor) and not SectionInstructorAssignment.objects.filter(faculty=reviewer,
            semester_id=project.section.semester_id, year_level=project.section.year_level,
            section=project.section.section, is_active=True).exists()):
        raise ValidationError('Choose an assigned faculty reviewer for the section.')
    previous = {'project_manager_id': project.project_manager_id, 'reviewer_id': project.reviewer_id}
    project.project_manager, project.reviewer = manager, reviewer
    project.save(update_fields=['project_manager', 'reviewer'])
    audit(actor, 'responsibilities_reassigned', project, before=previous,
          project_manager_id=manager.pk, reviewer_id=reviewer.pk)


def _manager_task_action(project, hearing, user):
    """Use the same title and upload capabilities as Integration's controls."""
    if project.project_manager_id != user.pk:
        return {}
    from repository import title_workflow
    from . import shared_deliverables
    editable = not hearing.verdict and not hearing.module_rounds.filter(
        schedule__isnull=False).exclude(schedule__status='cancelled').exists()
    needs_title = False
    for system in hearing.systems.all():
        item = {'title': system.title, 'title_review': system.title_review}
        if not title_workflow.enabled(hearing):
            item['title_review'] = title_workflow.legacy_review(item, saved=True, confirmed=system.confirmed)
        review = title_workflow.present(item, can_submit=True, editable=editable,
            assigned=project.title_mode == 'faculty_provided')
        needs_title |= review['can_submit']
    profile = shared_deliverables.for_round(hearing)
    requirements = shared_deliverables.payload(profile, user)['requirements'] if profile else []
    needs_files = any(
        document.get('can_upload') and (
            document.get('file', {}).get('status') == 'rejected' if document.get('file')
            else requirement.get('required') and document.get('required', True))
        for requirement in requirements for document in requirement['documents'])
    return {'needs_title': bool(needs_title), 'needs_files': bool(needs_files),
            'requires_action': bool(needs_title or needs_files)}


def task_payload(user):
    if getattr(user, 'is_guest_panelist', False):
        return []
    tasks = []
    from django.db.models import Exists, OuterRef
    from user_management.models import SectionInstructorAssignment
    assigned = SectionInstructorAssignment.objects.filter(faculty=user, is_active=True,
        semester_id=OuterRef('section__semester_id'), section=OuterRef('section__section'),
        year_level=OuterRef('section__year_level'))
    projects = SectionConceptProject.objects.filter(section__semester__is_active=True).annotate(
        _assigned_instructor=Exists(assigned)).filter(
            Q(project_manager=user) | Q(reviewer=user) | Q(team_links__team__adviser=user) |
            Q(pit_event_config__isnull=False, _assigned_instructor=True)).select_related(
                'section__semester', 'project_manager', 'reviewer', 'pit_event_config', 'defense_stage').distinct()
    for project in projects:
        if not can_read(user, project) or not writable(project) or not active_links(project).exists():
            continue
        round = latest(project)
        from .acknowledgments import can_acknowledge, acknowledged
        faculty_member = can_acknowledge(user, project)
        acknowledgment_pending = faculty_member and not acknowledged(round, user.pk)
        if not round.verdict and shared_clearance(round) and not acknowledgment_pending:
            continue
        if round.verdict in ('approved', 'approved_with_revisions'):
            from repository.deliverables.concept_completion import post_defense_state, shared_final_complete
            link = active_links(project).first()
            access = post_defense_state(link.team, project.context)
            if shared_final_complete(round):
                continue
            manager = project.project_manager_id == user.pk
            reviewer = getattr(user, 'role', '') == 'faculty' and is_reviewer(user, project)
            if manager or reviewer:
                tasks.append({'project_id': project.pk, 'section': project.section.section,
                    'stage_label': project.context.label, 'round': round.number,
                    'role': 'project_manager' if manager else 'reviewer',
                    'title': 'Submit shared post-defense documents' if manager else 'Review shared post-defense documents',
                    'status': 'final_paper_pending' if access['unlocked'] else 'section_defense_pending',
                    'status_label': 'Final paper pending' if access['unlocked'] else 'Waiting for section defense completion',
                    **_manager_task_action(project, round, user)})
            continue
        manager = project.project_manager_id == user.pk
        reviewer = getattr(user, 'role', '') == 'faculty' and is_reviewer(user, project)
        if manager or reviewer or acknowledgment_pending:
            state = snapshot(round)
            from .shared_deliverables import round_complete
            statuses = [paper['status'] for paper in state['shared_documents']]
            status = ('awaiting_shared_acknowledgment' if shared_clearance(round) and acknowledgment_pending else
                'shared_revisions_pending' if round.verdict == 'approved_with_revisions' else
                'papers_missing' if not round_complete(round, accepted=None) else 'corrections_requested' if 'rejected' in statuses else
                'awaiting_faculty_review' if 'pending' in statuses else
                'awaiting_name_confirmation' if not all(c['confirmed'] for c in state['systems']) else
                'cleared')
            tasks.append({'project_id': project.pk, 'section': project.section.section,
                'stage_label': project.context.label, 'round': round.number,
                'role': 'project_manager' if manager else 'reviewer' if reviewer else 'adviser',
                'title': (('Submit revised shared system paper' if manager else 'Review and clear shared system revisions')
                    if round.verdict == 'approved_with_revisions' else
                    'Submit configured shared system documents' if manager else
                    'Review and acknowledge shared system alignment' if acknowledgment_pending and not reviewer else
                    'Confirm system names and review shared documents'),
                'status': status, 'status_label': status.replace('_', ' '),
                **_manager_task_action(project, round, user)})
    return tasks


def payload(project, actor):
    from .selection_corrections import payload as correction_payload
    from repository.deliverables.concepts import latest_round
    from repository.deliverables.pit_decisions import decision_payload as pit_decision_payload
    round = latest(project)
    context = project.context
    can_write = writable(project)
    from repository.deliverables.concept_completion import post_defense_state, shared_final_complete
    participant = active_links(project).first()
    post_access = (post_defense_state(participant.team, context) if participant else None) or {'unlocked': False, 'reason': 'No active concept hearing.'}
    editable_now = not round.verdict and not round.module_rounds.filter(schedule__isnull=False).exclude(
        schedule__status='cancelled').exists() and can_write
    systems = []
    for concept in sorted(round.systems.prefetch_related('papers'), key=lambda s: int(s.key[1:])):
        all_papers = list(concept.papers.all())
        papers = [p for p in all_papers if p.purpose == 'proposal']
        final_papers = [p for p in all_papers if p.purpose == 'final']
        current_final = next((p for p in final_papers if p.is_current), None)
        current_paper = next((p for p in papers if p.is_current), None)
        systems.append({'id': concept.pk, 'key': concept.key, 'title': concept.title,
            'confirmed': concept.confirmed, 'decision': concept.decision, 'remarks': concept.remarks,
            'can_upload': bool(can_write and is_pm(actor, project) and editable_now and (not current_paper or current_paper.status != 'accepted')),
            'can_review': can_write and is_reviewer(actor, project) and editable_now,
            'can_upload_final': bool(can_write and post_access['unlocked'] and concept.key == round.selected_key
                and is_pm(actor, project) and (not current_final or current_final.status != 'accepted')),
            'can_review_final': bool(can_write and post_access['unlocked'] and concept.key == round.selected_key
                and is_reviewer(actor, project) and current_final and current_final.status != 'accepted'),
            'final_papers': [{'id': p.pk, 'file_name': p.file_name, 'revision': p.revision, 'purpose': p.purpose,
                'is_current': p.is_current, 'status': p.status, 'feedback': p.feedback,
                'file_url': f'/api/repository/section-concepts/{project.pk}/papers/{p.pk}/'} for p in sorted(final_papers, key=lambda p: p.revision, reverse=True)],
            'papers': [{'id': p.pk, 'file_name': p.file_name, 'revision': p.revision,
                'is_current': p.is_current, 'status': p.status, 'feedback': p.feedback,
                'file_url': f'/api/repository/section-concepts/{project.pk}/papers/{p.pk}/'}
                for p in sorted(papers, key=lambda p: p.revision, reverse=True)]})
    teams = []
    for link in active_links(project):
        current = latest_round(link.team, context)
        from student_teams.concept_policy import initial_concepts
        concepts = deepcopy(current.concepts) if current else initial_concepts(policy_for(link.team, context))
        from repository.deliverables.services import get_deliverable_definitions_for_team
        from repository.deliverables.models import DeliverableSubmission
        from repository.deliverables.documents import slots_for, file_payload
        definitions = [d for d in get_deliverable_definitions_for_team(link.team, context.label)
            if d['required'] and d['type'] == 'pre' and
            (d.get('file_policy') or {}).get('mode') == 'concepts']
        submissions = DeliverableSubmission.objects.filter(team=link.team, stage_label=context.label,
            project_version=link.project_version,
            deliverable_id__in=[d['id'] for d in definitions]).prefetch_related('files')
        files = {(s.deliverable_id, f.slot_key): f for s in submissions for f in s.files.all() if f.is_current and f.file}
        for c in concepts:
            c['system_title'] = next((s['title'] for s in systems if s['key'] == c['key']), '')
            required = [(d['id'], slot['key']) for d in definitions for slot in slots_for(d, stage=context)
                if slot.get('required', True) and slot['key'].startswith(f'{c["key"]}:')]
            statuses = [files[key].status if key in files else 'missing' for key in required]
            c['documents_status'] = ('missing' if not statuses or 'missing' in statuses else
                'corrections_requested' if 'rejected' in statuses else
                'accepted' if all(s == 'accepted' for s in statuses) else 'pending_review')
            c['documents'] = [file_payload(files[key]) for key in required if key in files]
        selected_module = next((c for c in concepts if c['key'] == round.selected_key), None)
        pit_flags = pit_decision_payload(link.team, context, current, actor) if project.pit_event_config_id else {}
        from defense.scheduler.panelist_evaluation import assessment_unavailable_reason
        from repository.deliverables.pit_decisions import review_token as module_token
        assessment_reason = (assessment_unavailable_reason(current.schedule, current.schedule.grade_records.first(),
            action='recording the module outcome') if current and current.schedule_id else 'Schedule this team first.')
        from grading.grades.outcome_rules import automatic_outcomes
        automatic = bool(current and current.schedule_id and automatic_outcomes(current.schedule))
        module_status = ('awaiting_system_selection' if not round.selected_key else
            'another_review_required' if current and current.number > 1 and not current.schedule_id else
            'not_scheduled' if not current or not current.schedule_id else
            'revisions_cleared' if current.verdict == 'approved_with_revisions' and current.revisions_cleared_at else
            'revisions_pending' if current.verdict == 'approved_with_revisions' else
            'approved' if current.verdict == 'approved' else
            'another_review_required' if current.verdict == 'for_redefense' else 'awaiting_review')
        leader_name = (link.team.leader.get_full_name() or link.team.leader.username) if link.team.leader else ''
        members = [{'id': m.student_id, 'name': m.student.get_full_name() or m.student.username, 'is_leader': m.student_id == link.team.leader_id}
            for m in link.team.memberships.select_related('student').all()]
        teams.append({'id': link.team_id, 'name': link.team.name, 'leader_id': link.team.leader_id,
            'leader_name': leader_name, 'members': members,
            'endorsed': bool(current and current.endorsed_at),
            'concepts': concepts, 'schedule_id': current.schedule_id if current else None,
            'selection_mode': 'shared_module', 'selected_module': selected_module,
            'module_review_status': module_status,
            'can_finalize_with_selection': bool(can_write and decision_allowed(round, actor) and current
                and not current.verdict and not assessment_reason and not automatic),
            'module_assessment_reason': assessment_reason,
            'module_outcome_review_token': module_token(current),
            'verdict': current.verdict if current else '',
            'schedule_id': current.schedule_id if current else None,
            'can_issue_verdict': bool(not automatic and not project.pit_event_config_id and can_write and round.selected_key and current and current.schedule_id and not current.verdict and (
                admin(actor) or (getattr(actor, 'role', '') == 'faculty' and current.schedule.panel_assignments.filter(panelist=actor, is_chair=True).exists()))),
            **pit_flags,
            'can_confirm_names': can_write and (can_manage(actor, project) or (
                getattr(actor, 'role', '') == 'faculty' and link.team.adviser_id == actor.pk))})
    current_papers = [p for system in systems for p in system['papers'] if p['is_current']]
    progress = {'required': len(systems),
        'names_confirmed': sum(bool(s['confirmed'] and s['title'].strip()) for s in systems),
        'papers_uploaded': len(current_papers),
        'papers_accepted': sum(p['status'] == 'accepted' for p in current_papers)}
    manager_options, reviewer_options = [], []
    if can_manage(actor, project):
        from user_management.academic_records.models import StudentAcademicRecord
        from user_management.models import SectionInstructorAssignment
        from student_teams.formation_access import is_manager
        managers = get_user_model().objects.filter(role='student', is_active=True).filter(
            Q(pk__in=StudentAcademicRecord.objects.filter(semester_id=project.section.semester_id,
                section=project.section.section, year_level=project.section.year_level).values('student_id')) |
            Q(pk=project.project_manager_id))
        reviewers = get_user_model().objects.filter(role='faculty', is_active=True)
        if project.pit_event_config_id or not is_manager(actor):
            reviewers = reviewers.filter(Q(pk=project.reviewer_id) | Q(pk__in=SectionInstructorAssignment.objects.filter(
                semester_id=project.section.semester_id, section=project.section.section,
                year_level=project.section.year_level, is_active=True).values('faculty_id')))
        manager_options = [{'id': u.pk, 'name': u.get_full_name() or u.username, 'username': u.username, 'avatar': u.avatar.url if u.avatar else None} for u in managers.order_by('username')]
        reviewer_options = [{'id': u.pk, 'name': u.get_full_name() or u.username, 'username': u.username, 'avatar': u.avatar.url if u.avatar else None} for u in reviewers.order_by('username')]
    shared_review = review_summary(round, actor=actor)
    progress = shared_review['review_progress']
    reviewer = effective_reviewer(project)
    from . import shared_deliverables
    shared_profile = shared_deliverables.for_round(round)
    shared_documents = shared_deliverables.payload(shared_profile, actor) if shared_profile and actor and (
        shared_deliverables.staff_access(actor, shared_profile) or shared_deliverables.member_access(actor, shared_profile)
        or shared_deliverables.panel_access(actor, shared_profile)) else None
    from .acknowledgments import pit_instructors
    from repository import title_workflow
    by_key = {s.key: s for s in round.systems.all()}
    for system in systems:
        review = by_key[system['key']].title_review
        if not title_workflow.enabled(round):
            review = title_workflow.legacy_review({'title': system['title'], 'title_review': review},
                saved=True, confirmed=system['confirmed'])
        system['title_review'] = title_workflow.present({'title': system['title'], 'title_review': review},
            can_submit=is_pm(actor, project), can_review=is_reviewer(actor, project), editable=editable_now, assigned=project.title_mode == 'faculty_provided')
    if title_workflow.enabled(round):
        shared_review.update(acknowledged=True, can_acknowledge=False, can_review_shared_context=False)
    from defense.scheduler.progress import schedule_progress
    hearing_schedules = list(round.schedules.exclude(status='cancelled'))
    hearing_states = {schedule_progress(item, reconcile_status=False)['display_status']
                      for item in hearing_schedules}
    awaiting = {'awaiting_concept_selection', 'awaiting_verdict', 'assessed', 'done'}
    hearing_progress = ('awaiting_concept_selection' if hearing_states and hearing_states <= awaiting
                        else 'evaluating' if 'evaluating' in hearing_states
                        else next(iter(hearing_states)) if len(hearing_states) == 1 and hearing_states <= {'paused', 'postponed', 'no_show'}
                        else 'cancelled' if not hearing_schedules and round.schedules.exists()
                        else 'scheduled' if hearing_states else None)
    data = {'title_workflow_version': round.title_workflow_version, 'id': project.pk, 'section': project.section.section, 'year_level': project.section.year_level,
        'historical': not project.section.semester.is_active,
        'configured_count': context.concept_config.get('required_count', 3),
        'can_reconcile_requirements': bool(can_write and can_manage(actor, project) and not round.verdict
            and round.number == 1 and not round.module_rounds.filter(schedule__isnull=False).exists()
            and len(systems) < context.concept_config.get('required_count', 3)),
        'review_token': review_token(round), 'manager_options': manager_options, 'reviewer_options': reviewer_options,
        'can_reassign': can_write,
        'semester_id': project.section.semester_id, 'stage_label': context.label,
        'scope': 'pit' if project.pit_event_config_id else 'capstone', 'round': round.number,
        'round_id': round.pk, 'title_mode': project.title_mode,
        'project_manager_id': project.project_manager_id, 'project_manager_name': project.project_manager.get_full_name() or project.project_manager.username,
        'reviewers': review_faculty(project),
        'reviewer_id': reviewer.pk if reviewer else None, 'reviewer_name': shared_review['reviewer_name'],
        'reviewer_automatic': bool(project.pit_event_config_id and len(list(pit_instructors(project))) == 1),
        'systems': systems, 'teams': teams, 'selected_key': round.selected_key, 'verdict': round.verdict,
        'history_available': bool(actor and not getattr(actor, 'is_guest_panelist', False)),
        'selection_correction': correction_payload(round, actor),
        'remarks': round.remarks, 'endorsed': shared_review['cleared'], 'cleared': shared_review['cleared'],
        'presentation_started_at': round.presentation_started_at.isoformat() if round.presentation_started_at else None,
        'hearing_progress': hearing_progress,
        'post_unlocked': post_access['unlocked'], 'post_unavailable_reason': post_access['reason'],
        'shared_final_archived': shared_final_complete(round),
        'shared_review': shared_review, 'editable': editable_now,
        'shared_deliverables': shared_documents,
        'review_progress': progress,
        'can_endorse': False,
        'shared_revisions_pending': round.verdict == 'approved_with_revisions' and not round.revisions_cleared_at,
        'can_clear_shared_revisions': round.verdict == 'approved_with_revisions' and not round.revisions_cleared_at and (
            is_reviewer(actor, project)) and can_write,
        'can_manage': can_manage(actor, project),
        'can_edit_names': editable_now and (can_manage(actor, project) or is_reviewer(actor, project) or (
            is_pm(actor, project) and any(not s['confirmed'] for s in systems))),
        'can_upload': editable_now and is_pm(actor, project),
        'can_review': editable_now and is_reviewer(actor, project),
        'can_start_presentation': bool(not round.presentation_started_at and not round.verdict and can_write and decision_allowed(round, actor)),
        'selection_unavailable_reason': selection_blocker(round) if not round.verdict else '',
        'can_decide': bool(not round.verdict and round.presentation_started_at and decision_allowed(round, actor)
            and can_write and not selection_blocker(round)),
        'hearing_schedule_ids': [item.pk for item in hearing_schedules],
        'available_schedules': [{'id': s.pk, 'team_id': s.team_id, 'team_name': s.team.name,
            'date': str(s.scheduled_date), 'time': str(s.start_time), 'room': s.room} for s in available_schedules(round)],
        'history': [{'id': r.pk, 'round': r.number, 'verdict': r.verdict, 'selected_key': r.selected_key,
            'remarks': r.remarks, 'snapshot': r.decision_snapshot} for r in project.rounds.exclude(pk=round.pk)]}
    from grading.grades.student_visibility import student_assessment_payload
    if getattr(actor, 'role', None) == 'student':
        own_link = active_links(project).filter(team__memberships__student=actor).first()
        return student_assessment_payload(data, actor, team=own_link.team if own_link else None, stage=project.context)
    return student_assessment_payload(data, actor)
