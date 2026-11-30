from defense.stages.context import stage_for_label
from decimal import Decimal
from defensys_backend.read_projection import read_memoize, read_projection

from django.core.exceptions import PermissionDenied, ValidationError
from django.db import transaction
from django.db.models import Exists, OuterRef, Q
from django.utils import timezone

from academic_period_management.models import Semester
from authentication_access_control.audit import audit_scope_metadata, log_high_impact_action
from authentication_access_control.models import SystemAuditLog
from defense.scheduler.models import DefenseSchedule
from grading.constants import PASS_GRADE_THRESHOLD
from grading.rubrics.models import Rubric
from student_teams.models import StudentTeam
from student_teams.services import mark_stage_result
from .models import (
    GradeBreakdown,
    PanelistCriterionScore,
    PanelistGradeSubmission,
    PeerEvaluationSubmission,
    StudentStageGrade,
    TeamGrade,
)


ACTIVE_SCHEDULE_STATUSES = [
    DefenseSchedule.STATUS_SCHEDULED,
    DefenseSchedule.STATUS_DONE,
]


def grade_audit_values(grade, **extra):
    values = {
        **audit_scope_metadata(scope=grade.scope, team=grade.team),
        'grade_id': grade.pk,
        'stage_label': grade.stage_label,
        'semester_id': grade.semester_id,
    }
    values.update(extra)
    return values


def group_audit_values(scope, stage_label, *, year_level='', **extra):
    values = {
        **audit_scope_metadata(scope=scope, year_level=year_level),
        'stage_label': stage_label,
    }
    values.update(extra)
    return values


def display_name(user):
    if user is None:
        return None
    full_name = f'{user.first_name} {user.last_name}'.strip()
    return full_name or user.username


from academic_period_management.services import active_semester


def default_weights(scope):
    if scope == TeamGrade.SCOPE_PIT:
        return {'panel_weight': 80, 'peer_weight': 20, 'adviser_weight': 0}
    return {'panel_weight': 50, 'adviser_weight': 30, 'peer_weight': 20}


PANELIST_REMARK_PREFIX = 'Panelist: '
GUEST_PANELIST_REMARK_PREFIX = 'Guest panelist: '


def _panelist_key_from_breakdown_remarks(remarks):
    """Stable grouping key from the first line of panel breakdown remarks."""
    first_line = (remarks or '').split('\n', 1)[0].strip()
    if first_line.startswith(PANELIST_REMARK_PREFIX):
        return first_line
    if first_line.startswith(GUEST_PANELIST_REMARK_PREFIX):
        return first_line
    return first_line or '__unknown_panelist__'


def panelist_percentage_from_breakdowns(breakdowns):
    from .scoring import evaluation_percentage
    return evaluation_percentage((row.score, row.max_score, row.weight_snapshot) for row in breakdowns)


def panelist_percentage_from_criterion_scores(scores):
    from .scoring import evaluation_percentage
    return evaluation_percentage((row.score, row.max_score_snapshot, row.weight_snapshot) for row in scores)


def panelist_remark_key_for_user(user):
    return f'{PANELIST_REMARK_PREFIX}{user.username}'


def guest_panelist_remark_key(guest_name, guest_code):
    return f'{GUEST_PANELIST_REMARK_PREFIX}{guest_name} ({guest_code})'


def breakdowns_for_panelist(team_grade, panelist_key):
    rows = team_grade.breakdowns.all()
    if 'breakdowns' not in getattr(team_grade, '_prefetched_objects_cache', {}):
        rows = rows.select_related('student', 'source_submission')
    return sorted((row for row in rows
        if row.evaluation_type == GradeBreakdown.EVAL_PANEL and not row.is_void
        and _panelist_key_from_breakdown_remarks(row.remarks) == panelist_key),
        key=lambda row: (row.display_order, row.id))


def _concept_result_rows(schedule, rows, *, key_for_row, maximum_attr):
    from .outcome_rules import policy_for, selected_key, hearing_concepts
    from .scoring import panelist_overall_percentage
    if not policy_for(schedule).get('per_concept'):
        return rows, []
    key = selected_key(schedule)
    details = []
    for concept in hearing_concepts(schedule):
        scores = [row for row in rows if key_for_row(row) == concept['key']]
        percentage = panelist_overall_percentage(scores, maximum_attr=maximum_attr)
        details.append({'key': concept['key'], 'title': concept['title'],
                        'percentage': float(percentage) if percentage is not None else None,
                        'selected': concept['key'] == key})
    return [row for row in rows if key_for_row(row) == key], details


def _documenter_result_context(schedule):
    """Keep recorded minutes outcomes readable after leaving the grade sheet.

    Resolve the captured schedule, including earlier attempts, rather than the
    team's current grade. Draft minutes never appear as an official decision.
    PIT and earlier chair-led hearings retain their existing result payloads.
    """
    from .outcome_rules import documenter_policy
    if not documenter_policy(schedule):
        return {}
    from .deliberation import source_for, decision_payload
    return {'documenter_outcome': {'decision': decision_payload(source_for(schedule))}}


def panelist_result_payload(team_grade, panelist_key):
    """Shape one OverallResultsTab row for a panelist's submission on a team grade."""
    rows = breakdowns_for_panelist(team_grade, panelist_key)
    if not rows:
        return None

    team = team_grade.team
    from defense.scheduler.progress import schedule_progress
    progress = schedule_progress(team_grade.schedule, reconcile_status=False) if team_grade.schedule_id else {}
    official_rows, concept_results = _concept_result_rows(team_grade.schedule, rows,
        key_for_row=lambda row: row.source_submission.concept_key if row.source_submission_id else '', maximum_attr='max_score')
    total_score = sum((row.score for row in official_rows), Decimal('0'))
    total_max = sum((row.max_score for row in official_rows), Decimal('0'))
    from .scoring import panelist_overall_percentage
    percentage = panelist_overall_percentage(official_rows, maximum_attr='max_score')

    team_status = ('Approved' if team_grade.status == TeamGrade.STATUS_PUBLISHED and team_grade.result == 'passed'
                   else 'Failed' if team_grade.result == 'failed' else 'Pending')

    panel_w = team_grade.panel_weight
    peer_w = team_grade.peer_weight

    member_grades = []
    student_grades = team_grade.student_grades.all()
    if 'student_grades' not in getattr(team_grade, '_prefetched_objects_cache', {}):
        student_grades = student_grades.select_related('student')
    sg_by_student = {sg.student_id: sg for sg in student_grades}

    memberships = team.memberships.all()
    if 'memberships' not in getattr(team, '_prefetched_objects_cache', {}):
        memberships = memberships.select_related('student')
    for membership in sorted(memberships, key=lambda row: (row.order, row.id)):
        student = membership.student
        sg_row = sg_by_student.get(student.id)

        peer_score = float(sg_row.peer_score) if sg_row and sg_row.peer_score is not None else None
        peer_max = 100.0 if peer_score is not None else None

        member_panel_score = sg_row.panel_score if sg_row and sg_row.panel_score is not None else team_grade.panel_score
        member_panel_contrib = None
        if member_panel_score is not None:
            member_panel_contrib = float(
                (member_panel_score * Decimal(panel_w) / Decimal('100')).quantize(Decimal('0.01'))
            )

        final_grade = None
        if sg_row and sg_row.final_grade is not None:
            final_grade = float(sg_row.final_grade)
        elif team_grade.final_grade is not None:
            final_grade = float(team_grade.final_grade)

        member_grades.append({
            'name': display_name(student),
            'isLeader': membership.is_leader,
            'panelContrib': member_panel_contrib,
            'peerScore': peer_score,
            'peerMax': peer_max,
            'finalGrade': final_grade,
        })

    return {
        'teamName': team.name,
        'projectTitle': team.project_title or '',
        'percentage': float(percentage) if percentage is not None else None,
        'concept_assessments': concept_results,
        'total': float(total_score),
        'max': float(total_max),
        'teamStatus': team_status,
        'level': team.year_level or '',
        'stage': team_grade.stage_label or '',
        'scope': team_grade.scope or '',
        'semester_id': team_grade.semester_id,
        'display_semester': team_grade.semester.display_name,
        'defense_stage_id': team_grade.defense_stage_id,
        'event_name': team_grade.schedule.event_name if team_grade.schedule_id else '',
        'display_status': progress.get('display_status', ''),
        'is_completed': progress.get('is_completed', False),
        'criteria': [
            {
                'criteriaName': row.criterion_name,
                'score_kind': row.score_kind,
                'section': getattr(row, 'section_snapshot', '') or '',
                'score': float(row.score),
                'max': float(row.max_score),
                'weight_snapshot': float(row.weight_snapshot) if row.weight_snapshot is not None else None,
                'student_name': (
                    f"{row.student.first_name} {row.student.last_name}".strip()
                    or row.student.username
                ) if row.student else None,
                'student_id': row.student_id,
            }
            for row in rows
        ],
        'memberGrades': member_grades,
        'weights': {
            'panel': panel_w,
            'peer': peer_w,
            **({'adviser': team_grade.adviser_weight} if team_grade.is_capstone and team_grade.adviser_weight else {}),
        },
        'verdict': ('failed' if team_grade.closed_as_failed else team_grade.verdict or '') if team_grade.uses_defense_verdict else '',
        'outcome_metadata': team_grade.outcome_metadata,
        **_documenter_result_context(team_grade.schedule),
        'verdict_remarks': (team_grade.verdict_remarks or '') if team_grade.uses_defense_verdict else '',
        'verdict_by_name': (
            f"{team_grade.verdict_by.first_name} {team_grade.verdict_by.last_name}".strip()
            or team_grade.verdict_by.username
        ) if team_grade.uses_defense_verdict and team_grade.verdict_by else '',
        'revision_deadline': (
            team_grade.revision_deadline.isoformat()
            if team_grade.uses_defense_verdict and team_grade.revision_deadline
            else None
        ),
        'attempt_count': team_grade.attempt_count or 1,
        'schedule_id': team_grade.schedule_id,
        'session_id': str(team_grade.schedule.session_id) if team_grade.schedule_id else '',
        'scheduled_date': team_grade.schedule.scheduled_date.isoformat() if team_grade.schedule_id else '',
        'grade_id': team_grade.id,
        '_sort_date': team_grade.schedule.scheduled_date if team_grade.schedule_id else None,
        '_sort_time': team_grade.schedule.start_time if team_grade.schedule_id else None,
    }


def previous_panel_attempt_results(submissions):
    """Read prior attempts from their immutable criterion and verdict snapshots.

    TeamGrade moves to the new schedule on re-defense. Its current breakdowns
    and member grades must never be displayed as the earlier session's results.
    """
    from .models import GradeAttemptHistory
    groups = {}
    for submission in submissions:
        groups.setdefault(submission.schedule_id, []).append(submission)
    snapshots = {snapshot.schedule_id: snapshot for snapshot in
                 GradeAttemptHistory.objects.filter(schedule_id__in=groups).select_related('verdict_by')}
    results = []
    for schedule_id, rows in groups.items():
        schedule = rows[0].schedule
        snapshot = snapshots.get(schedule_id)
        scores = [score for row in rows for score in row.score_rows]
        if not scores:
            continue
        official_scores, concept_results = _concept_result_rows(schedule, scores,
            key_for_row=lambda row: row.submission.concept_key, maximum_attr='max_score_snapshot')
        from .scoring import panelist_overall_percentage
        percentage = panelist_overall_percentage(official_scores, maximum_attr='max_score_snapshot')
        weights = ({'panel_weight': snapshot.panel_weight, 'peer_weight': snapshot.peer_weight,
                    'adviser_weight': snapshot.adviser_weight} if snapshot else weights_for_schedule(schedule))
        hearing_outcome = snapshot.verdict if snapshot else ''
        outcome_metadata = snapshot.outcome_metadata if snapshot else {}
        verdict = 'failed' if outcome_metadata.get('closure', {}).get('failed') else hearing_outcome
        results.append({
            'teamName': schedule.team.name,
            'projectTitle': snapshot.project_title if snapshot else schedule.project_title_snapshot,
            'percentage': float(percentage) if percentage is not None else None,
            'concept_assessments': concept_results,
            'total': float(sum((score.score for score in official_scores), Decimal('0'))),
            'max': float(sum((score.max_score_snapshot for score in official_scores), Decimal('0'))),
            'teamStatus': 'Failed' if verdict in ('failed', 'project_rejected') or (snapshot and snapshot.outcome_metadata.get('closure', {}).get('failed')) else 'Pending',
            'level': schedule.team.year_level or '', 'stage': schedule.stage_label,
            'scope': schedule.scope, 'semester_id': schedule.semester_id,
            'display_semester': schedule.semester.display_name,
            'defense_stage_id': schedule.defense_stage_id, 'event_name': schedule.event_name,
            'display_status': 'assessed', 'is_completed': False,
            'criteria': [{
                'criteriaName': score.criterion_name_snapshot,
                'score_kind': 'section' if hasattr(score, 'section_key') else 'criterion',
                'section': score.section_snapshot or '',
                'score': float(score.score),
                'max': float(score.max_score_snapshot), 'student_id': row.student_id,
                'weight_snapshot': float(score.weight_snapshot) if score.weight_snapshot is not None else None,
                'student_name': display_name(row.student) if row.student_id else None,
            } for row in rows for score in row.score_rows],
            'memberGrades': [{'name': item['name'], 'isLeader': False,
                'panelContrib': float(Decimal(item['panel_score']) * weights['panel_weight'] / 100)
                    if item['panel_score'] is not None else None,
                'peerScore': float(item['peer_score']) if item['peer_score'] is not None else None,
                'peerMax': 100 if item['peer_score'] is not None else None,
                'finalGrade': float(item['final_grade']) if item['final_grade'] is not None else None}
                for item in snapshot.student_scores] if snapshot else [],
            'weights': {'panel': weights['panel_weight'], 'peer': weights['peer_weight'],
                        **({'adviser': weights['adviser_weight']} if schedule.scope == 'capstone' else {})},
            'verdict': verdict,
            'hearing_outcome': hearing_outcome,
            'outcome_metadata': outcome_metadata,
            **_documenter_result_context(schedule),
            'verdict_remarks': snapshot.verdict_remarks if snapshot else '',
            'verdict_by_name': display_name(snapshot.verdict_by) if snapshot and snapshot.verdict_by else '',
            'revision_deadline': snapshot.revision_deadline.isoformat() if snapshot and snapshot.revision_deadline else None,
            'attempt_count': snapshot.attempt_number if snapshot else 1,
            'schedule_id': schedule.pk, 'session_id': str(schedule.session_id),
            'scheduled_date': schedule.scheduled_date.isoformat(), 'grade_id': rows[0].team_grade_id,
            '_sort_date': schedule.scheduled_date, '_sort_time': schedule.start_time,
        })
    return results


