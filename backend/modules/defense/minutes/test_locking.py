"""Regression: minutes signing must lock only the minutes row (audit High #3)."""
from django.db import NotSupportedError, transaction
from django.test import TestCase

from defense.minutes.models import DefenseMinutes


class MinutesSigningLockTests(TestCase):
    def test_nullable_schedule_join_cannot_be_row_locked(self):
        # PostgreSQL rejects FOR UPDATE on the nullable side of an outer join, which is
        # why require_review() (outcome.py) locks with of=('self',).
        with self.assertRaises(NotSupportedError), transaction.atomic():
            list(DefenseMinutes.objects.select_for_update().select_related('schedule').filter(pk=0))

    def test_lock_scoped_to_minutes_row_runs_on_the_database(self):
        with transaction.atomic():
            rows = list(DefenseMinutes.objects.select_for_update(of=('self',))
                        .select_related('schedule').filter(pk=0))
        self.assertEqual(rows, [])
