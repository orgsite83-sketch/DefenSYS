"""Test helper: release a recorded defense outcome the way an administrator does.

Students cannot change defense submissions while their team's latest result is recorded but
not yet officially released (see student_visibility.require_student_release). Tests that act as
the student after a verdict was recorded must release it first, as happens in the real workflow.
"""
import uuid
from types import SimpleNamespace


def release_pending_outcome(test, team, stage=None):
    """Release the team's recorded-but-unreleased result. Returns the grade released, or None."""
    from .dissemination import confirm, pending_for, preview

    # A stage object only narrows the lookup when it belongs to the same kind of event as the team.
    is_event = hasattr(stage, 'event_name')
    pending = pending_for(team, stage if stage is not None and bool(team.is_pit) == is_event else None)
    if pending is None:
        return None
    filters = {'scope': 'pit' if pending.pit_event_config_id else 'capstone', 'entity': 'teams',
               'semester_id': pending.semester_id, 'coverage': 'assessment'}
    if pending.pit_event_config_id:
        filters['pit_event_config_id'] = pending.pit_event_config_id
    else:
        filters['defense_stage_id'] = pending.defense_stage_id
    request = SimpleNamespace(user=test.admin)
    reviewed = preview(request, {'filters': filters, 'grade_ids': [pending.pk]})
    confirm(request, {'review_token': reviewed['review_token'], 'batch_id': str(uuid.uuid4())})
    return pending