def adviser_scores_are_individual(grade):
    """True when the adviser rubric scores each student, so team-level sync must not overwrite them."""
    rubric = find_matching_rubric(grade, Rubric.EVAL_ADVISER)
    return bool(rubric and rubric.target_type in ('individual', 'both'))


def sync_team_adviser_score(student_grade, team_grade, adviser_individual):
    """Copy the team adviser score to a student unless individual adviser scores apply."""
    if adviser_individual:
        return
    if team_grade.attempt_count <= 1 or student_grade.adviser_score is None:
        student_grade.adviser_score = team_grade.adviser_score


def recompute_panel_score(team_grade):
    """
    Set team_grade.panel_score to the arithmetic mean of each panelist's percentage.
    Also syncs and updates individual student stage grades if target_type is individual or both.
    """
    from .outcome_rules import policy_for, recompute_configured_panel
    if policy_for(team_grade.schedule).get('version') == 1:
        return recompute_configured_panel(team_grade)
    if team_grade.panel_score_is_override:
        return team_grade.panel_score

    from .models import StudentStageGrade
    from .peer_eval import recalculate_student_grade

    memberships = list(team_grade.team.memberships.select_related('student').all())
    for membership in memberships:
        StudentStageGrade.objects.get_or_create(team_grade=team_grade, student=membership.student)
    adviser_individual = adviser_scores_are_individual(team_grade)

    target_type = 'team'
    if team_grade.schedule and team_grade.schedule.rubric:
        target_type = team_grade.schedule.rubric.target_type
    elif team_grade.pit_event_config and team_grade.pit_event_config.panel_rubric:
        target_type = team_grade.pit_event_config.panel_rubric.target_type

    is_individual = (target_type == 'individual')
    is_both = (target_type == 'both')

    submissions = list(
        team_grade.panelist_submissions.filter(is_void=False, schedule=team_grade.schedule).prefetch_related('criterion_scores', 'section_scores')
    )

    if submissions:
        if is_individual:
            student_panel_scores = []
            for membership in memberships:
                student = membership.student
                student_subs = [s for s in submissions if s.student_id == student.id]
                percentages = []
                for sub in student_subs:
                    pct = panelist_percentage_from_criterion_scores(sub.score_rows)
                    if pct is not None:
                        percentages.append(pct)
                
                sg = StudentStageGrade.objects.get(team_grade=team_grade, student=student)
                if percentages:
                    sg.panel_score = (sum(percentages, Decimal('0')) / Decimal(len(percentages))).quantize(Decimal('0.01'))
                    student_panel_scores.append(sg.panel_score)
                else:
                    sg.panel_score = None
                sync_team_adviser_score(sg, team_grade, adviser_individual)
                sg.save()
                recalculate_student_grade(sg)

            if student_panel_scores:
                team_grade.panel_score = (sum(student_panel_scores, Decimal('0')) / Decimal(len(student_panel_scores))).quantize(Decimal('0.01'))
            else:
                team_grade.panel_score = None
            team_grade.save()
            return team_grade.panel_score
        elif is_both:
            student_panel_scores = []
            panelist_identities = set()
            for s in submissions:
                panelist_identities.add((s.panelist_id, s.guest_code_id))

            for membership in memberships:
                student = membership.student
                percentages = []
                for pid, gcid in panelist_identities:
                    team_sub = next((s for s in submissions if s.panelist_id == pid and s.guest_code_id == gcid and s.student_id is None), None)
                    student_sub = next((s for s in submissions if s.panelist_id == pid and s.guest_code_id == gcid and s.student_id == student.id), None)
                    
                    scores_to_sum = []
                    if team_sub:
                        scores_to_sum.extend(team_sub.score_rows)
                    if student_sub:
                        scores_to_sum.extend(student_sub.score_rows)
                    
                    if scores_to_sum:
                        pct = panelist_percentage_from_criterion_scores(scores_to_sum)
                        if pct is not None:
                            percentages.append(pct)
                
                sg = StudentStageGrade.objects.get(team_grade=team_grade, student=student)
                if percentages:
                    sg.panel_score = (sum(percentages, Decimal('0')) / Decimal(len(percentages))).quantize(Decimal('0.01'))
                    student_panel_scores.append(sg.panel_score)
                else:
                    sg.panel_score = None
                sync_team_adviser_score(sg, team_grade, adviser_individual)
                sg.save()
                recalculate_student_grade(sg)

            if student_panel_scores:
                team_grade.panel_score = (sum(student_panel_scores, Decimal('0')) / Decimal(len(student_panel_scores))).quantize(Decimal('0.01'))
            else:
                team_grade.panel_score = None
            team_grade.save()
            return team_grade.panel_score
        else:
            percentages = []
            team_subs = [s for s in submissions if s.student_id is None]
            if not team_subs:
                team_subs = submissions
            for sub in team_subs:
                pct = panelist_percentage_from_criterion_scores(sub.score_rows)
                if pct is not None:
                    percentages.append(pct)

            if not percentages:
                team_grade.panel_score = None
            else:
                team_grade.panel_score = (
                    sum(percentages, Decimal('0')) / Decimal(len(percentages))
                ).quantize(Decimal('0.01'))
            team_grade.save()

            for membership in memberships:
                sg = StudentStageGrade.objects.get(team_grade=team_grade, student=membership.student)
                sg.panel_score = team_grade.panel_score
                sync_team_adviser_score(sg, team_grade, adviser_individual)
                sg.save()
                recalculate_student_grade(sg)

            return team_grade.panel_score

    # Fallback to breakdowns
    breakdowns = list(
        team_grade.breakdowns.filter(evaluation_type=GradeBreakdown.EVAL_PANEL, is_void=False).order_by(
            'display_order', 'id'
        )
    )
    if not breakdowns:
        team_grade.panel_score = None
        for row in team_grade.student_grades.all():
            row.panel_score = None
            row.save()
            recalculate_student_grade(row)
        team_grade.save()
        return team_grade.panel_score

    if is_individual:
        student_panel_scores = []
        for membership in memberships:
            student = membership.student
            student_breakdowns = [b for b in breakdowns if b.student_id == student.id]
            by_panelist = {}
            for row in student_breakdowns:
                key = _panelist_key_from_breakdown_remarks(row.remarks)
                by_panelist.setdefault(key, []).append(row)

            percentages = []
            for rows in by_panelist.values():
                pct = panelist_percentage_from_breakdowns(rows)
                if pct is not None:
                    percentages.append(pct)

            sg = StudentStageGrade.objects.get(team_grade=team_grade, student=student)
            if percentages:
                sg.panel_score = (sum(percentages, Decimal('0')) / Decimal(len(percentages))).quantize(Decimal('0.01'))
                student_panel_scores.append(sg.panel_score)
            else:
                sg.panel_score = None
            sync_team_adviser_score(sg, team_grade, adviser_individual)
            sg.save()
            recalculate_student_grade(sg)

        if student_panel_scores:
            team_grade.panel_score = (sum(student_panel_scores, Decimal('0')) / Decimal(len(student_panel_scores))).quantize(Decimal('0.01'))
        else:
            team_grade.panel_score = None
        team_grade.save()
        return team_grade.panel_score
    elif is_both:
        student_panel_scores = []
        panelist_keys = {
            _panelist_key_from_breakdown_remarks(row.remarks)
            for row in breakdowns
        }

        for membership in memberships:
            student = membership.student
            percentages = []
            for key in panelist_keys:
                team_bd = [b for b in breakdowns if _panelist_key_from_breakdown_remarks(b.remarks) == key and b.student_id is None]
                student_bd = [b for b in breakdowns if _panelist_key_from_breakdown_remarks(b.remarks) == key and b.student_id == student.id]
                
                rows_to_sum = team_bd + student_bd
                if rows_to_sum:
                    pct = panelist_percentage_from_breakdowns(rows_to_sum)
                    if pct is not None:
                        percentages.append(pct)
            
            sg = StudentStageGrade.objects.get(team_grade=team_grade, student=student)
            if percentages:
                sg.panel_score = (sum(percentages, Decimal('0')) / Decimal(len(percentages))).quantize(Decimal('0.01'))
                student_panel_scores.append(sg.panel_score)
            else:
                sg.panel_score = None
            sync_team_adviser_score(sg, team_grade, adviser_individual)
            sg.save()
            recalculate_student_grade(sg)

        if student_panel_scores:
            team_grade.panel_score = (sum(student_panel_scores, Decimal('0')) / Decimal(len(student_panel_scores))).quantize(Decimal('0.01'))
        else:
            team_grade.panel_score = None
        team_grade.save()
        return team_grade.panel_score
    else:
        by_panelist = {}
        team_breakdowns = [b for b in breakdowns if b.student_id is None]
        if not team_breakdowns:
            team_breakdowns = breakdowns
        for row in team_breakdowns:
            key = _panelist_key_from_breakdown_remarks(row.remarks)
            by_panelist.setdefault(key, []).append(row)

        percentages = []
        for rows in by_panelist.values():
            pct = panelist_percentage_from_breakdowns(rows)
            if pct is not None:
                percentages.append(pct)

        if not percentages:
            team_grade.panel_score = None
        else:
            team_grade.panel_score = (
                sum(percentages, Decimal('0')) / Decimal(len(percentages))
            ).quantize(Decimal('0.01'))
        team_grade.save()

        for membership in memberships:
            sg = StudentStageGrade.objects.get(team_grade=team_grade, student=membership.student)
            sg.panel_score = team_grade.panel_score
            sync_team_adviser_score(sg, team_grade, adviser_individual)
            sg.save()
            recalculate_student_grade(sg)

        return team_grade.panel_score


def _submitted_criterion_id(item):
    value = item.get('criterion_id')
    if value in (None, ''):
        value = item.get('id')
    try:
        return int(value)
    except (TypeError, ValueError):
        raise ValidationError({'criteria_scores': 'Each criterion score must include a valid criterion_id.'})


def _validated_panel_criterion_rows(schedule, criteria_scores, student=None):
    if schedule is None or schedule.rubric_id is None:
        raise ValidationError({'rubric': 'A panel rubric is required before grading.'})

    criteria = list(schedule.rubric.criteria.order_by('display_order', 'id'))
    if not criteria:
        raise ValidationError({'rubric': 'The assigned panel rubric has no criteria.'})

    rubric_target = schedule.rubric.target_type
    if rubric_target == 'both':
        if student is None:
            criteria = [c for c in criteria if c.target_type == 'team']
        else:
            criteria = [c for c in criteria if c.target_type == 'individual']

    if not criteria:
        if not criteria_scores:
            return []
        raise ValidationError({'criteria_scores': f'No criteria of type {"team" if student is None else "individual"} are defined for this rubric.'})

    if not isinstance(criteria_scores, list) or not criteria_scores:
        raise ValidationError({'criteria_scores': 'criteria_scores must be a non-empty list.'})

    payload_by_id = {}
    duplicate_ids = set()
    missing_id_items = []
    for item in criteria_scores:
        if not isinstance(item, dict):
            raise ValidationError({'criteria_scores': 'Each criterion score must be an object.'})
        
        # Legacy fallback extraction
        value = item.get('criterion_id')
        if value in (None, ''):
            value = item.get('id')
            
        try:
            criterion_id = int(value) if value is not None else None
        except (TypeError, ValueError):
            criterion_id = None
            
        if criterion_id is None:
            missing_id_items.append(item)
        else:
            if criterion_id in payload_by_id:
                duplicate_ids.add(criterion_id)
            payload_by_id[criterion_id] = item

    # Legacy APK fallback for old versions that send null IDs
    if missing_id_items:
        # If EVERY item is missing an ID, and the count EXACTLY matches the rubric length,
        # we can safely assume they are submitted in the same order as the rubric.
        if not payload_by_id and len(missing_id_items) == len(criteria):
            for criterion, item in zip(criteria, missing_id_items):
                payload_by_id[criterion.id] = item
            missing_id_items = [] # clear them since we mapped them

        if missing_id_items:
            raise ValidationError({'criteria_scores': 'Each criterion score must include a valid criterion_id.'})

    if duplicate_ids:
        raise ValidationError({'criteria_scores': 'Duplicate rubric criteria are not allowed.'})

    expected_ids = {criterion.id for criterion in criteria}
    submitted_ids = set(payload_by_id)
    missing_ids = expected_ids - submitted_ids
    extra_ids = submitted_ids - expected_ids
    if missing_ids or extra_ids:
        raise ValidationError({
            'criteria_scores': 'Submitted criteria must exactly match the assigned panel rubric.'
        })

    rows = []
    for criterion in criteria:
        item = payload_by_id[criterion.id]
        try:
            score = Decimal(str(item.get('score')))
        except Exception as exc:
            raise ValidationError({'score': 'Score must be numeric.'}) from exc
        max_score = Decimal(str(criterion.max_score))
        if not score.is_finite() or score < 0 or score > max_score:
            raise ValidationError({'score': 'Score must be between 0 and max score.'})
        rows.append({
            'criterion': criterion,
            'score': score,
            'max_score': max_score,
        })
    return rows


def _submission_identity_kwargs(panelist=None, guest=None):
    if panelist is not None:
        return {
            'lookup': {'panelist': panelist},
            'defaults': {
                'panelist': panelist,
                'guest_code_id': None,
                'guest_code': '',
                'guest_name': '',
            },
            'remark_key': panelist_remark_key_for_user(panelist),
        }

    guest_code_id = str(getattr(guest, 'guest_code_id', '') or getattr(guest, 'guest_code', '') or '').strip()
    guest_code = str(getattr(guest, 'guest_code', '') or '').strip()
    guest_name = str(getattr(guest, 'guest_name', '') or '').strip()
    if not guest_code_id:
        raise ValidationError({'guest': 'Guest panelist identity is required.'})
    return {
        'lookup': {'guest_code_id': guest_code_id},
        'defaults': {
            'panelist': None,
            'guest_code_id': guest_code_id,
            'guest_code': guest_code,
            'guest_name': guest_name,
        },
        'remark_key': guest_panelist_remark_key(guest_name, guest_code),
    }


