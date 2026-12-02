"""Per-request facts for a list of stages, loaded in a constant number of queries.

DefenseStageSerializer used to ask each stage about schedules, progress, grades,
locks and endorsements separately (~20 queries per stage). The list view builds
one StageFacts for the stages it is about to serialize and passes it through the
serializer context. Without it the serializer falls back to its per-stage reads,
so single-stage callers behave as before. Lock rules live in configuration_locks
(capstone_grade_locks / capstone_history_locks); this class only batches them.
"""
from collections import defaultdict

from django.db.models import Count

SCHEDULED_REASON = 'Stage settings are protected because this stage has scheduled defenses.'


class StageFacts:
    def __init__(self, stages, semester=None):
        from academic_period_management.models import Semester
        from defense.configuration_locks import capstone_grade_locks, capstone_history_locks
        from defense.scheduler.models import DefenseSchedule
        from grading.grades.models import TeamGrade
        from student_teams.models import StudentTeam, TeamStageProgress
        from .models import StageGradingConfig

        self.stages = list(stages)
        self.semester = semester
        # The serializer reads setup/endorsement data for the active term when
        # the caller did not pin one; lock rules only see the pinned term.
        self.config_semester = semester or (
            Semester.objects.filter(is_active=True).first() if self.stages else None)
        self.configs, self.scheduled = {}, set()
        self.progress_any, self.progress_open, self.graded = set(), set(), set()
        self.endorsed = defaultdict(int)
        self.grade_locks = self.all_term_grade_locks = self.history_locks = {}
        if not self.stages:
            return
        ids = [stage.pk for stage in self.stages]

        if self.config_semester is not None:
            self.configs = {config.defense_stage_id: config for config in
                StageGradingConfig.objects.filter(defense_stage_id__in=ids, semester=self.config_semester)
                .select_related('panel_rubric', 'adviser_rubric', 'peer_rubric')}
        self.scheduled = set(DefenseSchedule.objects.filter(defense_stage_id__in=ids)
            .order_by().values_list('defense_stage_id', flat=True).distinct())
        for stage_id, status in (TeamStageProgress.all_objects.filter(defense_stage_id__in=ids)
                .order_by().values_list('defense_stage_id', 'status').distinct()):
            self.progress_any.add(stage_id)
            if status != TeamStageProgress.STATUS_LOCKED:
                self.progress_open.add(stage_id)
        self.graded = set(TeamGrade.all_objects.filter(defense_stage_id__in=ids)
            .order_by().values_list('defense_stage_id', flat=True).distinct())

        ready = TeamStageProgress.objects.filter(
            defense_stage_id__in=ids, status=TeamStageProgress.STATUS_READY)
        if self.config_semester is not None:
            ready = ready.filter(semester=self.config_semester)
        for row in ready.order_by().values('defense_stage_id').annotate(total=Count('pk')):
            self.endorsed[row['defense_stage_id']] = row['total']
        if self.config_semester is not None:
            fallback = [s for s in self.stages if not self.endorsed[s.pk]]
            if fallback:
                by_label = {row['ready_for_stage']: row['total'] for row in
                    StudentTeam.objects.filter(semester=self.config_semester,
                        ready_for_stage__in={s.label for s in fallback})
                    .order_by().values('ready_for_stage').annotate(total=Count('pk'))}
                for stage in fallback:
                    self.endorsed[stage.pk] = by_label.get(stage.label, 0)

        self.all_term_grade_locks = capstone_grade_locks(self.stages)
        self.grade_locks = (capstone_grade_locks(self.stages, semester)
            if semester is not None else self.all_term_grade_locks)
        self.history_locks = capstone_history_locks(self.stages, self.all_term_grade_locks)

    def grade_lock(self, stage):
        return self.grade_locks[stage.pk]

    def structure_lock(self, stage, *, all_terms=False):
        """Mirror of check_stage_structure_locked(stage[, semester])."""
        locked, reason = (self.all_term_grade_locks if all_terms else self.grade_locks)[stage.pk]
        if locked:
            return locked, reason
        if stage.pk in self.scheduled:
            return True, SCHEDULED_REASON
        return False, None

    def identity_locked(self, stage):
        return self.history_locks[stage.pk][0] or stage.pk in self.progress_open

    def can_delete(self, stage):
        if stage.pk in self.progress_any or stage.pk in self.graded:
            return False
        return not (self.structure_lock(stage, all_terms=True)[0] or self.history_locks[stage.pk][0])
