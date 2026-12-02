"""Configuration guards include archived project versions and submission history.

Scheduling protects the stage's structure. Authored scores freeze configuration;
before then each requirement is protected independently once it has been used.
"""
from django.db.models import Q
from defensys_backend.read_projection import read_memoize


REQUIREMENT_FIELDS = (
    'deliverable_id', 'label', 'deliverable_type', 'required', 'requirement_timing',
    'deadline_hours_before', 'archive_note', 'archive_file_template', 'is_restricted',
    'is_defense_material', 'verdict_condition', 'file_format', 'file_policy',
)
DATA_REASON = 'This deliverable has submissions or recorded history and cannot be edited or deleted.'


def context_filter(context):
    return {'pit_event_config': context} if hasattr(context, 'event_name') else {'defense_stage': context}


def context_submissions(context):
    from repository.deliverables.models import DeliverableSubmission
    rows = DeliverableSubmission.all_objects.all()
    if hasattr(context, 'event_name'):
        # Older records may predate the explicit event link. Use captured archive
        # identity before the team's current enrollment when matching those rows.
        legacy = Q(pit_event_config__isnull=True, stage_label__iexact=context.event_name)
        legacy &= (Q(archive_semester=context.semester, archive_year_level=context.year_level)
                   | Q(archive_semester__isnull=True, team__semester=context.semester,
                       team__year_level=context.year_level, team__level__icontains='PIT'))
        legacy &= (Q(archive_team_level__icontains='PIT')
                   | Q(archive_team_level='', team__level__icontains='PIT'))
        return rows.filter(Q(pit_event_config=context) | legacy)
    if context.setup_semester_id:
        rows = rows.filter(Q(archive_semester_id=context.setup_semester_id)
            | Q(archive_semester__isnull=True, team__semester_id=context.setup_semester_id))
    else:
        from defense.stages.models import DefenseStage
        other_terms = DefenseStage.objects.filter(label__iexact=context.label,
            setup_semester__isnull=False).values('setup_semester_id')
        rows = rows.exclude(Q(archive_semester_id__in=other_terms)
            | Q(archive_semester__isnull=True, team__semester_id__in=other_terms))
    return rows.filter(stage_label__iexact=context.label, pit_event_config__isnull=True).filter(
        Q(archive_team_level__icontains='Capstone')
        | Q(archive_team_level='', team__level__icontains='Capstone'))


COMPLETE_STAGE_REASON = 'This stage is officially complete.'
SCORES_REASON = 'Configuration is locked because this stage has saved evaluation scores or grade history.'
DRAFT_REASON = 'Configuration is locked because an evaluator has saved draft scores.'
HISTORY_REASON = 'This stage has submissions or linked history and cannot be deleted.'
WEEKLY_REASON = 'This stage has weekly report submissions and cannot be deleted.'


def _scored_grades():
    from grading.grades.models import TeamGrade
    scored = Q(verdict__gt='') | Q(published_at__isnull=False) | ~Q(status=TeamGrade.STATUS_PENDING)
    for prefix in ('', 'student_grades__', 'attempt_history__'):
        for field in ('panel_score', 'adviser_score', 'peer_score', 'final_grade'):
            scored |= Q(**{f'{prefix}{field}__isnull': False})
    for relation in ('breakdowns', 'peer_evaluation_submissions', 'attempt_history'):
        scored |= Q(**{f'{relation}__isnull': False})
    scored |= Q(panelist_submissions__criterion_scores__isnull=False)
    scored |= Q(panelist_submissions__section_scores__isnull=False)
    return scored


def _draft_has_scores(submissions):
    return any(score.get('score') not in (None, '')
               for item in submissions if isinstance(item, dict)
               for score in [*item.get('criteria_scores', []), *item.get('section_scores', [])]
               if isinstance(score, dict))