@transaction.atomic
def submit_panelist_grade(schedule, team_grade, criteria_scores, *, panelist=None, guest=None, remarks='', student=None, expected_context=None, concept_key='', section_scores=None):
    from defense.scheduler.models import DefenseSchedule
    from defense.scheduler.panelist_evaluation import grading_unavailable_reason, evaluation_context
    StudentTeam.objects.select_for_update().get(pk=schedule.team_id)
    schedule = DefenseSchedule.objects.select_for_update().get(pk=schedule.pk)
    team_grade = TeamGrade.objects.select_for_update().get(pk=team_grade.pk)
    if expected_context and expected_context != evaluation_context(schedule, team_grade):
        raise ValidationError('This evaluation changed. Refresh your assignment before submitting.')
    unavailable = grading_unavailable_reason(schedule, team_grade)
    if unavailable:
        raise ValidationError(unavailable)
    if panelist and not schedule.panel_assignments.filter(panelist=panelist).exists():
        raise ValidationError('Your panel assignment changed. Refresh before submitting.')
    if guest:
        from user_management.models import GuestPanelistCode
        invitation = GuestPanelistCode.objects.select_for_update().filter(pk=guest.guest_code_id, is_active=True).first()
        from user_management.external_evaluators import invitation_schedule_ids, invitation_is_available
        token = getattr(guest, 'token', {})
        if (not invitation or not invitation_is_available(invitation) or schedule.pk not in invitation_schedule_ids(invitation)
                or invitation.access_version != token.get('access_version', 1)):
            raise ValidationError('Your external evaluator assignment changed. Refresh before submitting.')
    if bool(panelist) == bool(guest):
        raise ValidationError({'panelist': 'Use either a panelist or a guest identity.'})
    identity_filter = {'panelist': panelist} if panelist else {'guest_code_id': str(guest.guest_code_id)}
    from .outcome_rules import concept_keys
    if concept_key not in concept_keys(schedule):
        raise ValidationError('Choose a concept belonging to this hearing.')
    if team_grade.panelist_submissions.filter(schedule=schedule, student=student, concept_key=concept_key, **identity_filter).exists():
        raise ValidationError('This evaluation has already been recorded. Request a correction instead of submitting again.')
    section_rows = []
    if section_scores:
        from .section_scoring import validate_scores, section_definitions
        criteria = [c for c in schedule.rubric.criteria.all() if schedule.rubric.target_type != 'both'
                    or c.target_type == ('individual' if student else 'team')]
        clean, clean_sections = validate_scores(schedule.rubric, criteria, criteria_scores, section_scores)
        by_id = {c.pk: c for c in criteria}
        rows = [{'criterion': by_id[item['criterion_id']], 'score': Decimal(str(item['score'])),
                 'max_score': Decimal(by_id[item['criterion_id']].max_score)} for item in clean]
        definitions = {s['section_key']: s for s in section_definitions(schedule.rubric)}
        section_rows = [(definitions[item['section_key']], Decimal(str(item['score']))) for item in clean_sections]
    else:
        rows = _validated_panel_criterion_rows(schedule, criteria_scores, student=student)
    identity = _submission_identity_kwargs(panelist=panelist, guest=guest)
    
    lookup = identity['lookup'].copy()
    lookup['student'] = student
    lookup['concept_key'] = concept_key
    defaults = identity['defaults'].copy()
    defaults['student'] = student
    defaults['remarks'] = remarks or ''

    submission, _created = PanelistGradeSubmission.objects.update_or_create(
        team_grade=team_grade,
        schedule=schedule,
        **lookup,
        defaults=defaults,
    )

    PanelistCriterionScore.objects.filter(submission=submission).delete()
    PanelistCriterionScore.objects.bulk_create([
        PanelistCriterionScore(
            submission=submission,
            criterion=row['criterion'],
            criterion_name_snapshot=row['criterion'].name,
            section_snapshot=getattr(row['criterion'], 'section', '') or '',
            score=row['score'],
            max_score_snapshot=row['max_score'],
            weight_snapshot=row['criterion'].weight,
            display_order=row['criterion'].display_order,
        )
        for row in rows
    ])

    from .models import PanelistSectionScore
    PanelistSectionScore.objects.bulk_create([
        PanelistSectionScore(submission=submission, section_key=section['section_key'],
            section_snapshot=section['name'], criteria_snapshot=section['criteria'],
            target_snapshot=section['target_type'], score=score,
            max_score_snapshot=section['max_score'], weight_snapshot=section['weight'],
            display_order=section['display_order']) for section, score in section_rows
    ])

    remark = f"{identity['remark_key']}\n{remarks or ''}"
    GradeBreakdown.objects.filter(
        team_grade=team_grade,
        student=student,
        evaluation_type=GradeBreakdown.EVAL_PANEL,
        remarks__startswith=identity['remark_key'],
        is_void=False,
        source_submission__concept_key=concept_key,
    ).delete()
    GradeBreakdown.objects.bulk_create([
        GradeBreakdown(
            team_grade=team_grade,
            source_submission=submission,
            student=student,
            rubric=schedule.rubric,
            evaluation_type=GradeBreakdown.EVAL_PANEL,
            criterion_name=row['criterion'].name,
            section_snapshot=getattr(row['criterion'], 'section', '') or '',
            score=row['score'],
            max_score=row['max_score'],
            weight_snapshot=row['criterion'].weight,
            remarks=remark,
            display_order=row['criterion'].display_order,
        )
        for row in rows
    ])

    GradeBreakdown.objects.bulk_create([
        GradeBreakdown(team_grade=team_grade, source_submission=submission, student=student,
            rubric=schedule.rubric, evaluation_type=GradeBreakdown.EVAL_PANEL,
            score_kind='section', source_section_score=section,
            criterion_name='Overall section score', section_snapshot=section.section_snapshot,
            score=section.score, max_score=section.max_score_snapshot,
            weight_snapshot=section.weight_snapshot, remarks=remark, display_order=section.display_order)
        for section in submission.section_scores.all()
    ])

    recompute_panel_score(team_grade)
    from .automatic_outcomes import resolve_outcome
    resolve_outcome(team_grade)
    team_grade.refresh_from_db()
    from .outcome_rules import automatic_outcomes, outcome_payload
    if automatic_outcomes(schedule):
        # Recorded outcomes notify through the shared write path. A complete
        # assessment awaiting a chair/section selection must also refresh staff.
        if not team_grade.verdict and outcome_payload(team_grade)['panel_complete']:
            from .automatic_outcomes import notify_assessment
            transaction.on_commit(lambda: notify_assessment(team_grade))
    elif peer_grading_allowed_for_grade(team_grade):
        from notifications.services import notify_student_peer_open
        notify_student_peer_open(team_grade)
        from realtime.broadcast import notify_team_peer_open
        student_ids = list(team_grade.team.memberships.values_list('student_id', flat=True))
        transaction.on_commit(lambda: notify_team_peer_open(
            semester_id=team_grade.semester_id, team_id=team_grade.team_id,
            stage_label=team_grade.stage_label, student_ids=student_ids,
            scope=team_grade.scope,
        ))
    submission.refresh_from_db()
    return submission


def weights_for_schedule(schedule):
    """
    Resolves grading weights for a defense schedule.

    Resolution Precedence (first match wins):
    1. The hearing's captured weights, when present
    2. Stage / event configuration, including continuing project setup context
    3. Rubric Custom Weights (if schedule.rubric has weights defined)
    4. Scope System-Wide Defaults (default_weights)

    Note: Existing TeamGrade records are NOT automatically updated by this function
    once created. See the save() method on StageGradingConfig/PitEventGradingConfig
    for pending sync of uncaptured assessments.
    """
    if schedule and (schedule.assessment_policy or {}).get('weights'):
        return dict(schedule.assessment_policy['weights'])
    if schedule and schedule.scope == TeamGrade.SCOPE_CAPSTONE and schedule.defense_stage_id:
        if getattr(schedule, 'continuing_assignment_id', None):
            from defense.stages.grading_config import project_stage_config
            config = project_stage_config(schedule.defense_stage, schedule.semester, schedule.team)
            if config:
                return config.as_weights_dict()
        from defense.stages.grading_config import weights_for_capstone_stage

        return weights_for_capstone_stage(schedule.defense_stage, schedule.semester)

    if schedule and schedule.scope == TeamGrade.SCOPE_PIT:
        from defense.scheduler.pit_config import get_pit_event_config, weights_for_pit_event

        label = schedule.event_name or schedule.stage_label
        config = get_pit_event_config(schedule.semester, label, year_level=schedule.team.year_level)
        if config is not None:
            return {
                'panel_weight': config.panel_weight,
                'peer_weight': config.peer_weight,
                'adviser_weight': 0,
            }
        return weights_for_pit_event(schedule.semester, label, year_level=schedule.team.year_level)

    if schedule and schedule.rubric_id:
        rubric = schedule.rubric
        return {
            'panel_weight': rubric.panel_weight,
            'adviser_weight': rubric.adviser_weight,
            'peer_weight': rubric.peer_weight,
        }
    return default_weights(schedule.scope if schedule else TeamGrade.SCOPE_CAPSTONE)


def grade_queryset():
    return TeamGrade.objects.with_relations()


def _is_pit_lead_only(user):
    from authentication_access_control.scopes import is_pit_lead_only

    return is_pit_lead_only(user)


def _is_pit_event_in_user_scope(config, label, user):
    if not _is_pit_lead_only(user):
        return True
    from defense.scheduler.event_scope import pit_year
    year = pit_year(getattr(user, 'pit_lead_year', ''))
    return bool(year and config and config.year_level == year)


def grade_queryset_for_user(user):
    from authentication_access_control.scopes import grade_records_for

    return grade_records_for(user)


def schedule_queryset_for_user(user):
    from authentication_access_control.scopes import visible_schedules_for

    return visible_schedules_for(user).filter(status__in=ACTIVE_SCHEDULE_STATUSES)


def _scope_for_team(team):
    return TeamGrade.SCOPE_CAPSTONE if team.is_capstone else TeamGrade.SCOPE_PIT


def _context_for_team(team):
    return team.current_defense_stage or team.ready_for_stage or None


def _grade_has_score_data(grade):
    return (
        grade.panel_score is not None
        or grade.adviser_score is not None
        or grade.peer_score is not None
        or grade.breakdowns.exists()
        or grade.student_grades.exists()
        or grade.peer_evaluation_submissions.exists()
    )


def _is_unscheduled_placeholder_label(stage_label):
    return (stage_label or '').strip() in {'', 'Unscheduled'}


def without_stale_unscheduled_placeholders(queryset):
    real_grade_for_same_context = TeamGrade.objects.filter(
        team_id=OuterRef('team_id'),
        semester_id=OuterRef('semester_id'),
        scope=OuterRef('scope'),
    ).exclude(pk=OuterRef('pk')).exclude(stage_label__in=['', 'Unscheduled'])

    return (
        queryset.annotate(
            _has_real_grade_for_same_context=Exists(real_grade_for_same_context)
        )
        .exclude(
            schedule__isnull=True,
            stage_label__in=['', 'Unscheduled'],
            _has_real_grade_for_same_context=True,
        )
    )


def grade_review_queryset(queryset):
    """Keep scheduled grades and recorded evidence, excluding empty placeholders.

    Schedule deletion deliberately preserves TeamGrade via SET_NULL. Endorsement
    and explicit sync can also create unscheduled rows. Those empty contexts are
    ready for scheduling, not outstanding evaluations. Blank student summaries
    are scaffolding; a score of zero is recorded data.
    """
    from .correction_models import GradeCorrection
    from .models import GradeAttemptHistory

    student_scores = StudentStageGrade.objects.filter(team_grade_id=OuterRef('pk')).exclude(
        panel_score__isnull=True,
        adviser_score__isnull=True,
        peer_score__isnull=True,
        final_grade__isnull=True,
    )
    return queryset.alias(
        _has_breakdowns=Exists(GradeBreakdown.objects.filter(team_grade_id=OuterRef('pk'))),
        _has_student_scores=Exists(student_scores),
        _has_peer_submissions=Exists(PeerEvaluationSubmission.objects.filter(team_grade_id=OuterRef('pk'))),
        _has_panel_submissions=Exists(PanelistGradeSubmission.objects.filter(team_grade_id=OuterRef('pk'))),
        _has_attempt_history=Exists(GradeAttemptHistory.objects.filter(team_grade_id=OuterRef('pk'))),
        _has_corrections=Exists(GradeCorrection.objects.filter(grade_id=OuterRef('pk'))),
    ).filter(
        Q(schedule__isnull=False)
        | Q(panel_score__isnull=False)
        | Q(adviser_score__isnull=False)
        | Q(peer_score__isnull=False)
        | Q(final_grade__isnull=False)
        | ~Q(status=TeamGrade.STATUS_PENDING)
        | ~Q(verdict='')
        | ~Q(verdict_remarks='')
        | Q(published_at__isnull=False)
        | Q(verdict_at__isnull=False)
        | Q(attempt_count__gt=1)
        | Q(_has_breakdowns=True)
        | Q(_has_student_scores=True)
        | Q(_has_peer_submissions=True)
        | Q(_has_panel_submissions=True)
        | Q(_has_attempt_history=True)
        | Q(_has_corrections=True)
    )


def _merge_stale_grade(stale, canonical):
    score_fields = ('panel_score', 'adviser_score', 'peer_score')
    for field in score_fields:
        if getattr(stale, field) is not None and getattr(canonical, field) is None:
            setattr(canonical, field, getattr(stale, field))

    if stale.status in TeamGrade.LOCKED_STATUSES and canonical.status not in TeamGrade.LOCKED_STATUSES:
        canonical.status = stale.status
        canonical.published_by = stale.published_by
        canonical.published_at = stale.published_at

    stale.breakdowns.update(team_grade=canonical)
    stale.corrections.update(grade=canonical)
    stale.panelist_submissions.update(team_grade=canonical)
    stale.attempt_history.update(team_grade=canonical)
    
    from .models import StudentStageGrade
    for stale_sg in list(stale.student_grades.all()):
        canonical_sg, _ = StudentStageGrade.objects.get_or_create(team_grade=canonical, student=stale_sg.student)
        for field in ('panel_score', 'adviser_score', 'peer_score', 'final_grade'):
            stale_val = getattr(stale_sg, field)
            canonical_val = getattr(canonical_sg, field)
            if stale_val is not None and canonical_val is None:
                setattr(canonical_sg, field, stale_val)
        canonical_sg.save()
        stale_sg.delete()

    for stale_pes in list(stale.peer_evaluation_submissions.all()):
        exists = canonical.peer_evaluation_submissions.filter(
            evaluator=stale_pes.evaluator,
            evaluatee=stale_pes.evaluatee,
        ).exists()
        if exists:
            stale_pes.delete()
        else:
            stale_pes.team_grade = canonical
            stale_pes.save()

    stale.delete()
    canonical.save()


