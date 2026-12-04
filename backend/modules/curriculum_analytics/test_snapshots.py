"""Curriculum snapshots: reuse until data changes; never across users or errors (2026-12-04)."""
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from django.core.cache import caches
from django.test import SimpleTestCase, TestCase, override_settings
from rest_framework.exceptions import ValidationError

from . import snapshots
from .snapshots import data_fingerprint, snapshot

ADMIN, OTHER = SimpleNamespace(pk=1), SimpleNamespace(pk=2)
PARAMS = {'scope': 'capstone', 'view': 'projects'}


@override_settings(CURRICULUM_SNAPSHOTS=True)
class SnapshotTests(SimpleTestCase):
    def setUp(self):
        caches['curriculum'].clear()
        fingerprint = patch.object(snapshots, 'data_fingerprint', return_value='f1')
        versions = patch.object(snapshots, '_versions', return_value=['v'])
        self.fingerprint = fingerprint.start()
        versions.start()
        self.addCleanup(fingerprint.stop)
        self.addCleanup(versions.stop)

    def test_unchanged_data_reuses_the_snapshot(self):
        compute = MagicMock(return_value={'projects': 40})
        self.assertEqual(snapshot('explorer', ADMIN, PARAMS, compute), {'projects': 40})
        self.assertEqual(snapshot('explorer', ADMIN, PARAMS, compute), {'projects': 40})
        compute.assert_called_once()

    def test_changed_data_recomputes(self):
        compute = MagicMock(side_effect=[{'n': 1}, {'n': 2}])
        snapshot('explorer', ADMIN, PARAMS, compute)
        self.fingerprint.return_value = 'f2'
        self.assertEqual(snapshot('explorer', ADMIN, PARAMS, compute), {'n': 2})

    def test_users_and_parameters_never_share_a_snapshot(self):
        compute = MagicMock(side_effect=[{'n': 1}, {'n': 2}, {'n': 3}])
        snapshot('explorer', ADMIN, PARAMS, compute)
        self.assertEqual(snapshot('explorer', OTHER, PARAMS, compute), {'n': 2})
        self.assertEqual(snapshot('explorer', ADMIN, {**PARAMS, 'year': '2025-2026'}, compute), {'n': 3})

    def test_errors_are_not_stored(self):
        failing = MagicMock(side_effect=ValidationError('bad'))
        with self.assertRaises(ValidationError):
            snapshot('explorer', ADMIN, PARAMS, failing)
        self.assertEqual(snapshot('explorer', ADMIN, PARAMS, lambda: {'ok': True}), {'ok': True})

    @override_settings(CURRICULUM_SNAPSHOTS=False)
    def test_disabled_always_computes(self):
        compute = MagicMock(return_value={})
        snapshot('explorer', ADMIN, PARAMS, compute)
        snapshot('explorer', ADMIN, PARAMS, compute)
        self.assertEqual(compute.call_count, 2)


class FingerprintTests(TestCase):
    def test_a_write_changes_the_fingerprint(self):
        from academic_period_management.models import SchoolYear
        before = data_fingerprint()
        SchoolYear.objects.create(label='2099-2100')
        self.assertNotEqual(data_fingerprint(), before)
