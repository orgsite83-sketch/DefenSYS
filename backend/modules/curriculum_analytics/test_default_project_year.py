"""Project insights opens on the latest year that has projects for its status (2026-12-04)."""
from types import SimpleNamespace
from unittest.mock import patch

from django.test import SimpleTestCase

from .explorer import CurriculumExplorer


def explorer(status, periods_by_project, completed_by_project):
    years = {'s1': '2025-2026', 's2': '2026-2027'}
    instance = CurriculumExplorer.__new__(CurriculumExplorer)
    instance.project_status = status
    instance.range_years = ['2025-2026', '2026-2027']
    instance.semesters = {key: SimpleNamespace(school_year=SimpleNamespace(label=label)) for key, label in years.items()}
    instance.projects = {key: {'key': key, 'periods': set(periods)} for key, periods in periods_by_project.items()}
    completion = patch('curriculum_analytics.workspace._completion_periods',
                       side_effect=lambda _, project: completed_by_project.get(project['key'], set()))
    return instance, completion


class DefaultProjectYearTests(SimpleTestCase):
    def test_completed_view_skips_an_ongoing_year_without_completions(self):
        instance, completion = explorer('completed', {'a': {'s1', 's2'}, 'b': {'s2'}}, {'a': {'s1'}})
        with completion:
            self.assertEqual(instance._latest_project_year(), '2025-2026')

    def test_all_records_view_opens_on_the_latest_recorded_year(self):
        instance, completion = explorer('all', {'a': {'s1'}, 'b': {'s2'}}, {})
        with completion:
            self.assertEqual(instance._latest_project_year(), '2026-2027')

    def test_no_projects_keeps_the_previous_choice(self):
        instance, completion = explorer('completed', {'a': {'s2'}}, {})
        with completion:
            self.assertIsNone(instance._latest_project_year())