def canonical_capstone_grade_for_team(team, semester=None, stage_label=None):
    """Resolve the capstone grade for a team without crossing real stage records."""
    semester_obj = semester
    if semester_obj is None:
        semester_obj = team.semester
    elif isinstance(semester_obj, int):
        semester_obj = Semester.objects.filter(pk=semester_obj).first()
    if semester_obj is None:
        return None

    schedule = (
        DefenseSchedule.objects.filter(
            team=team,
            semester=semester_obj,
            scope=DefenseSchedule.SCOPE_CAPSTONE,
            status__in=ACTIVE_SCHEDULE_STATUSES,
        )
        .select_related('defense_stage')
        .order_by('-scheduled_date', '-start_time', '-id')
        .first()
    )

    resolved_label = (stage_label or '').strip()
    label_is_placeholder = _is_unscheduled_placeholder_label(resolved_label)

    if not resolved_label and schedule:
        resolved_label = schedule.stage_label or ''
    if not resolved_label:
        resolved_label = _context_for_team(team)

    if not resolved_label:
        return None

    if schedule and (label_is_placeholder or schedule.stage_label == resolved_label):
        grade = TeamGrade.objects.filter(
            team=team,
            semester=semester_obj,
            scope=TeamGrade.SCOPE_CAPSTONE,
            schedule=schedule,
        ).first()
        if grade is not None:
            return grade

    if stage_label and not label_is_placeholder:
        return (
            TeamGrade.objects.filter(
                team=team,
                semester=semester_obj,
                scope=TeamGrade.SCOPE_CAPSTONE,
                stage_label=resolved_label,
            )
            .order_by('-updated_at', '-id')
            .first()
        )

    return (
        TeamGrade.objects.filter(
            team=team,
            semester=semester_obj,
            scope=TeamGrade.SCOPE_CAPSTONE,
            stage_label=resolved_label,
        )
        .order_by('-updated_at', '-id')
        .first()
    )



def _cleanup_stale_capstone_grades_for_team(canonical, team, semester):
    if canonical.scope != TeamGrade.SCOPE_CAPSTONE:
        return
    semester_id = semester.pk if hasattr(semester, 'pk') else semester
    stale_grades = TeamGrade.objects.filter(
        team_id=team.pk,
        semester_id=semester_id,
        scope=TeamGrade.SCOPE_CAPSTONE,
    ).exclude(pk=canonical.pk)

    for stale in stale_grades:
        if stale.schedule_id:
            continue
        if not _is_unscheduled_placeholder_label(stale.stage_label):
            continue
        if _grade_has_score_data(stale):
            _merge_stale_grade(stale, canonical)
        else:
            stale.delete()

    canonical.refresh_from_db()
    from .models import PeerEvaluationSubmission

    if PeerEvaluationSubmission.objects.filter(team_grade=canonical).exists():
        from .peer_eval import sync_peer_summaries

        sync_peer_summaries(canonical)


def resolve_canonical_capstone_grade(grade):
    if grade is None:
        return None
    if grade.scope != TeamGrade.SCOPE_CAPSTONE:
        return grade
    canonical = canonical_capstone_grade_for_team(grade.team, grade.semester, grade.stage_label)
    if canonical is None:
        return grade
    return canonical


def adviser_capstone_grades_for_user(user):
    """Canonical capstone grade rows for teams and stages advised by user."""
    grades = (
        grade_queryset()
        .filter(team__adviser=user, scope=TeamGrade.SCOPE_CAPSTONE)
        .select_related('team', 'team__semester')
        .order_by('team__name', 'stage_label')
    )
    seen_grade_ids = set()
    canonical_rows = []
    for grade in grades:
        canonical = resolve_canonical_capstone_grade(grade)
        if canonical is not None and canonical.panel_only_evaluation:
            continue
        if canonical is not None and canonical.id not in seen_grade_ids:
            seen_grade_ids.add(canonical.id)
            canonical_rows.append(canonical)
    return canonical_rows


def _is_stale_placeholder(stale, canonical, schedule):
    if stale.pk == canonical.pk:
        return False
    if stale.schedule_id and stale.schedule_id != schedule.id:
        return False
    if stale.schedule_id is not None:
        return False
    if stale.stage_label == canonical.stage_label:
        return False
    return _is_unscheduled_placeholder_label(stale.stage_label)


def _cleanup_stale_grades_for_schedule(canonical, schedule):
    if schedule.scope == TeamGrade.SCOPE_CAPSTONE:
        _cleanup_stale_capstone_grades_for_team(canonical, schedule.team, schedule.semester)
        return

    stale_grades = TeamGrade.objects.filter(
        team_id=schedule.team_id,
        semester_id=schedule.semester_id,
        scope=schedule.scope,
    ).exclude(pk=canonical.pk)

    for stale in stale_grades:
        if not _is_stale_placeholder(stale, canonical, schedule):
            continue
        if _grade_has_score_data(stale):
            _merge_stale_grade(stale, canonical)
        else:
            stale.delete()


def _is_stale_unscheduled_placeholder(stale, canonical):
    if stale.pk == canonical.pk:
        return False
    if stale.schedule_id is not None:
        return False
    if stale.stage_label == canonical.stage_label:
        return False
    return _is_unscheduled_placeholder_label(stale.stage_label)


def _cleanup_stale_grades_for_unscheduled_team(canonical, team):
    scope = _scope_for_team(team)
    if scope == TeamGrade.SCOPE_CAPSTONE:
        _cleanup_stale_capstone_grades_for_team(canonical, team, team.semester)
        return

    stale_grades = TeamGrade.objects.filter(
        team_id=team.pk,
        semester_id=team.semester_id,
        scope=scope,
    ).exclude(pk=canonical.pk)

    for stale in stale_grades:
        if not _is_stale_unscheduled_placeholder(stale, canonical):
            continue
        if _grade_has_score_data(stale):
            _merge_stale_grade(stale, canonical)
        else:
            stale.delete()


def _pit_event_config_for_schedule(schedule):
    if not schedule or schedule.scope != TeamGrade.SCOPE_PIT:
        return None
    from defense.scheduler.pit_config import get_pit_event_config

    return get_pit_event_config(schedule.semester, schedule.event_name or schedule.stage_label, year_level=schedule.team.year_level)


def _identity_for_schedule(schedule):
    if schedule.scope == TeamGrade.SCOPE_CAPSTONE:
        return {
            'defense_stage': schedule.defense_stage if schedule.defense_stage_id else None,
            'pit_event_config': None,
        }
    return {
        'defense_stage': None,
        'pit_event_config': _pit_event_config_for_schedule(schedule),
    }


def _lookup_grade_for_schedule(schedule, stage_label):
    identity = _identity_for_schedule(schedule)
    base = TeamGrade.all_objects.filter(
        team=schedule.team,
        semester=schedule.semester,
        scope=schedule.scope,
        project_version=schedule.project_version,
    )
    if identity['defense_stage'] is not None:
        grade = base.filter(defense_stage=identity['defense_stage']).order_by('-updated_at', '-id').first()
        if grade is not None:
            return grade, identity
    if identity['pit_event_config'] is not None:
        grade = base.filter(pit_event_config=identity['pit_event_config']).order_by('-updated_at', '-id').first()
        if grade is not None:
            return grade, identity

    legacy = base.filter(stage_label__iexact=stage_label)
    if identity['defense_stage'] is not None:
        legacy = legacy.filter(defense_stage__isnull=True)
    if identity['pit_event_config'] is not None:
        legacy = legacy.filter(pit_event_config__isnull=True)
    return legacy.order_by('-updated_at', '-id').first(), identity


def _snapshot_attempt(grade, user=None):
    """Snapshot current scores and verdict into GradeAttemptHistory before re-defense overwrite."""
    from .models import GradeAttemptHistory

    attempt_num = grade.attempt_count or 1
    if GradeAttemptHistory.objects.filter(team_grade=grade, attempt_number=attempt_num).exists():
        return None

    return GradeAttemptHistory.objects.create(
        team_grade=grade,
        assessment_policy=grade.schedule.assessment_policy if grade.schedule_id else {},
        outcome_metadata=grade.outcome_metadata,
        student_scores=[{'student_id': row.student_id, 'name': display_name(row.student),
            **{field: str(getattr(row, field)) if getattr(row, field) is not None else None
               for field in ('panel_score', 'adviser_score', 'peer_score', 'final_grade')}}
            for row in grade.student_grades.select_related('student').order_by('student_id')],
        attempt_number=attempt_num,
        project_version=grade.project_version,
        project_title=grade.project_title_snapshot or grade.team.project_title,
        revisions_cleared_at=grade.revisions_cleared_at,
        clearance_remarks=grade.clearance_remarks,
        schedule=grade.schedule,
        panel_score=grade.panel_score,
        adviser_score=grade.adviser_score,
        peer_score=grade.peer_score,
        final_grade=grade.final_grade,
        panel_weight=grade.panel_weight,
        adviser_weight=grade.adviser_weight,
        peer_weight=grade.peer_weight,
        verdict=getattr(grade, 'verdict', '') or '',
        verdict_remarks=getattr(grade, 'verdict_remarks', '') or '',
        verdict_by=getattr(grade, 'verdict_by', None),
        verdict_at=getattr(grade, 'verdict_at', None),
        revision_deadline=getattr(grade, 'revision_deadline', None),
        snapshotted_by=user,
    )