def capstone_grade_locks(stages, semester=None):
    """Grade-configuration lock for many Capstone stages: {stage_pk: (locked, reason)}.

    No semester means structural protection across all historical uses; an
    explicit semester means only that term's weights, rubrics and scores. One
    query per kind of evidence, however many stages are checked. This is the
    single definition of the rule: grade_configuration_lock delegates here.
    """
    from defense.scheduler.models import PanelistEvaluationDraft
    from defense.stages.models import StageGradingConfig
    from grading.grades.models import TeamGrade
    stages = list(stages)
    results = {stage.pk: (False, None) for stage in stages}
    if not stages:
        return results
    configs = StageGradingConfig.objects.filter(defense_stage__in=stages, is_officially_complete=True)
    if semester is not None:
        configs = configs.filter(semester=semester)
    for stage_id in set(configs.values_list('defense_stage_id', flat=True)):
        results[stage_id] = (True, COMPLETE_STAGE_REASON)
    open_stages = [stage for stage in stages if not results[stage.pk][0]]
    if not open_stages:
        return results
    condition = Q()
    for stage in open_stages:
        legacy = Q(defense_stage__isnull=True, scope='capstone', stage_label__iexact=stage.label)
        if stage.setup_semester_id:
            legacy &= Q(semester_id=stage.setup_semester_id)
        condition |= Q(defense_stage=stage) | legacy
    grades = TeamGrade.all_objects.filter(condition)
    if semester is not None:
        grades = grades.filter(semester=semester)
    rows = set(grades.filter(_scored_grades()).order_by().values_list(
        'defense_stage_id', 'stage_label', 'semester_id').distinct())
    for stage in open_stages:
        label = stage.label.casefold()
        if any(stage_id == stage.pk or (
                stage_id is None and (row_label or '').casefold() == label
                and (not stage.setup_semester_id or term_id == stage.setup_semester_id))
                for stage_id, row_label, term_id in rows):
            results[stage.pk] = (True, SCORES_REASON)
    remaining = [stage for stage in open_stages if not results[stage.pk][0]]
    if remaining:
        drafts = PanelistEvaluationDraft.objects.filter(schedule__defense_stage__in=remaining)
        if semester is not None:
            drafts = drafts.filter(schedule__semester=semester)
        for stage_id, submissions in drafts.values_list('schedule__defense_stage_id', 'submissions'):
            if not results[stage_id][0] and _draft_has_scores(submissions):
                results[stage_id] = (True, DRAFT_REASON)
    return results


@read_memoize
def grade_configuration_lock(context, semester=None):
    from defense.scheduler.models import DefenseSchedule, PanelistEvaluationDraft
    from grading.grades.models import TeamGrade
    if not hasattr(context, 'event_name'):
        return capstone_grade_locks([context], semester)[context.pk]
    if context.is_officially_complete:
        return True, 'This PIT event is officially complete.'
    grades = TeamGrade.all_objects.filter(
        Q(pit_event_config=context) | Q(pit_event_config__isnull=True,
            semester=context.semester, scope='pit', team__year_level=context.year_level,
            stage_label__iexact=context.event_name))
    schedules = DefenseSchedule.objects.filter(semester=context.semester, scope='pit',
        team__year_level=context.year_level, event_name__iexact=context.event_name)
    if grades.filter(_scored_grades()).exists():
        return True, SCORES_REASON
    drafts = PanelistEvaluationDraft.objects.filter(schedule__in=schedules).values_list('submissions', flat=True)
    if any(_draft_has_scores(submissions) for submissions in drafts):
        return True, DRAFT_REASON
    return False, None


@read_memoize
def requirement_has_data(context, number, *, policy=None, shared=False):
    if not shared and hasattr(context, 'weekly_reporting'):
        from .weekly_reporting import WEEKLY_ID, period_for
        if number == WEEKLY_ID and context.weekly_reporting.get('enabled'):
            period = period_for(context.weekly_reporting.get('period_id'))
            if period and period.defense_stage_id == context.pk and period.reports.exists():
                return True
    from defense.shared_deliverables import shared_definitions
    from repository.deliverables.models import ConceptRound
    from repository.section_concepts.models import (
        SectionConceptProject, SectionConceptPaper, SharedDeliverableFile,
    )
    filters = context_filter(context)
    if not shared and context_submissions(context).filter(deliverable_id=number).exists():
        return True
    definitions = shared_definitions(context)
    linked = [row for row in definitions if row.get('team_deliverable_id') == number] if not shared else [
        row for row in definitions if row.get('deliverable_id') == number]
    shared_numbers = [row['deliverable_id'] for row in linked]
    if shared:
        shared_numbers.append(number)
    if shared_numbers:
        if SharedDeliverableFile.objects.filter(
                **{f'submission_set__{key}': value for key, value in filters.items()},
                deliverable_id__in=shared_numbers).exists():
            return True
        for row in linked:
            purpose = row.get('legacy_purpose')
            if purpose and SectionConceptPaper.objects.filter(
                    **{f'concept__round__project__{key}': value for key, value in filters.items()},
                    purpose=purpose).exists():
                return True
    policy = policy or {}
    if policy.get('mode') == 'concepts' or policy.get('purpose') == 'approved_concept':
        if (ConceptRound.objects.filter(**filters).exists()
                or SectionConceptProject.objects.filter(**filters).exists()):
            return True
    return False


def requirement_lock(context, row, *, shared=False):
    data = requirement_has_data(context, row['deliverable_id'], policy=row.get('file_policy'), shared=shared)
    locked, reason = grade_configuration_lock(context)
    return {'has_data': data, 'is_locked': data or locked, 'lock_reason': DATA_REASON if data else reason}


def shared_definitions_with_locks(context):
    from defense.shared_deliverables import shared_definitions
    from defense.template_files import template_metadata, template_map
    definitions, attachments = shared_definitions(context), template_map(context)
    return [{**row, **requirement_lock(context, row, shared=True),
             'template': template_metadata(context, row['deliverable_id'], shared=True,
                 definitions=definitions, attachments=attachments)} for row in definitions]


