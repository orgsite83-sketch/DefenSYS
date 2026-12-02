from rest_framework import status
from rest_framework.exceptions import ValidationError, APIException
from authentication_access_control.audit import audit_scope_metadata, log_high_impact_action
from authentication_access_control.models import SystemAuditLog
from .models import DefenseSchedule
from django.db import transaction


DEMO_PANELIST_SETUP_ACTION = 'schedule.demo_panelist_setup'


def adviser_panel_conflict(team, panelist_ids):
    """A reusable roster rule; role eligibility never overrides this conflict."""
    if team.adviser_id is not None and team.adviser_id in panelist_ids:
        return f'{team.name}: the team adviser cannot be a panelist or panel chair for their own advisees.'
    return ''

class ScheduleDeletionBlocked(APIException):
    status_code = status.HTTP_409_CONFLICT
    default_detail = 'This schedule has panelist grades already submitted. Deleting it will permanently remove those individual scores. Consider cancelling the schedule instead.'
    default_code = 'has_grade_data'

    def __init__(self, detail=None, code=None):
        if detail is None:
            detail = {
                'detail': self.default_detail,
                'code': self.default_code
            }
        super().__init__(detail, code)


VALID_TRANSITIONS = {
    DefenseSchedule.STATUS_SCHEDULED: [
        DefenseSchedule.STATUS_DONE,
        DefenseSchedule.STATUS_CANCELLED,
    ],
    DefenseSchedule.STATUS_DONE: [
        DefenseSchedule.STATUS_ARCHIVED,
    ],
    DefenseSchedule.STATUS_CANCELLED: [
        DefenseSchedule.STATUS_SCHEDULED,
    ],
    DefenseSchedule.STATUS_ARCHIVED: [],
}

def schedule_audit_values(schedule, **extra):
    values = {
        **audit_scope_metadata(scope=schedule.scope, team=schedule.team),
        'schedule_id': schedule.pk,
        'scheduled_date': schedule.scheduled_date.isoformat() if schedule.scheduled_date else '',
        'start_time': schedule.start_time.isoformat() if schedule.start_time else '',
        'room': schedule.room,
        'stage_label': schedule.stage_label,
    }
    values.update(extra)
    return values

@transaction.atomic
def transition_schedule_status(schedule, new_status, *, actor=None, reason='', request=None):
    """Single source of truth for schedule status transitions."""
    from student_teams.models import StudentTeam
    StudentTeam.objects.select_for_update().get(pk=schedule.team_id)
    schedule = DefenseSchedule.objects.select_for_update().get(pk=schedule.pk)
    old_status = schedule.status
    if new_status == old_status:
        return schedule

    allowed = VALID_TRANSITIONS.get(old_status, [])
    if new_status not in allowed:
        raise ValidationError({'status': f'Cannot change status from "{old_status}" to "{new_status}".'})

    if new_status == DefenseSchedule.STATUS_ARCHIVED and schedule.scope == 'capstone':
        from grading.grades.outcome_rules import policy_for
        from defense.scheduler.progress import schedule_progress
        grade = schedule.grade_records.first()
        if (policy_for(schedule).get('version') == 1 and grade
                and grade.verdict not in ('for_redefense', 'failed', 'project_rejected')
                and not schedule_progress(schedule, reconcile_status=False)['is_completed']):
            raise ValidationError('Complete grading, required post-defense files and revision clearance before archiving this attempt.')

    if new_status == DefenseSchedule.STATUS_DONE:
        from grading.grades.services import team_grading_readiness
        grade = schedule.grade_records.first()
        if not grade:
            raise ValidationError('Submit the required panel evaluations before closing this defense.')
        ready = team_grading_readiness(grade, grade.semester, grade.scope)
        if schedule.scope == 'capstone':
            if not ready['panel_complete'] or not grade.verdict:
                raise ValidationError('Complete every required panel evaluation and resolve the panel outcome before closing this attempt.')
        elif not ready['ready']:
            from repository.deliverables.models import ConceptRound
            concept_retry = ConceptRound.objects.filter(schedule=schedule, verdict='for_redefense').exists()
            if not (concept_retry and ready['panel_complete']):
                raise ValidationError('Complete all required evaluators and grading components before closing this defense.')
    schedule.status = new_status
    schedule.revision += 1
    schedule.save(update_fields=['status', 'revision', 'updated_at'])

    # Log transition
    log_high_impact_action(
        category=SystemAuditLog.CATEGORY_SCHEDULING,
        action='schedule.status_change',
        target=schedule,
        actor=actor,
        old_values=schedule_audit_values(schedule, status=old_status),
        new_values=schedule_audit_values(schedule, status=new_status, reason=reason),
        request=request,
        reason=reason,
        strict=True,
    )
    return schedule


GRADE_EVIDENCE_RELATIONS = ('breakdowns', 'peer_evaluation_submissions', 'panelist_submissions',
                            'attempt_history', 'corrections', 'student_grades')