class GradeContextService:
    """Central resolver for TeamGrade lifecycle operations."""

    @staticmethod
    @transaction.atomic
    def get_or_create_for_schedule(schedule, *, repair_placeholders=True):
        # Serialize hearing replacement with verdict changes.
        StudentTeam.objects.select_for_update().get(pk=schedule.team_id)
        from student_teams.models import TeamTermParticipation
        if schedule.scope == 'capstone' and TeamTermParticipation.objects.filter(
                team_id=schedule.team_id, semester_id=schedule.semester_id, closed_at__isnull=False).exists():
            grade, _identity = _lookup_grade_for_schedule(schedule, schedule.stage_label)
            return grade, False, False
        from repository.deliverables.concepts import bind_schedule
        bind_schedule(schedule)
        stage_label = schedule.stage_label or 'Defense'
        weights = weights_for_schedule(schedule)
        grade, identity = _lookup_grade_for_schedule(schedule, stage_label)
        created = grade is None
        if created:
            grade = TeamGrade.objects.create(
                team=schedule.team,
                semester=schedule.semester,
                scope=schedule.scope,
                stage_label=stage_label,
                schedule=schedule,
                defense_stage=identity['defense_stage'],
                pit_event_config=identity['pit_event_config'],
                **weights,
            )
            if repair_placeholders:
                _cleanup_stale_grades_for_schedule(grade, schedule)
            return grade, created, True

        changed = False
        if grade.schedule_id != schedule.id:
            if grade.attempt_history.filter(schedule=schedule).exists():
                return grade, False, False
            if schedule.scope == 'capstone':
                from student_teams.participation import require_open
                require_open(schedule.team)
            if grade.schedule_id is not None and (
                grade.panel_score is not None
                or grade.final_grade is not None
                or getattr(grade, 'verdict', '')
            ):
                _snapshot_attempt(grade)
                grade.attempt_count = (grade.attempt_count or 1) + 1
                grade.panel_score = None
                grade.panel_score_is_override = False
                from repository.deliverables.concepts import stage_for, enabled
                concept_context = stage_for(schedule.team, schedule.stage_label)
                concept_reassessment = bool(concept_context and (
                    (schedule.scope == 'capstone' and (schedule.assessment_policy or {}).get(
                        'score_carryover', getattr(concept_context, 'score_carryover', 'reassess')) == 'reassess')
                    or (schedule.scope != 'capstone' and enabled(concept_context)
                        and concept_context.concept_config.get('score_carryover', 'reassess') == 'reassess')))
                from .evaluation_policy import PANEL_ONLY_CONCEPT
                concept_reassessment = concept_reassessment or (schedule.assessment_policy or {}).get('evaluation_mode') == PANEL_ONLY_CONCEPT
                if (grade.scope != TeamGrade.SCOPE_CAPSTONE and not enabled(concept_context)) or concept_reassessment:
                    grade.adviser_score = None
                    grade.adviser_score_is_override = False
                    grade.peer_score = None
                    grade.peer_score_is_override = False
                if concept_reassessment:
                    from .models import PeerEvaluationSubmission
                    PeerEvaluationSubmission.objects.filter(team_grade=grade).update(is_void=True)
                    grade.breakdowns.filter(evaluation_type__in=['adviser', 'peer']).update(is_void=True)
                    grade.student_grades.update(adviser_score=None, peer_score=None)
                grade.breakdowns.filter(evaluation_type='panel').update(is_void=True)
                grade.student_grades.update(panel_score=None, final_grade=None)
                grade.final_grade = None
                grade.status = TeamGrade.STATUS_PENDING
                grade.verdict = ''
                grade.outcome_metadata = {}
                grade.verdict_remarks = ''
                grade.verdict_by = None
                grade.verdict_at = None
                grade.revision_deadline = None
                grade.revisions_cleared_at = None
                grade.revisions_cleared_by = None
                grade.clearance_remarks = ''
                grade.compliance_review_date = None
                grade.redefense_verification_required = False
                grade.redefense_verified_at = None
                grade.redefense_verified_by = None
                grade.published_at = None
                grade.published_by = None
            grade.schedule = schedule
            changed = True
        if grade.defense_stage_id != (identity['defense_stage'].id if identity['defense_stage'] else None):
            grade.defense_stage = identity['defense_stage']
            changed = True
        if grade.pit_event_config_id != (identity['pit_event_config'].id if identity['pit_event_config'] else None):
            grade.pit_event_config = identity['pit_event_config']
            changed = True
        if stage_label and grade.stage_label != stage_label:
            grade.stage_label = stage_label
            changed = True
        if grade.status not in TeamGrade.LOCKED_STATUSES:
            for field, value in weights.items():
                if getattr(grade, field) != value:
                    setattr(grade, field, value)
                    changed = True
        if changed:
            grade.save()
        if repair_placeholders:
            _cleanup_stale_grades_for_schedule(grade, schedule)
        return grade, created, changed

    @staticmethod
    def get_or_create_unscheduled_team(team, *, stage_label=None, repair_placeholders=True):
        scope = _scope_for_team(team)
        stage_label = (stage_label or _context_for_team(team) or '').strip()
        if not stage_label or stage_label == 'Unscheduled':
            return None, False
        weights = default_weights(scope)
        defense_stage = None
        if scope == TeamGrade.SCOPE_CAPSTONE and not _is_unscheduled_placeholder_label(stage_label):
            from defense.stages.models import DefenseStage

            defense_stage = stage_for_label(stage_label, team=team)
            if defense_stage:
                from student_teams.capstone_lifecycle import latest_stage_assessment, requirement_for_label, stage_cleared
                prior = latest_stage_assessment(team, defense_stage.pk)
                requirement = requirement_for_label(team, stage_label)
                if prior and prior.semester_id != team.semester_id and requirement and stage_cleared(team, requirement, prior):
                    return None, False
        lookup = {
            'team': team,
            'semester': team.semester,
            'scope': scope,
        }
        if defense_stage is not None:
            lookup['defense_stage'] = defense_stage
            legacy = TeamGrade.objects.filter(
                team=team,
                semester=team.semester,
                scope=scope,
                defense_stage__isnull=True,
                stage_label__iexact=stage_label,
            ).order_by('-updated_at', '-id').first()
            if legacy is not None:
                legacy.defense_stage = defense_stage
                legacy.save()
                if repair_placeholders:
                    _cleanup_stale_grades_for_unscheduled_team(legacy, team)
                return legacy, False
        else:
            lookup['stage_label'] = stage_label
        grade, created = TeamGrade.objects.get_or_create(
            **lookup,
            defaults={
                'stage_label': stage_label,
                **weights,
            },
        )
        if repair_placeholders:
            _cleanup_stale_grades_for_unscheduled_team(grade, team)
        return grade, created

    @staticmethod
    def get_for_panel_submission(schedule, panelist=None):
        return GradeContextService.get_or_create_for_schedule(schedule)[0]

    @staticmethod
    def get_for_guest_panel_submission(schedule, guest=None):
        return GradeContextService.get_or_create_for_schedule(schedule)[0]

    @staticmethod
    def get_for_current_student_peer_context(team, stage_label=None, create_if_missing=False):
        scope = _scope_for_team(team)
        target_stage = (stage_label or _context_for_team(team) or '').strip()
        if scope == TeamGrade.SCOPE_CAPSTONE:
            grade = canonical_capstone_grade_for_team(team, team.semester, stage_label=target_stage)
            if grade is not None:
                return resolve_canonical_capstone_grade(grade)
            if create_if_missing and target_stage and not _is_unscheduled_placeholder_label(target_stage):
                grade, _created = GradeContextService.get_or_create_unscheduled_team(team, stage_label=target_stage)
                return resolve_canonical_capstone_grade(grade) if grade else None
            return None

        grades = list(
            TeamGrade.objects.filter(team=team, scope=scope)
            .select_related('semester', 'pit_event_config')
            .order_by('-updated_at', '-id')
        )
        if target_stage:
            grades = [
                g for g in grades
                if (g.stage_label and g.stage_label.strip().lower() == target_stage.lower())
                or (g.pit_event_config and g.pit_event_config.event_name.strip().lower() == target_stage.lower())
            ]
        if len(grades) == 1:
            return grades[0]
        if len(grades) > 1:
            open_grades = [
                grade
                for grade in grades
                if group_settings_for_grade(grade).get('peer_grading_enabled')
            ]
            if len(open_grades) == 1:
                return open_grades[0]
            raise ValidationError({
                'pit_event_config_id': 'PIT peer evaluation requires a single open event context.'
            })
        if create_if_missing and target_stage and not _is_unscheduled_placeholder_label(target_stage):
            grade, _created = GradeContextService.get_or_create_unscheduled_team(team, stage_label=target_stage)
            return grade
        return None

    @staticmethod
    @transaction.atomic
    def get_for_adviser_context(adviser, grade):
        if grade.team.adviser_id != getattr(adviser, 'id', None):
            raise ValidationError({'grade': 'This grade does not belong to one of your advised teams.'})
        canonical = resolve_canonical_capstone_grade(grade)
        _cleanup_stale_capstone_grades_for_team(canonical, canonical.team, canonical.semester)
        return canonical

    @staticmethod
    def _lock_for_finalization(grade):
        # Activation locks the team before capturing/closing its source term.
        # Reload the assessment under that same lock before checking editability.
        StudentTeam.objects.select_for_update().get(pk=grade.team_id)
        schedule_id = TeamGrade.objects.values_list('schedule_id', flat=True).get(pk=grade.pk)
        if schedule_id:
            DefenseSchedule.objects.select_for_update().get(pk=schedule_id)
        return TeamGrade.objects.select_for_update(of=('self',)).select_related(
            'team', 'schedule', 'semester', 'defense_stage', 'pit_event_config').get(pk=grade.pk)

    @staticmethod
    @transaction.atomic
    def finalize_for_archive(grade, user=None):
        grade = GradeContextService._lock_for_finalization(grade)
        from .defense_workflow import require_current
        require_current(grade)
        old_values = {
            **grade_audit_values(
                grade,
                status=grade.status,
                final_grade=str(grade.final_grade) if grade.final_grade is not None else None,
            ),
        }
        grade.recalculate()
        if not grade.is_complete:
            raise ValidationError({'status': 'Only complete grades can be finalized for archive.'})
        if not team_grading_readiness(grade, grade.semester, grade.scope)['ready']:
            raise ValidationError('Complete every required evaluator before finalizing this defense.')
        from repository.deliverables.pit_decisions import completion_blocker
        concept_blocker = completion_blocker(grade)
        if concept_blocker:
            raise ValidationError(concept_blocker)
        verdict = grade.verdict if grade.uses_defense_verdict else ''
        from .defense_workflow import passed_and_cleared
        if grade.uses_defense_verdict and not passed_and_cleared(grade):
            raise ValidationError({'status': 'Defense approval and required revision clearance are needed before archiving.'})
        from repository.deliverables.concepts import enabled as concepts_enabled, context_for_grade
        if grade.uses_defense_verdict or concepts_enabled(context_for_grade(grade)):
            from repository.deliverables.services import post_deliverables_complete
            lbl = grade.defense_stage.label if grade.defense_stage_id else grade.stage_label
            if not post_deliverables_complete(grade.team, lbl):
                raise ValidationError({'deliverables': 'All required post-defense deliverables must be approved by the adviser before archiving.'})
        if grade.is_capstone and not verdict and (grade.final_grade is None or grade.final_grade < PASS_GRADE_THRESHOLD):
            raise ValidationError({'status': 'Only passed grades can be finalized for archive.'})
        if grade.status == TeamGrade.STATUS_PUBLISHED:
            return grade

        grade.status = TeamGrade.STATUS_PUBLISHED
        grade.published_by = user
        grade.published_at = timezone.now()
        grade.save()
        log_high_impact_action(
            category=SystemAuditLog.CATEGORY_GRADE_CENTER,
            action='grade.finalize_for_archive',
            target=grade,
            actor=user,
            strict=True,
            old_values=old_values,
            new_values=grade_audit_values(
                grade,
                status=grade.status,
                final_grade=str(grade.final_grade) if grade.final_grade is not None else None,
            ),
        )

        if grade.schedule_id and grade.schedule.status != DefenseSchedule.STATUS_DONE:
            from defense.scheduler.services import transition_schedule_status
            transition_schedule_status(
                grade.schedule,
                DefenseSchedule.STATUS_DONE,
                actor=user,
                reason='grade_finalized'
            )

        _apply_team_result_from_grade(grade)
        return grade

    @staticmethod
    @transaction.atomic
    def publish(grade, user=None):
        grade = GradeContextService._lock_for_finalization(grade)
        from .defense_workflow import require_current, passed_and_cleared
        require_current(grade)
        from repository.deliverables.pit_decisions import completion_blocker
        concept_blocker = completion_blocker(grade)
        if concept_blocker:
            raise ValidationError(concept_blocker)
        if grade.uses_defense_verdict and not (
            passed_and_cleared(grade) or grade.verdict in (TeamGrade.VERDICT_FAILED, TeamGrade.VERDICT_PROJECT_REJECTED)
        ):
            raise ValidationError('Resolve the panel outcome and any re-defense or revision clearance before publishing.')
        if not team_grading_readiness(grade, grade.semester, grade.scope)['ready']:
            raise ValidationError('Complete every required evaluator and grading component before publishing.')
        grade.publish(user=user)
        if grade.schedule_id and grade.schedule.status != DefenseSchedule.STATUS_DONE:
            from defense.scheduler.services import transition_schedule_status
            transition_schedule_status(
                grade.schedule,
                DefenseSchedule.STATUS_DONE,
                actor=user,
                reason='grade_published'
            )

        _apply_team_result_from_grade(grade)
        return grade

    @staticmethod
    def grade_ready_for_archive(team, *, scope, semester=None, defense_stage_id=None, pit_event_config_id=None, stage_label=None):
        if not team:
            return None
        if semester is None:
            semester = team.semester if getattr(team, 'semester_id', None) else active_semester()
        grades = TeamGrade.objects.filter(
            team=team,
            scope=scope,
            status=TeamGrade.STATUS_PUBLISHED,
            final_grade__isnull=False,
        )
        if scope == TeamGrade.SCOPE_CAPSTONE:
            grades = grades.filter(Q(verdict=TeamGrade.VERDICT_APPROVED) | Q(
                verdict=TeamGrade.VERDICT_APPROVED_WITH_REVISIONS, revisions_cleared_at__isnull=False))
        if semester:
            grades = grades.filter(semester=semester)
        if defense_stage_id:
            grades = grades.filter(defense_stage_id=defense_stage_id)
        elif pit_event_config_id:
            grades = grades.filter(pit_event_config_id=pit_event_config_id)
        elif stage_label:
            grades = grades.filter(stage_label=stage_label)
        from .defense_workflow import passed_and_cleared
        from repository.deliverables.services import post_deliverables_complete
        return next((grade for grade in grades.order_by('-updated_at')
                     if not grade.uses_defense_verdict or (
                         passed_and_cleared(grade) and post_deliverables_complete(grade.team, grade.stage_label))), None)

def _sync_grade_for_schedule(schedule, *, repair_placeholders=True):
    return GradeContextService.get_or_create_for_schedule(
        schedule,
        repair_placeholders=repair_placeholders,
    )


def _sync_unscheduled_team(team, *, repair_placeholders=True):
    return GradeContextService.get_or_create_unscheduled_team(
        team,
        repair_placeholders=repair_placeholders,
    )


@transaction.atomic
def sync_missing_grade_rows(user=None, *, repair_placeholders=True):
    created = 0
    updated = 0

    for schedule in schedule_queryset_for_user(user):
        _, made, changed = _sync_grade_for_schedule(
            schedule,
            repair_placeholders=repair_placeholders,
        )
        if made:
            created += 1
        elif changed:
            updated += 1

    semester = active_semester()
    if semester is not None:
        scheduled_team_ids = set(
            DefenseSchedule.objects.filter(
                semester=semester,
                status__in=ACTIVE_SCHEDULE_STATUSES,
            ).values_list('team_id', flat=True)
        )
        teams = StudentTeam.objects.select_related('semester', 'leader', 'adviser').filter(
            semester=semester,
        ).exclude(pk__in=scheduled_team_ids)
        if _is_pit_lead_only(user):
            teams = teams.filter(
                level__icontains='PIT',
                year_level=getattr(user, 'pit_lead_year', None),
            ).exclude(year_level='3rd Year', semester__label=Semester.SECOND)

        for team in teams:
            _, made = _sync_unscheduled_team(
                team,
                repair_placeholders=repair_placeholders,
            )
            if made:
                created += 1

    return {'created': created, 'updated': updated}


def _stage_grading_config_for_grade(grade):
    from defense.stages.grading_config import get_or_create_stage_grading_config
    from defense.stages.models import DefenseStage

    stage = None
    if grade.defense_stage_id:
        stage = grade.defense_stage
    elif grade.schedule and grade.schedule.defense_stage_id:
        stage = grade.schedule.defense_stage
    else:
        stage = stage_for_label(grade.stage_label, semester=grade.semester)
    if stage is None:
        return None
    return get_or_create_stage_grading_config(stage, grade.semester)


@read_memoize
def find_matching_rubric(grade, evaluation_type):
    if grade.scope == TeamGrade.SCOPE_CAPSTONE:
        if evaluation_type == Rubric.EVAL_PANEL and grade.schedule and grade.schedule.rubric_id:
            return grade.schedule.rubric
        config = _stage_grading_config_for_grade(grade)
        if config is not None:
            if evaluation_type == Rubric.EVAL_PANEL and config.panel_rubric_id:
                return (
                    Rubric.objects.select_related('defense_stage')
                    .prefetch_related('criteria')
                    .filter(pk=config.panel_rubric_id)
                    .first()
                )
            if evaluation_type == Rubric.EVAL_ADVISER and config.adviser_rubric_id:
                return (
                    Rubric.objects.select_related('defense_stage')
                    .prefetch_related('criteria')
                    .filter(pk=config.adviser_rubric_id)
                    .first()
                )
            if evaluation_type == Rubric.EVAL_PEER and config.peer_rubric_id:
                return (
                    Rubric.objects.select_related('defense_stage')
                    .prefetch_related('criteria')
                    .filter(pk=config.peer_rubric_id)
                    .first()
                )

    elif evaluation_type == Rubric.EVAL_PANEL and grade.schedule and grade.schedule.rubric_id:
        return grade.schedule.rubric

    queryset = (
        Rubric.objects.select_related('defense_stage')
        .prefetch_related('criteria')
        .filter(
            semester=grade.semester,
            scope=grade.scope,
            evaluation_type=evaluation_type,
            status=Rubric.STATUS_PUBLISHED,
        )
    )
    if grade.scope == TeamGrade.SCOPE_CAPSTONE:
        if grade.defense_stage_id:
            queryset = queryset.filter(defense_stage=grade.defense_stage)
        elif grade.schedule and grade.schedule.defense_stage_id:
            queryset = queryset.filter(defense_stage=grade.schedule.defense_stage)
        else:
            queryset = queryset.filter(defense_stage__label=grade.stage_label)
        return queryset.order_by('-updated_at', 'name').first()

    if evaluation_type == Rubric.EVAL_PEER:
        from defense.scheduler.pit_config import peer_rubric_for_pit_event

        rubric = grade.pit_event_config.peer_rubric if grade.pit_event_config_id else None
        if rubric is None:
            rubric = peer_rubric_for_pit_event(grade.semester, grade.stage_label, year_level=grade.team.year_level)
        if rubric is not None:
            return (
                Rubric.objects.select_related('defense_stage')
                .prefetch_related('criteria')
                .filter(pk=rubric.pk)
                .first()
            )

    return queryset.order_by('-updated_at', 'name').first()


def _evaluation_type_label(evaluation_type):
    return {
        Rubric.EVAL_PANEL: 'panel',
        Rubric.EVAL_ADVISER: 'adviser',
        Rubric.EVAL_PEER: 'peer',
    }.get(evaluation_type, 'grading')


def _configured_rubric_for_grade(grade, evaluation_type):
    if grade.scope == TeamGrade.SCOPE_CAPSTONE:
        if evaluation_type == Rubric.EVAL_PANEL and grade.schedule and grade.schedule.rubric_id:
            return grade.schedule.rubric
        config = _stage_grading_config_for_grade(grade)
        if config is None:
            return None
        if evaluation_type == Rubric.EVAL_PANEL:
            return config.panel_rubric
        if evaluation_type == Rubric.EVAL_ADVISER:
            return config.adviser_rubric
        if evaluation_type == Rubric.EVAL_PEER:
            return config.peer_rubric
        return None

    if evaluation_type == Rubric.EVAL_PANEL and grade.schedule and grade.schedule.rubric_id:
        return grade.schedule.rubric
    config = grade.pit_event_config if grade.pit_event_config_id else None
    if config is None:
        from defense.scheduler.pit_config import get_pit_event_config

        config = get_pit_event_config(grade.semester, grade.stage_label, year_level=grade.team.year_level)
    if config is None:
        return None
    if evaluation_type == Rubric.EVAL_PANEL:
        return config.panel_rubric
    if evaluation_type == Rubric.EVAL_PEER:
        return config.peer_rubric
    return None