def validate_shared_changes(context, proposed):
    from django.core.exceptions import ValidationError
    from defense.shared_deliverables import shared_definitions, validate_shared_deliverables
    original = shared_definitions(context)
    normalized = validate_shared_deliverables(original, context.concept_config) or []
    proposed_by_number = {row['deliverable_id']: row for row in proposed or []}
    for row in normalized:
        if not requirement_has_data(context, row['deliverable_id'], policy=row.get('file_policy'), shared=True):
            continue
        target = proposed_by_number.get(row['deliverable_id'])
        # Display position can change when an unused requirement is removed;
        # the captured submission contract itself must stay unchanged.
        keys = set(row) | set(target or {})
        keys -= {'display_order', 'has_data', 'is_locked', 'lock_reason'}
        if target is None or any(row.get(key) != target.get(key) for key in keys):
            raise ValidationError(f'"{row["label"]}": {DATA_REASON}')


def sync_shared_requirements(context, definitions):
    """Reflect late checklist changes without rewriting any used definition/file.

    Shared upload sets capture the checklist when the first file is submitted.
    An unused sibling may still change and newly required files must reach those
    existing sets, rather than appearing only for sections that start later.
    Call only after validate_shared_changes and the grade lock have passed.
    """
    from copy import deepcopy
    from repository.section_concepts.models import SharedDeliverableSet, SectionConceptRound
    filters = context_filter(context)

    def merged(snapshot):
        used = {row['deliverable_id']: row for row in snapshot or []
                if requirement_has_data(context, row['deliverable_id'], policy=row.get('file_policy'), shared=True)}
        return [deepcopy(used.get(row['deliverable_id'], row)) for row in definitions]

    for captured in SharedDeliverableSet.objects.select_for_update().filter(**filters):
        updated = merged(captured.requirements)
        if updated != captured.requirements:
            captured.requirements = updated
            captured.save(update_fields=['requirements'])
    for hearing in SectionConceptRound.objects.select_for_update().filter(
            **{f'project__{key}': value for key, value in filters.items()}):
        updated = merged(hearing.shared_requirements_snapshot)
        if updated != hearing.shared_requirements_snapshot:
            hearing.shared_requirements_snapshot = updated
            hearing.save(update_fields=['shared_requirements_snapshot'])


def capstone_history_locks(stages, grade_locks=None):
    """Deletion/identity protection for many Capstone stages: {stage_pk: (locked, reason)}.

    ``grade_locks`` may carry an existing no-semester ``capstone_grade_locks``
    result for the same stages, to avoid recomputing it.
    """
    from repository.deliverables.models import ConceptRound
    from repository.section_concepts.models import SectionConceptProject, SharedDeliverableSet
    stages = list(stages)
    results = {}
    for stage in stages:
        if stage.weekly_reporting.get('enabled'):
            from .weekly_reporting import period_for
            period = period_for(stage.weekly_reporting.get('period_id'))
            if period and period.defense_stage_id == stage.pk and period.reports.exists():
                results[stage.pk] = (True, WEEKLY_REASON)
    open_stages = [stage for stage in stages if stage.pk not in results]
    if grade_locks is None:
        grade_locks = capstone_grade_locks(open_stages)
    for stage in open_stages:
        if grade_locks[stage.pk][0]:
            results[stage.pk] = grade_locks[stage.pk]
    open_stages = [stage for stage in open_stages if stage.pk not in results]
    linked = set()
    if open_stages:
        for model in (ConceptRound, SectionConceptProject, SharedDeliverableSet):
            linked.update(model.objects.filter(defense_stage__in=open_stages)
                          .order_by().values_list('defense_stage_id', flat=True).distinct())
    for stage in open_stages:
        locked = stage.pk in linked or context_submissions(stage).exists()
        results[stage.pk] = (True, HISTORY_REASON) if locked else (False, None)
    return results


@read_memoize
def context_history_lock(context):
    """Protect only submissions and history belonging to this context."""
    if not hasattr(context, 'event_name'):
        return capstone_history_locks([context])[context.pk]
    if hasattr(context, 'weekly_reporting') and context.weekly_reporting.get('enabled'):
        from .weekly_reporting import period_for
        period = period_for(context.weekly_reporting.get('period_id'))
        if period and period.defense_stage_id == context.pk and period.reports.exists():
            return True, WEEKLY_REASON
    from repository.deliverables.models import ConceptRound
    from repository.section_concepts.models import SectionConceptProject, SharedDeliverableSet
    locked, reason = grade_configuration_lock(context)
    if locked:
        return locked, reason
    filters = context_filter(context)
    if (context_submissions(context).exists() or ConceptRound.objects.filter(**filters).exists()
            or SectionConceptProject.objects.filter(**filters).exists()
            or SharedDeliverableSet.objects.filter(**filters).exists()):
        return True, HISTORY_REASON
    return False, None


@read_memoize
def context_deletion_lock(context):
    return context_history_lock(context)