SCORE_FIELDS = ('panel_score', 'adviser_score', 'peer_score', 'final_grade')


def stage_grades(schedule):
    """The grade rows that belong to this schedule's stage or PIT event."""
    from grading.grades.models import TeamGrade
    grades = TeamGrade.objects.filter(team_id=schedule.team_id, semester_id=schedule.semester_id, scope=schedule.scope)
    return grades.filter(defense_stage_id=schedule.defense_stage_id) if schedule.scope == 'capstone' else grades.filter(stage_label__iexact=schedule.event_name)


def preload_deletion_evidence(schedules):
    """Batch every read `deletion_blockers` makes for many schedules.

    Read-only listings only: the delete itself re-reads the locked row.
    Returns {schedule_pk: [grades]} to pass as `grades=`.
    """
    from django.db.models import prefetch_related_objects
    from grading.grades.models import TeamGrade
    if not schedules:
        return {}
    prefetch_related_objects(schedules, 'panelist_grade_submissions', 'evaluation_drafts',
                             'minutes__revisions', 'minutes__panelist_comments')
    # A superset by team/semester/scope; the exact per-schedule match is below.
    grades = list(TeamGrade.objects.filter(team_id__in={s.team_id for s in schedules},
        semester_id__in={s.semester_id for s in schedules}, scope__in={s.scope for s in schedules}))
    prefetch_related_objects(grades, *GRADE_EVIDENCE_RELATIONS)
    by_schedule = {}
    for schedule in schedules:
        by_schedule[schedule.pk] = [
            grade for grade in grades
            if grade.team_id == schedule.team_id and grade.semester_id == schedule.semester_id and grade.scope == schedule.scope
            and (grade.defense_stage_id == schedule.defense_stage_id if schedule.scope == 'capstone'
                 # Mirrors `stage_label__iexact` (SQL UPPER() comparison).
                 else (grade.stage_label or '').upper() == (schedule.event_name or '').upper())]
    return by_schedule


def deletion_blockers(schedule, *, grades=None):
    """Protect authored content; scaffold rows and zero-valued scores differ.

    Relations are read with `.all()`, so preloaded rows are used when present
    (see `preload_deletion_evidence`) and the database is queried otherwise.
    """
    blockers = []
    if schedule.panelist_grade_submissions.all():
        blockers.append('This schedule has panelist grades already submitted (including voided evaluations).')
    if any(any(item.get('criteria_scores') or item.get('section_scores') or str(item.get('remarks', '')).strip()
               for item in draft.submissions if isinstance(item, dict))
           for draft in schedule.evaluation_drafts.all()):
        blockers.append('Saved evaluation drafts contain scores or remarks.')
    minutes = getattr(schedule, 'minutes', None)
    if minutes and (minutes.status != 'draft' or minutes.pdf_file or minutes.revisions.all()
                    or minutes.documenter_signed_at or minutes.adviser_signed_at or minutes.chairman_signed_at
                    or any(c.comments.strip() for c in minutes.panelist_comments.all())):
        blockers.append('Minutes contain comments, signatures, or a generated document.')
    for grade in (grades if grades is not None else stage_grades(schedule)):
        if (any(getattr(grade, name) is not None for name in SCORE_FIELDS)
                or grade.verdict or grade.status == 'published' or grade.published_at
                or any(getattr(grade, name).all() for name in GRADE_EVIDENCE_RELATIONS[:-1])
                or any(getattr(row, name) is not None for row in grade.student_grades.all() for name in SCORE_FIELDS)):
            blockers.append('Grades, a verdict, or correction history have been recorded.')
            break
    if schedule.status in (DefenseSchedule.STATUS_DONE, DefenseSchedule.STATUS_ARCHIVED):
        blockers.append('Completed and archived schedules must be preserved.')
    return blockers


@transaction.atomic
def delete_schedule(schedule, *, actor=None, request=None, reason='Empty schedule removal'):
    """Single source of truth for deleting a defense schedule securely."""
    from student_teams.models import StudentTeam
    StudentTeam.objects.select_for_update().get(pk=schedule.team_id)
    schedule = DefenseSchedule.objects.select_for_update().get(pk=schedule.pk)
    blockers = deletion_blockers(schedule)
    if blockers:
        raise ScheduleDeletionBlocked(detail={'detail': ' '.join(blockers), 'code': 'has_grade_data', 'blockers': blockers})

    schedule_pk = schedule.pk
    audit_values = schedule_audit_values(schedule, status=schedule.status)
    schedule.delete()

    log_high_impact_action(
        category=SystemAuditLog.CATEGORY_SCHEDULING,
        action='schedule.delete',
        target=schedule,
        target_type='DefenseSchedule',
        target_id=schedule_pk,
        old_values=audit_values,
        new_values={'deleted': True},
        actor=actor,
        request=request,
        reason=reason,
        strict=True,
    )