def require_matching_rubric(grade, evaluation_type):
    rubric = _configured_rubric_for_grade(grade, evaluation_type)
    label = _evaluation_type_label(evaluation_type)
    if rubric is None:
        raise ValidationError({
            'rubric': f'Configure a published {label} rubric before grading this team.'
        })
    if rubric.status != Rubric.STATUS_PUBLISHED:
        raise ValidationError({
            'rubric': f'Configure a published {label} rubric before grading this team.'
        })
    if not rubric.criteria.exists():
        raise ValidationError({
            'rubric': f'The configured {label} rubric must have at least one criterion.'
        })
    return rubric


def assigned_adviser_rubric_payload(grade):
    rubric = None if grade.panel_only_evaluation else find_matching_rubric(grade, Rubric.EVAL_ADVISER)
    if rubric is None:
        return {
            'assigned_adviser_rubric_id': None,
            'assigned_adviser_rubric_name': None,
            'assigned_adviser_rubric_scale': None,
            'assigned_adviser_rubric_target_type': 'team',
            'assigned_adviser_criteria': [],
        }
    criteria = [
        {
            'id': criterion.id,
            'name': criterion.name,
            'section': criterion.section,
            'scale': criterion.scale,
            'description': criterion.description,
            'max_score': criterion.max_score,
            'weight': str(criterion.weight),
            'display_order': criterion.display_order,
            'target_type': criterion.target_type,
        }
        for criterion in rubric.criteria.all().order_by('display_order', 'id')
    ]
    return {
        'assigned_adviser_rubric_id': rubric.id,
        'assigned_adviser_rubric_name': rubric.name,
        'assigned_adviser_rubric_scale': rubric.scale,
        'assigned_adviser_rubric_target_type': rubric.target_type,
        'assigned_adviser_criteria': criteria,
    }

def rebuild_component_breakdown(grade, evaluation_type, ratio):
    rubric = require_matching_rubric(grade, evaluation_type)
    rows = [
        {
            'name': criterion.name,
            'section': getattr(criterion, 'section', '') or '',
            'max_score': Decimal(str(criterion.max_score)),
            'weight': criterion.weight,
            'display_order': criterion.display_order,
        }
        for criterion in rubric.criteria.all()
    ]

    GradeBreakdown.objects.filter(team_grade=grade, evaluation_type=evaluation_type).delete()
    breakdowns = []
    total = Decimal('0.00')
    max_total = Decimal('0.00')
    for row in rows:
        max_score = Decimal(row['max_score'])
        score = (max_score * ratio).quantize(Decimal('0.01'))
        total += score
        max_total += max_score
        breakdowns.append(
            GradeBreakdown(
                team_grade=grade,
                rubric=rubric,
                evaluation_type=evaluation_type,
                criterion_name=row['name'],
                section_snapshot=row['section'],
                score=score,
                max_score=max_score,
                weight_snapshot=row['weight'],
                display_order=row['display_order'],
            )
        )
    GradeBreakdown.objects.bulk_create(breakdowns)
    return panelist_percentage_from_breakdowns(breakdowns)



def group_settings_key(scope, stage_label):
    return f'{scope}|{(stage_label or "").strip()}'


def _default_group_settings(scope, stage_label):
    return {
        'scope': scope,
        'defense_stage_id': None,
        'pit_event_config_id': None,
        'stage_label': stage_label or '',
        'is_officially_complete': False,
        'peer_grading_enabled': False,
    }


def _pit_group_settings(semester, stage_label=None, *, pit_event_config=None):
    from defense.scheduler.pit_config import get_pit_event_config, pit_event_config_payload

    config = pit_event_config or get_pit_event_config(semester, stage_label)
    if config is None:
        return _default_group_settings(TeamGrade.SCOPE_PIT, stage_label)
    payload = pit_event_config_payload(config)
    return {
        'scope': TeamGrade.SCOPE_PIT,
        'pit_event_config_id': config.id,
        'year_level': config.year_level,
        'defense_stage_id': None,
        'stage_label': config.event_name,
        'is_officially_complete': payload['is_officially_complete'],
        'peer_grading_enabled': payload['peer_grading_enabled'],
        'panel_weight': payload['panel_weight'],
        'peer_weight': payload['peer_weight'],
        'peer_complete_team_count': 0,
        'peer_total_team_count': 0,
    }


def _capstone_group_settings(semester, stage_label=None, *, defense_stage=None):
    from defense.stages.grading_config import get_or_create_stage_grading_config, grading_config_payload
    from defense.stages.models import DefenseStage

    stage = defense_stage or stage_for_label(stage_label, semester=semester)
    if stage is None:
        return _default_group_settings(TeamGrade.SCOPE_CAPSTONE, stage_label)
    config = get_or_create_stage_grading_config(stage, semester)
    payload = grading_config_payload(config)
    return {
        'scope': TeamGrade.SCOPE_CAPSTONE,
        'defense_stage_id': stage.id,
        'pit_event_config_id': None,
        'stage_label': stage.label,
        'is_officially_complete': payload['is_officially_complete'],
        'peer_grading_enabled': payload['peer_grading_enabled'],
        'panel_weight': payload['panel_weight'],
        'adviser_weight': payload['adviser_weight'],
        'peer_weight': payload['peer_weight'],
        'peer_complete_team_count': 0,
        'peer_total_team_count': 0,
    }


@read_memoize(copy=True)
def group_settings_for_grade(grade):
    if grade.scope == TeamGrade.SCOPE_PIT:
        return _pit_group_settings(
            grade.semester,
            grade.stage_label,
            pit_event_config=grade.pit_event_config if grade.pit_event_config_id else None,
        )
    return _capstone_group_settings(
        grade.semester,
        grade.stage_label,
        defense_stage=grade.defense_stage if grade.defense_stage_id else None,
    )


def build_group_settings_map(grades_queryset, semester, *, user=None):
    if semester is None:
        return {}
    from defense.scheduler.models import PitEventGradingConfig
    from defense.stages.models import DefenseStage

    result = {}

    def _put(scope, label, *, defense_stage=None, pit_event_config=None):
        key = group_settings_key(scope, label)
        if key in result:
            return
        if scope == TeamGrade.SCOPE_PIT:
            item = _pit_group_settings(semester, label, pit_event_config=pit_event_config)
            cfg = pit_event_config
        else:
            item = _capstone_group_settings(semester, label, defense_stage=defense_stage)
            cfg = defense_stage
        counts = grading_readiness_counts_for_group(semester, scope, label, config=cfg, grades_queryset=grades_queryset)
        item.update(counts)
        result[key] = item

    for scope, stage_label, defense_stage_id, pit_event_config_id in grades_queryset.order_by().values_list(
        'scope',
        'stage_label',
        'defense_stage_id',
        'pit_event_config_id',
    ).distinct():
        defense_stage = None
        pit_event_config = None
        if defense_stage_id:
            defense_stage = DefenseStage.objects.filter(pk=defense_stage_id).first()
        if pit_event_config_id:
            pit_event_config = PitEventGradingConfig.objects.filter(pk=pit_event_config_id).first()
        _put(
            scope,
            (stage_label or '').strip(),
            defense_stage=defense_stage,
            pit_event_config=pit_event_config,
        )

    from authentication_access_control.scopes import is_admin_user, is_pit_lead_only
    from defense.scheduler.event_scope import pit_events_for_user
    if is_admin_user(user):
        from defense.stages.context import stages_for_semester
        for stage in stages_for_semester(semester).filter(is_active=True):
            _put(TeamGrade.SCOPE_CAPSTONE, stage.label, defense_stage=stage)
    if is_admin_user(user) or is_pit_lead_only(user):
        for config in pit_events_for_user(user, semester=semester):
            _put(TeamGrade.SCOPE_PIT, config.event_name, pit_event_config=config)

    return result


class IncompleteGradingTeamsError(Exception):
    """Raised when officially complete is blocked by incomplete team grading."""

    def __init__(self, teams):
        self.teams = teams
        super().__init__('One or more teams have incomplete grading.')


def _apply_team_result_from_grade(grade):
    if grade.scope == TeamGrade.SCOPE_CAPSTONE and grade.defense_stage_id:
        mark_stage_result(grade, user=grade.published_by)
        return

    if grade.uses_defense_verdict:
        from .defense_workflow import passed_and_cleared
        next_status = (StudentTeam.STATUS_FAILED if grade.result == 'failed'
                       else StudentTeam.STATUS_APPROVED if passed_and_cleared(grade)
                       else StudentTeam.STATUS_PENDING)
        if grade.team.status != next_status:
            grade.team.status = next_status
            grade.team.save(update_fields=['status', 'updated_at'])
        return

    # PIT retains the latest event's score indicator. Eligibility must never
    # depend on it, and it is not the student's actual semester grade.
    next_status = (
        StudentTeam.STATUS_APPROVED
        if grade.final_grade is not None and grade.final_grade >= PASS_GRADE_THRESHOLD
        else StudentTeam.STATUS_FAILED
    )
    if grade.team.status != next_status:
        grade.team.status = next_status
        grade.team.save(update_fields=['status', 'updated_at'])


def _mark_schedule_done_from_grade(grade):
    if grade.schedule_id and grade.schedule.status != DefenseSchedule.STATUS_DONE:
        grade.schedule.status = DefenseSchedule.STATUS_DONE
        grade.schedule.save(update_fields=['status', 'updated_at'])


def finalize_passed_grade_for_archive(grade, user=None):
    return GradeContextService.finalize_for_archive(grade, user=user)


def _empty_auto_finalize_result():
    return {
        'ready_for_archive_count': 0,
        'published_count': 0,
        'skipped_incomplete': 0,
        'skipped_below_threshold': 0,
    }


def peer_required_for_grade(grade, semester, scope, config):
    if grade.panel_only_evaluation:
        return False
    from .peer_eval import peer_submission_count

    peer_w = grade.peer_weight if grade.schedule_id and (grade.schedule.assessment_policy or {}).get('weights') else getattr(config, 'peer_weight', None)
    if peer_w is None:
        peer_w = getattr(grade, 'peer_weight', 20)

    if peer_w <= 0:
        return False

    if scope == TeamGrade.SCOPE_PIT:
        return True

    if getattr(semester, 'capstone_peer_evaluation_enabled', True):
        return True

    return peer_submission_count(grade) > 0


def adviser_required_for_grade(grade, semester):
    if grade.panel_only_evaluation:
        return False
    if grade.scope != TeamGrade.SCOPE_CAPSTONE:
        return False
    if grade.adviser_weight <= 0:
        return False
    return bool(getattr(semester, 'capstone_adviser_grading_enabled', True))


def _grading_config_for_grade(grade, semester, scope, config=None):
    if config is not None:
        return config
    if scope == TeamGrade.SCOPE_PIT:
        from defense.scheduler.pit_config import get_pit_event_config

        if grade.pit_event_config_id:
            return grade.pit_event_config
        return get_pit_event_config(semester, grade.stage_label, year_level=grade.team.year_level)

    class _CapstonePlaceholder:
        peer_grading_enabled = False

    return _CapstonePlaceholder()


def _grades_for_group(semester, scope, stage_label, *, config=None, year_level=None):
    label = (stage_label or '').strip()
    grades = TeamGrade.objects.filter(
        semester=semester,
        scope=scope,
    )
    if year_level:
        grades = grades.filter(team__year_level=year_level)
    if scope == TeamGrade.SCOPE_PIT:
        if config is not None:
            grades = grades.filter(team__year_level=config.year_level, team__level__icontains='PIT')
            return grades.filter(
                Q(pit_event_config=config)
                | Q(pit_event_config__isnull=True, stage_label__iexact=getattr(config, 'event_name', label))
            )
        return grades.filter(stage_label__iexact=label)
    if config is not None and getattr(config, 'defense_stage_id', None):
        return grades.filter(
            Q(defense_stage_id=config.defense_stage_id)
            | Q(defense_stage__isnull=True, stage_label__iexact=getattr(config.defense_stage, 'label', label))
        )
    return grades.filter(stage_label__iexact=label)


@read_memoize(copy=True)
def team_grading_readiness(grade, semester, scope, config=None):
    from .peer_eval import is_team_peer_eval_complete, peer_completion_summary

    config = _grading_config_for_grade(grade, semester, scope, config)
    
    is_individual_panel = False
    if grade.schedule and grade.schedule.rubric:
        is_individual_panel = (grade.schedule.rubric.target_type == 'individual')
    elif grade.pit_event_config and grade.pit_event_config.panel_rubric:
        is_individual_panel = (grade.pit_event_config.panel_rubric.target_type == 'individual')

    if is_individual_panel:
        memberships = grade.team.memberships.all()
        sg_by_student = {sg.student_id: sg for sg in grade.student_grades.all()}
        panel_complete = memberships.exists() and all(
            m.student_id in sg_by_student and sg_by_student[m.student_id].panel_score is not None
            for m in memberships
        )
    else:
        panel_complete = grade.panel_score is not None
    from .corrections import evaluator_completion
    completion = evaluator_completion(grade)
    from .outcome_rules import policy_for
    if policy_for(grade.schedule).get('version') == 1:
        panel_complete = bool(completion['required'] and completion['submitted'] == completion['required'])
    if completion['required']:
        panel_complete = panel_complete and completion['submitted'] == completion['required']

    peer_required = peer_required_for_grade(grade, semester, scope, config=config)
    peer_complete = is_team_peer_eval_complete(grade) if peer_required else True
    adviser_required = adviser_required_for_grade(grade, semester)
    adviser_complete = grade.adviser_score is not None if adviser_required else True

    missing = []
    if not panel_complete:
        missing.append('panel')
    if peer_required and not peer_complete:
        missing.append('peer')
    if adviser_required and not adviser_complete:
        missing.append('adviser')

    summary = peer_completion_summary(grade) if peer_required else {}
    return {
        'panel_complete': panel_complete,
        'panel_evaluators_submitted': completion['submitted'],
        'panel_evaluators_required': completion['required'],
        'peer_complete': peer_complete,
        'adviser_complete': adviser_complete,
        'peer_required': peer_required,
        'adviser_required': adviser_required,
        'ready': not missing,
        'missing_components': missing,
        'submitted': summary.get('submitted', 0),
        'required': summary.get('required', 0),
        'evaluators_done': summary.get('evaluators_done', 0),
        'evaluators_total': summary.get('evaluators_total', 0),
    }


def _completion_grade_rows(queryset):
    """Load the evaluator graph once for the whole completion cohort."""
    return list(grade_review_queryset(queryset).select_related(
        'team__semester', 'semester', 'defense_stage', 'pit_event_config__panel_rubric',
        'schedule__rubric', 'schedule__team',
    ).prefetch_related(
        'team__memberships__student', 'student_grades',
        'schedule__team__memberships', 'schedule__rubric__criteria',
        'schedule__panel_assignments', 'schedule__guest_invitations',
        'schedule__guest_panelist_codes', 'panelist_submissions__criterion_scores', 'panelist_submissions__section_scores',
    ))


