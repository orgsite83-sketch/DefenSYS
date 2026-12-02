"""Stage-level grade composition (Panel / Adviser / Peer) per semester."""

from academic_period_management.models import Semester
from defensys_backend.read_projection import read_memoize

from .models import (
    DEFAULT_ADVISER_WEIGHT,
    DEFAULT_PANEL_WEIGHT,
    DEFAULT_PEER_WEIGHT,
    DefenseStage,
    StageGradingConfig,
)


def default_capstone_weights():
    return {
        'panel_weight': DEFAULT_PANEL_WEIGHT,
        'adviser_weight': DEFAULT_ADVISER_WEIGHT,
        'peer_weight': DEFAULT_PEER_WEIGHT,
    }


def resolve_semester(semester_id=None):
    if semester_id:
        return Semester.objects.select_related('school_year').filter(pk=semester_id).first()
    return Semester.objects.select_related('school_year').filter(is_active=True).first()


@read_memoize
def _existing_stage_grading_config(stage_id, semester_id):
    return StageGradingConfig.objects.select_related('panel_rubric', 'adviser_rubric', 'peer_rubric').filter(
        defense_stage_id=stage_id, semester_id=semester_id).first()


def get_or_create_stage_grading_config(stage, semester, *, defaults=None):
    if stage is None or semester is None:
        return None
    from defensys_backend.read_projection import projection_active
    if projection_active():
        # Grade lists resolve the same few (stage, term) configs once per row.
        # A create below is a write, which clears this request's projections.
        config = _existing_stage_grading_config(stage.pk, getattr(semester, 'pk', semester))
        if config is not None:
            return config
    from grading.grades.evaluation_policy import concept_stage, PANEL_ONLY_WEIGHTS
    create_defaults = dict(defaults or default_capstone_weights())
    if concept_stage(stage):
        create_defaults.update(PANEL_ONLY_WEIGHTS)
    config, _created = StageGradingConfig.objects.select_related(
        'panel_rubric',
        'adviser_rubric',
        'peer_rubric',
    ).get_or_create(
        defense_stage=stage,
        semester=semester,
        defaults=create_defaults,
    )
    return config


def weights_for_capstone_stage(stage, semester):
    """Return panel/adviser/peer weights for a capstone defense stage."""
    if stage is None or semester is None:
        return default_capstone_weights()
    from grading.grades.evaluation_policy import concept_stage, PANEL_ONLY_WEIGHTS
    if concept_stage(stage):
        return dict(PANEL_ONLY_WEIGHTS)
    config = get_or_create_stage_grading_config(stage, semester)
    return config.as_weights_dict()


def project_stage_config(stage, semester, team=None):
    """Read configured grading/defaults in the project's captured setup context.

    Empty rollover placeholders are not a new setup. No rows are created by
    this resolver, including when it is used by scheduling previews.
    """
    current = StageGradingConfig.objects.filter(defense_stage=stage, semester=semester).first()
    if current and (any((current.panel_rubric_id, current.adviser_rubric_id, current.peer_rubric_id))
            or stage.setup_semester_id == semester.pk):
        return current
    if team is not None:
        from student_teams.capstone_lifecycle import requirements_for
        if stage.pk not in [r['id'] for r in requirements_for(team)]:
            return None
    if stage.setup_semester_id and stage.setup_semester_id != semester.pk:
        source = StageGradingConfig.objects.filter(defense_stage=stage, semester_id=stage.setup_semester_id).first()
        if source:
            return source
    return current


def grading_config_payload(config):
    if config is None:
        weights = default_capstone_weights()
        return {
            **weights,
            'weights': {
                'panel': weights['panel_weight'],
                'adviser': weights['adviser_weight'],
                'peer': weights['peer_weight'],
            },
            'semester_id': None,
        }
    return {
        'id': config.id,
        'default_slot_duration_minutes': config.default_slot_duration_minutes,
        'semester_id': config.semester_id,
        'panel_weight': config.panel_weight,
        'adviser_weight': config.adviser_weight,
        'peer_weight': config.peer_weight,
        'is_officially_complete': config.is_officially_complete,
        'peer_grading_enabled': config.peer_grading_enabled,
        'weights': {
            'panel': config.panel_weight,
            'adviser': config.adviser_weight,
            'peer': config.peer_weight,
        },
        'updated_at': config.updated_at,
    }


def sync_rubric_weights_from_stage(rubric):
    """Mirror stage grading config onto a capstone rubric row (backward compatibility)."""
    from grading.rubrics.models import Rubric

    if rubric.scope != Rubric.SCOPE_CAPSTONE or not rubric.defense_stage_id:
        return rubric
    weights = weights_for_capstone_stage(rubric.defense_stage, rubric.semester)
    rubric.panel_weight = weights['panel_weight']
    rubric.adviser_weight = weights['adviser_weight']
    rubric.peer_weight = weights['peer_weight']
    return rubric