def cohort_grading_teams_for_group(
    semester,
    scope,
    stage_label,
    *,
    config=None,
    year_level=None,
    grades_queryset=None,
    grade_rows=None,
):
    grades = grades_queryset
    if grades is None:
        grades = _grades_for_group(
            semester,
            scope,
            stage_label,
            config=config,
            year_level=year_level,
        )
    grades = grade_rows if grade_rows is not None else _completion_grade_rows(grades)
    teams_list = []
    for grade in grades:
        readiness = team_grading_readiness(grade, semester, scope, config)
        missing = list(readiness['missing_components'])
        from .stage_closure import eligible_failure
        from .outcome_rules import automatic_outcomes, outcome_payload
        closure_eligible = eligible_failure(grade)
        from repository.deliverables.pit_decisions import completion_blocker
        concept_blocker = completion_blocker(grade)
        if concept_blocker:
            missing.append('concept_selection')
        is_post_complete = True
        post_completion = None
        if grade.uses_defense_verdict:
            if not grade.verdict:
                from .outcome_rules import deliberation_policy
                missing.append('verdict' if deliberation_policy(grade.schedule) else
                               'concept_selection' if automatic_outcomes(grade.schedule) else 'verdict')
            elif grade.verdict == TeamGrade.VERDICT_FOR_REDEFENSE:
                missing.append('redefense')
            elif grade.verdict in TeamGrade.PASSING_VERDICTS:
                if grade.verdict == TeamGrade.VERDICT_APPROVED_WITH_REVISIONS and not grade.revisions_cleared_at:
                    missing.append('clearance')
                from repository.deliverables.services import post_deliverables_state
                lbl = grade.defense_stage.label if grade.defense_stage_id else grade.stage_label
                post_completion = post_deliverables_state(grade.team, lbl)
                if not post_completion['complete']:
                    is_post_complete = False
                    missing.append('post_defense')
        else:
            from repository.deliverables.services import post_deliverables_state
            post_completion = post_deliverables_state(grade.team, stage_label)
            if not post_completion['complete']:
                is_post_complete = False
                missing.append('post_defense')

        if closure_eligible or grade.closed_as_failed:
            missing = []
        # Signed minutes are configured independently of student uploads and
        # remain required for nonpassing hearings, including closure failures.
        minutes = None
        if scope == TeamGrade.SCOPE_CAPSTONE:
            from defense.minutes.requirements import stage_minutes_requirement
            from defense.stages.models import DefenseStage
            stage = grade.defense_stage or getattr(config, 'defense_stage', None)
            if stage is None:
                stage = stage_for_label(grade.stage_label, semester=grade.semester)
            minutes = stage_minutes_requirement(grade.team, stage)
        minutes_required = bool(minutes and minutes.get('required'))
        minutes_complete = not minutes_required or minutes['completed']
        if not minutes_complete:
            missing.append('minutes')
        rule = outcome_payload(grade) if closure_eligible else None
        teams_list.append(
            {
                'team_id': grade.team_id,
                'team_name': grade.team.name,
                'grade_id': grade.id,
                'closure_failure_eligible': closure_eligible,
                'assessment': rule,
                'missing_components': missing,
                'panel_complete': readiness['panel_complete'],
                'peer_complete': readiness['peer_complete'],
                'adviser_complete': readiness['adviser_complete'],
                'post_defense_complete': is_post_complete,
                'post_defense_completion': post_completion,
                'minutes_required': minutes_required,
                'minutes_complete': minutes_complete,
                'minutes_status': minutes['status'] if minutes_required else 'not_required',
                'minutes_status_label': minutes['status_label'] if minutes_required else 'Not required',
                'submitted': readiness['submitted'],
                'required': readiness['required'],
                'evaluators_done': readiness['evaluators_done'],
                'evaluators_total': readiness['evaluators_total'],
            }
        )
    if scope == TeamGrade.SCOPE_CAPSTONE and config and config.defense_stage.qualifying_score is not None:
        from .stage_closure import unassessed_teams
        teams_list.extend(unassessed_teams(semester, config, {row['team_id'] for row in teams_list}))
    return teams_list


def incomplete_grading_teams_for_group(
    semester,
    scope,
    stage_label,
    *,
    config=None,
    year_level=None,
    grades_queryset=None,
):
    cohort = cohort_grading_teams_for_group(
        semester,
        scope,
        stage_label,
        config=config,
        year_level=year_level,
        grades_queryset=grades_queryset,
    )
    return [t for t in cohort if t['missing_components']]




def grading_readiness_counts_for_group(semester, scope, stage_label, *, config=None, year_level=None, grades_queryset=None,
                                      grade_rows=None):
    group = _grades_for_group(semester, scope, stage_label, config=config, year_level=year_level)
    if grades_queryset is not None:
        group = group.filter(pk__in=grades_queryset.values('pk'))
    grades = grade_rows if grade_rows is not None else _completion_grade_rows(group)
    total = len(grades)
    redefense_teams = [
        {'team_id': grade.team_id, 'team_name': grade.team.name}
        for grade in grades
        if getattr(grade, 'verdict', '') == TeamGrade.VERDICT_FOR_REDEFENSE and not grade.closed_as_failed
    ]
    revision_teams = [
        {'team_id': grade.team_id, 'team_name': grade.team.name}
        for grade in grades
        if getattr(grade, 'verdict', '') == TeamGrade.VERDICT_APPROVED_WITH_REVISIONS and not grade.revisions_cleared_at
    ]
    failing_teams = [
        {'team_id': grade.team_id, 'team_name': grade.team.name}
        for grade in grades
        if getattr(grade, 'result', '') == 'failed'
    ]
    from repository.deliverables.services import post_deliverables_complete
    from .peer_eval import is_team_peer_eval_complete

    ready = 0
    peer_complete = 0
    panel_complete = 0
    adviser_complete = 0
    adviser_required_any = False
    peer_required_any = False
    if not grades and scope == TeamGrade.SCOPE_CAPSTONE:
        # No assessments yet is not an exemption from the stage's configured
        # roles. Once grades exist, their captured policies remain authoritative.
        from .evaluation_policy import concept_stage
        from defense.stages.models import DefenseStage
        from defense.stages.grading_config import default_capstone_weights
        stage = config if isinstance(config, DefenseStage) else getattr(config, 'defense_stage', None)
        stage = stage or stage_for_label(stage_label, semester=semester)
        grading_config = config if getattr(config, 'defense_stage_id', None) else (
            stage.grading_configs.filter(semester=semester).first() if stage else None)
        weights = grading_config.as_weights_dict() if grading_config else default_capstone_weights()
        if not concept_stage(stage):
            adviser_required_any = semester.capstone_adviser_grading_enabled and weights['adviser_weight'] > 0
            peer_required_any = semester.capstone_peer_evaluation_enabled and weights['peer_weight'] > 0
    verdict_complete = 0
    post_deliverables_complete_count = 0

    for grade in grades:
        tr = team_grading_readiness(grade, semester, scope, config)
        if tr['ready']:
            ready += 1
        if tr.get('peer_required'):
            if tr.get('peer_complete'):
                peer_complete += 1
        elif is_team_peer_eval_complete(grade):
            peer_complete += 1
        if tr['panel_complete']:
            panel_complete += 1
        if tr['adviser_required']:
            adviser_required_any = True
            if tr['adviser_complete']:
                adviser_complete += 1
        if tr['peer_required']:
            peer_required_any = True

        if scope == TeamGrade.SCOPE_CAPSTONE:
            if grade.verdict:
                verdict_complete += 1
            lbl = grade.defense_stage.label if grade.defense_stage_id else grade.stage_label
            if post_deliverables_complete(grade.team, lbl):
                post_deliverables_complete_count += 1
        else:
            if post_deliverables_complete(grade.team, stage_label):
                post_deliverables_complete_count += 1

    return {
        'grading_ready_team_count': ready,
        'grading_total_team_count': total,
        'peer_complete_team_count': peer_complete,
        'peer_total_team_count': total,
        'redefense_team_count': len(redefense_teams),
        'redefense_teams': redefense_teams,
        'revision_team_count': len(revision_teams),
        'revision_teams': revision_teams,
        'failing_team_count': len(failing_teams),
        'failing_teams': failing_teams,
        'panel_complete_count': panel_complete,
        'adviser_complete_count': adviser_complete if adviser_required_any else None,
        'adviser_enabled': adviser_required_any,
        'peer_complete_count': peer_complete if peer_required_any else None,
        'peer_enabled': peer_required_any,
        'verdict_complete_count': verdict_complete if scope == TeamGrade.SCOPE_CAPSTONE else None,
        'post_deliverables_complete_count': post_deliverables_complete_count,
    }


def group_completion_readiness(*, semester, scope, stage_label, user):
    """Read the same cohort and grading blockers used by official completion.

    This preflight never creates configs, finalizes grades, or changes schedules.
    """
    label = (stage_label or '').strip()
    year_level = None
    if _is_pit_lead_only(user) and scope != TeamGrade.SCOPE_PIT:
        raise PermissionDenied('PIT leads can only complete PIT events.')
    if scope == TeamGrade.SCOPE_PIT:
        from defense.scheduler.models import PitEventGradingConfig

        config = PitEventGradingConfig.objects.filter(
            semester=semester, event_name__iexact=label,
        ).first()
        if config is None:
            raise ValidationError({'stage_label': 'No PIT event configuration found.'})
        if not _is_pit_event_in_user_scope(config, label, user):
            raise PermissionDenied('PIT leads can only complete PIT events for their assigned year level.')
        if _is_pit_lead_only(user):
            year_level = (user.pit_lead_year or '').strip()
    else:
        from defense.stages.models import DefenseStage, StageGradingConfig

        stage = stage_for_label(label, semester=semester)
        if stage is None:
            raise ValidationError({'stage_label': 'No defense stage found.'})
        config = StageGradingConfig.objects.filter(
            semester=semester, defense_stage=stage,
        ).first()

    group_grades = _grades_for_group(semester, scope, label, config=config, year_level=year_level)
    grade_rows = _completion_grade_rows(group_grades)
    counts = grading_readiness_counts_for_group(
        semester, scope, label, config=config, year_level=year_level, grade_rows=grade_rows,
    )
    cohort = cohort_grading_teams_for_group(
        semester, scope, label, config=config, year_level=year_level, grade_rows=grade_rows,
    )
    incomplete = [t for t in cohort if t['missing_components']]
    is_complete = bool(config and config.is_officially_complete)
    has_unscheduled_placeholders = group_grades.exclude(
        pk__in=grade_review_queryset(group_grades).values('pk'),
    ).exists()
    failures = [row for row in cohort if row.get('closure_failure_eligible')]
    token = None
    if scope == TeamGrade.SCOPE_CAPSTONE and config:
        from .stage_closure import completion_token
        token = completion_token(group_grades, cohort, config)
    from repository.section_concepts.services import completion_blocker
    shared_blocker = completion_blocker(config if scope == TeamGrade.SCOPE_PIT else stage, semester) if config else ''
    return {
        **counts,
        'grading_total_team_count': len(cohort),
        'is_officially_complete': is_complete,
        'can_complete': (counts['grading_total_team_count'] > 0 and not incomplete
                         and not is_complete and not has_unscheduled_placeholders and not shared_blocker),
        'completion_blocker': shared_blocker,
        'incomplete_teams': incomplete,
        'cohort_teams': cohort,
        'failure_candidates': failures,
        'completion_token': token,
        'completion_ready_team_count': len(cohort) - len(incomplete),
    }


def _auto_finalize_passed_grades_in_queryset(grades, user=None):
    """Finalize eligible records; every complete PIT score is eligible."""
    from .peer_eval import is_team_peer_eval_complete, peer_submission_count

    ready_count = 0
    skipped_incomplete = 0
    skipped_below_threshold = 0

    for grade in grades:
        if grade.closed_as_failed:
            continue
        grade.recalculate()
        from repository.deliverables.pit_decisions import completion_blocker
        if completion_blocker(grade):
            skipped_incomplete += 1
            continue
        if peer_submission_count(grade) > 0 and not is_team_peer_eval_complete(grade):
            skipped_incomplete += 1
            continue
        if not grade.is_complete:
            skipped_incomplete += 1
            continue
        verdict = grade.verdict if grade.uses_defense_verdict else ''
        from .defense_workflow import passed_and_cleared
        if grade.uses_defense_verdict and not passed_and_cleared(grade):
            _apply_team_result_from_grade(grade)
            skipped_below_threshold += 1
            continue
        if grade.uses_defense_verdict:
            from repository.deliverables.services import post_deliverables_complete
            lbl = grade.defense_stage.label if grade.defense_stage_id else grade.stage_label
            if not post_deliverables_complete(grade.team, lbl):
                _apply_team_result_from_grade(grade)
                skipped_incomplete += 1
                continue
        if verdict == TeamGrade.VERDICT_FOR_REDEFENSE:
            _mark_schedule_done_from_grade(grade)
            _apply_team_result_from_grade(grade)
            skipped_below_threshold += 1
            continue
        if grade.is_capstone and not verdict and (grade.final_grade is None or grade.final_grade < PASS_GRADE_THRESHOLD):
            _mark_schedule_done_from_grade(grade)
            _apply_team_result_from_grade(grade)
            skipped_below_threshold += 1
            continue
        if grade.status in TeamGrade.LOCKED_STATUSES:
            continue
        finalize_passed_grade_for_archive(grade, user=user)
        ready_count += 1

    return {
        'ready_for_archive_count': ready_count,
        'published_count': ready_count,
        'skipped_incomplete': skipped_incomplete,
        'skipped_below_threshold': skipped_below_threshold,
    }


def auto_publish_passed_grades_for_event(semester, event_name, user=None, *, config=None, year_level=None):
    label = (event_name or '').strip()
    if not label and config is None:
        return _empty_auto_finalize_result()

    grades = _grades_for_group(
        semester,
        TeamGrade.SCOPE_PIT,
        label or getattr(config, 'event_name', ''),
        config=config,
        year_level=year_level,
    ).select_related('team', 'schedule')
    return _auto_finalize_passed_grades_in_queryset(grades, user=user)


def auto_finalize_passed_capstone_grades_for_stage(semester, stage_label, user=None, *, config=None):
    label = (stage_label or '').strip()
    if not label and config is None:
        return _empty_auto_finalize_result()

    grades = _grades_for_group(
        semester,
        TeamGrade.SCOPE_CAPSTONE,
        label or getattr(getattr(config, 'defense_stage', None), 'label', ''),
        config=config,
    ).select_related('team', 'schedule')
    return _auto_finalize_passed_grades_in_queryset(grades, user=user)


def maybe_auto_finalize_passed_grade(grade, user=None):
    settings = group_settings_for_grade(grade)
    if not settings.get('is_officially_complete'):
        return grade
    grade.recalculate()
    if grade.status in TeamGrade.LOCKED_STATUSES:
        return grade
    from repository.deliverables.pit_decisions import completion_blocker
    if completion_blocker(grade):
        return grade
    verdict = grade.verdict if grade.uses_defense_verdict else ''
    from .defense_workflow import passed_and_cleared
    if grade.uses_defense_verdict and not passed_and_cleared(grade):
        return grade
    if grade.uses_defense_verdict:
        from repository.deliverables.services import post_deliverables_complete
        lbl = grade.defense_stage.label if grade.defense_stage_id else grade.stage_label
        if not post_deliverables_complete(grade.team, lbl):
            return grade
    if verdict == TeamGrade.VERDICT_FOR_REDEFENSE:
        return grade
    if grade.is_complete and team_grading_readiness(grade, grade.semester, grade.scope)['ready']:
        if verdict in TeamGrade.PASSING_VERDICTS:
            return finalize_passed_grade_for_archive(grade, user=user)
        if grade.scope == TeamGrade.SCOPE_PIT or (not verdict and grade.final_grade is not None and grade.final_grade >= PASS_GRADE_THRESHOLD):
            return finalize_passed_grade_for_archive(grade, user=user)
    return grade


def repair_pending_passed_grades_in_queryset(queryset, user=None):
    """Finalize passed grades still pending when their stage/event is officially complete."""
    pending = queryset.filter(status=TeamGrade.STATUS_PENDING).select_related(
        'team', 'schedule', 'semester'
    )
    for grade in pending:
        maybe_auto_finalize_passed_grade(grade, user=user)


def _single_year_level_for_grades(grades):
    year_levels = list(set(grade.team.year_level for grade in grades if getattr(grade, 'team', None)))
    return year_levels[0] if len(year_levels) == 1 else ''


class StageCompletionService:
    @staticmethod
    def _lock_config(scope, config):
        if scope == TeamGrade.SCOPE_PIT:
            from defense.scheduler.models import PitEventGradingConfig

            return PitEventGradingConfig.objects.select_for_update().get(pk=config.pk)

        from defense.stages.models import StageGradingConfig

        return StageGradingConfig.objects.select_for_update().get(pk=config.pk)

    @staticmethod
    def _pit_year_scope(user):
        if _is_pit_lead_only(user):
            return (getattr(user, 'pit_lead_year', '') or '').strip()
        return None

    @classmethod
    @read_projection()
    def complete_group(cls, *, semester, scope, stage_label, config, user=None, peer_grading_enabled=None,
                       failure_grade_ids=None, closure_reason='', completion_token=None):
        label = (stage_label or '').strip()
        from authentication_access_control.scopes import is_admin_user
        if user is not None and not is_admin_user(user) and (not _is_pit_lead_only(user) or scope != TeamGrade.SCOPE_PIT):
            raise PermissionDenied('Only administrators can complete Capstone groups.')
        if _is_pit_lead_only(user):
            if scope != TeamGrade.SCOPE_PIT:
                raise PermissionDenied('PIT leads can only complete PIT events.')
            if not _is_pit_event_in_user_scope(config, label, user):
                raise PermissionDenied('PIT leads can only complete PIT events for their assigned year level.')
        if peer_grading_enabled is True:
            raise ValidationError({'peer_grading_enabled': 'Peer grading cannot be enabled while the event is officially complete.'})
        year_level = cls._pit_year_scope(user) if scope == TeamGrade.SCOPE_PIT else None

        with transaction.atomic():
            config = cls._lock_config(scope, config)
            if config.is_officially_complete:
                raise ValidationError('This stage or event is already officially complete.')
            if scope == TeamGrade.SCOPE_CAPSTONE:
                from student_teams.models import StudentTeam
                # Evaluate locks, rather than count(), which removes FOR UPDATE.
                list(StudentTeam.objects.select_for_update().filter(semester=semester,
                    grade_records__defense_stage=config.defense_stage).order_by('pk'))
                list(DefenseSchedule.objects.select_for_update().filter(semester=semester,
                    defense_stage=config.defense_stage).order_by('pk'))
            from repository.section_concepts.services import completion_blocker
            context = config if scope == TeamGrade.SCOPE_PIT else config.defense_stage
            shared_blocker = completion_blocker(context, semester)
            if shared_blocker:
                raise ValidationError({'stage_label': shared_blocker})
            group_grades = _grades_for_group(
                semester, scope, label, config=config, year_level=year_level,
            )
            review_grades = grade_review_queryset(group_grades)
            if group_grades.exclude(pk__in=review_grades.values('pk')).exists():
                raise ValidationError({
                    'stage_label': 'Teams are still ready for scheduling. Schedule their defenses before marking this stage or event officially complete.',
                })
            grades_queryset = (
                review_grades
                .select_for_update(of=('self',))
                .select_related('team', 'schedule', 'semester')
            )
            grades = _completion_grade_rows(grades_queryset)
            if year_level and not grades:
                raise ValidationError({'stage_label': 'No PIT grades found for your assigned year.'})
            audit_year_level = year_level or _single_year_level_for_grades(grades)
            old_values = group_audit_values(
                scope,
                label,
                year_level=audit_year_level,
                is_officially_complete=config.is_officially_complete,
                peer_grading_enabled=config.peer_grading_enabled,
            )

            cohort = cohort_grading_teams_for_group(
                semester,
                scope,
                label,
                config=config,
                year_level=year_level,
                grade_rows=grades,
            )
            incomplete = [row for row in cohort if row['missing_components']]
            if incomplete:
                raise IncompleteGradingTeamsError(incomplete)

            from .outcome_rules import automatic_outcomes
            from .stage_closure import completion_token as make_token, validate_failure_confirmation, finalize_failure
            failures = [row for row in cohort if row.get('closure_failure_eligible')]
            if scope == TeamGrade.SCOPE_CAPSTONE and (failures or any(automatic_outcomes(g.schedule) for g in grades)):
                if failures and not is_admin_user(user):
                    raise PermissionDenied('Only an administrator can finalize stage failures.')
                validate_failure_confirmation(failures, grade_ids=failure_grade_ids or [],
                    reason=closure_reason, token=completion_token,
                    expected_token=make_token(group_grades, cohort, config))
            for grade in grades:
                if any(row['grade_id'] == grade.pk for row in failures):
                    finalize_failure(grade, user, closure_reason)

            auto_result = _auto_finalize_passed_grades_in_queryset(grades, user=user)


            config.is_officially_complete = True
            config.peer_grading_enabled = False
            config.save(update_fields=['is_officially_complete', 'peer_grading_enabled', 'updated_at'])
            log_high_impact_action(
                category=SystemAuditLog.CATEGORY_GRADE_CENTER,
                action='grading.official_completion',
                target=config,
                strict=True,
                target_type=config.__class__.__name__,
                target_id=config.pk,
                actor=user,
                old_values=old_values,
                new_values=group_audit_values(
                    scope,
                    label,
                    year_level=audit_year_level,
                    is_officially_complete=config.is_officially_complete,
                    peer_grading_enabled=config.peer_grading_enabled,
                ),
            )

            if scope == TeamGrade.SCOPE_PIT:
                from realtime.broadcast import notify_pit_peer_grading

                notify_pit_peer_grading(
                    semester,
                    label,
                    peer_eval_enabled=False,
                )
                settings_payload = _pit_group_settings(semester, label, pit_event_config=config)
                settings_payload['auto_publish'] = auto_result
            else:
                if getattr(config, 'defense_stage', None):
                    from defense.stages.models import DefenseStage
                    from student_teams.models import StudentTeam
                    from defense.stages.context import stages_for_semester
                    active_stages = list(stages_for_semester(semester).filter(is_active=True))
                    curr_idx = -1
                    for i, stg in enumerate(active_stages):
                        if stg.id == config.defense_stage_id:
                            curr_idx = i
                            break
                    if curr_idx != -1 and curr_idx + 1 < len(active_stages):
                        next_stage = active_stages[curr_idx + 1]
                        stage_grades = TeamGrade.objects.filter(
                            semester=semester,
                            defense_stage=config.defense_stage,
                        )
                        passing_team_ids = [
                            g.team_id
                            for g in stage_grades
                            if g.status == TeamGrade.STATUS_PUBLISHED and g.result == 'passed'
                        ]
                        if passing_team_ids:
                            StudentTeam.objects.filter(
                                id__in=passing_team_ids,
                                semester=semester,
                                current_defense_stage=config.defense_stage.label,
                            ).update(current_defense_stage=next_stage.label)

                settings_payload = _capstone_group_settings(semester, label, defense_stage=config.defense_stage)
                settings_payload['auto_finalize'] = auto_result
                settings_payload['auto_publish'] = auto_result

                from realtime.broadcast import notify_capstone_evaluation_flags
                transaction.on_commit(lambda: notify_capstone_evaluation_flags(semester))

            readiness_counts = grading_readiness_counts_for_group(
                semester,
                scope,
                label,
                config=config,
                year_level=year_level,
            )
            settings_payload.update(readiness_counts)
            return settings_payload


@transaction.atomic
def update_group_settings(
    *,
    semester,
    scope,
    stage_label,
    is_officially_complete=None,
    peer_grading_enabled=None,
    user=None,
    failure_grade_ids=None,
    closure_reason='',
    completion_token=None,
):
    label = (stage_label or '').strip()
    if not label:
        raise ValidationError({'stage_label': 'Stage or event label is required.'})
    from authentication_access_control.scopes import is_admin_user
    if user is not None and not is_admin_user(user) and (not _is_pit_lead_only(user) or scope != TeamGrade.SCOPE_PIT):
        raise PermissionDenied('Only administrators can manage Capstone settings.')
    update_fields = []
    if scope == TeamGrade.SCOPE_PIT:
        if _is_pit_lead_only(user) and scope != TeamGrade.SCOPE_PIT:
            raise PermissionDenied('PIT leads can only manage PIT event settings.')

        from defense.scheduler.models import PitEventGradingConfig

        config = PitEventGradingConfig.objects.filter(
            semester=semester,
            event_name__iexact=label,
        ).first()
        if config is None:
            raise ValidationError({'stage_label': f'No PIT event configuration found for "{label}".'})
        from defense.scheduler.event_scope import require_pit_year
        require_pit_year(config.year_level)
        if _is_pit_lead_only(user) and not _is_pit_event_in_user_scope(config, label, user):
            raise PermissionDenied('PIT leads can only manage PIT event settings for their assigned year level.')
    else:
        from defense.stages.models import DefenseStage, StageGradingConfig

        stage = stage_for_label(label, semester=semester)
        if stage is None:
            raise ValidationError({'stage_label': f'No defense stage found for "{label}".'})
        config = StageGradingConfig.objects.filter(semester=semester, defense_stage=stage).first()
        if config is None:
            from defense.stages.grading_config import get_or_create_stage_grading_config

            config = get_or_create_stage_grading_config(stage, semester)

    if is_officially_complete is True:
        return StageCompletionService.complete_group(
            semester=semester,
            scope=scope,
            stage_label=label,
            config=config,
            user=user,
            peer_grading_enabled=peer_grading_enabled,
            failure_grade_ids=failure_grade_ids,
            closure_reason=closure_reason,
            completion_token=completion_token,
        )

    if is_officially_complete is not None:
        config.is_officially_complete = is_officially_complete
        update_fields.append('is_officially_complete')
        if is_officially_complete:
            config.peer_grading_enabled = False
            if 'peer_grading_enabled' not in update_fields:
                update_fields.append('peer_grading_enabled')
    if peer_grading_enabled is not None:
        if config.is_officially_complete and peer_grading_enabled:
            raise ValidationError({'peer_grading_enabled': 'Peer grading cannot be enabled while the event is officially complete.'})
        config.peer_grading_enabled = peer_grading_enabled
        if 'peer_grading_enabled' not in update_fields:
            update_fields.append('peer_grading_enabled')

    if update_fields:
        year_level = config.year_level if scope == TeamGrade.SCOPE_PIT else ''
        if scope == TeamGrade.SCOPE_PIT and not year_level:
            year_level = _single_year_level_for_grades(
                _grades_for_group(semester, scope, label, config=config)
            )
        previous_config = config.__class__.objects.get(pk=config.pk)
        old_values = group_audit_values(
            scope,
            label,
            year_level=year_level,
            is_officially_complete=previous_config.is_officially_complete,
            peer_grading_enabled=previous_config.peer_grading_enabled,
        )
        config.save(update_fields=list(dict.fromkeys(update_fields)) + ['updated_at'])
        log_high_impact_action(
            category=SystemAuditLog.CATEGORY_GRADE_CENTER,
            action='grading.settings_update',
            target=config,
            strict=True,
            target_type=config.__class__.__name__,
            target_id=config.pk,
            actor=user,
            old_values=old_values,
            new_values=group_audit_values(
                scope,
                label,
                year_level=year_level,
                is_officially_complete=config.is_officially_complete,
                peer_grading_enabled=config.peer_grading_enabled,
            ),
        )
        if 'peer_grading_enabled' in update_fields and scope == TeamGrade.SCOPE_PIT:
            from realtime.broadcast import notify_pit_peer_grading

            notify_pit_peer_grading(
                semester,
                label,
                peer_eval_enabled=bool(config.peer_grading_enabled),
            )

    settings_payload = None
    if scope == TeamGrade.SCOPE_PIT:
        settings_payload = _pit_group_settings(semester, label, pit_event_config=config)
    else:
        settings_payload = _capstone_group_settings(semester, label, defense_stage=config.defense_stage)

    readiness_counts = grading_readiness_counts_for_group(
        semester,
        scope,
        label,
        config=config,
    )
    settings_payload.update(readiness_counts)

    return settings_payload


@read_memoize
def require_grade_editable(grade):
    if grade.scope == TeamGrade.SCOPE_PIT and grade.pit_event_config_id:
        config = grade.pit_event_config
        if config.year_level != grade.team.year_level or config.semester_id != grade.semester_id:
            raise ValidationError('This PIT assessment is outside the team cohort and is read-only.')
    from .defense_workflow import require_current
    require_current(grade)
    from student_teams.participation import require_open
    require_open(grade.team)
    if getattr(grade, 'verdict', '') == TeamGrade.VERDICT_FOR_REDEFENSE and not grade.closed_as_failed and grade.status not in TeamGrade.LOCKED_STATUSES:
        return
    settings = group_settings_for_grade(grade)
    if settings.get('is_officially_complete'):
        raise ValidationError(
            'This event or stage is marked officially complete. Grades cannot be edited.'
        )


def peer_grading_allowed_for_grade(grade):
    from .availability import peer_grading_unavailable_reason
    return not peer_grading_unavailable_reason(grade)


def publish_grade_record(grade, user=None):
    return GradeContextService.publish(grade, user=user)


def require_complete_for_publish(grade):
    grade.recalculate()
    if not grade.is_complete:
        raise ValidationError({'status': 'Only complete grades can be published.'})
