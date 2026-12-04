"""Multi-year scale benchmark for curriculum analytics (test database only).

Not part of the normal suite. Run explicitly:
    set DEFENSYS_SCALE_BENCH=1   (PowerShell: $env:DEFENSYS_SCALE_BENCH='1')
    python manage.py test curriculum_analytics.bench_scale --keepdb --noinput

Builds 1, 3 and 5 Capstone academic years (TEAMS_PER_YEAR teams each, published
grades with panel breakdowns, two manuscripts per team with stored analysis as real
uploads have), then times the overview, year and projects views. Snapshots are off
under the test runner, so these are compute (cold-path) timings.
"""
import os
import random
import time
import unittest

from django.contrib.auth import get_user_model
from rest_framework.test import APITestCase

from academic_period_management.models import SchoolYear, Semester
from defense.stages.models import DefenseStage, StageGradingConfig
from grading.grades.models import GradeBreakdown, TeamGrade
from grading.rubrics.models import Rubric, RubricCriterion
from repository.deliverables.models import DeliverableSubmission
from student_teams.models import StudentTeam, TeamMembership

TEAMS_PER_YEAR = int(os.environ.get('DEFENSYS_SCALE_TEAMS', '40'))
PANELISTS, CRITERIA = 3, 6
PURPOSES = [
    ('inventory', 'The proposed inventory management system records stock, purchase orders and billing, '
                  'replacing paper-based records and generating summary reports for administrators.'),
    ('library', 'The proposed library system manages book circulation, borrowing, returns and the catalog '
                'for librarians, with registration of members and tracking of overdue books.'),
    ('iot', 'The proposed IoT system uses ESP32 microcontrollers and soil moisture sensors that send telemetry '
            'over MQTT so farmers can monitor greenhouse irrigation from a dashboard.'),
    ('clinic', 'The proposed clinic system handles patient records, appointment scheduling and pharmacy '
               'inventory, with attendance of staff and generated reports for the health office.'),
]


def manuscript(index):
    """A realistic-length manuscript (~2,500 words) with recognised sections."""
    rng = random.Random(index)
    key, purpose = PURPOSES[index % len(PURPOSES)]
    filler = ' '.join(rng.choice(['The study', 'Users', 'Staff', 'The office', 'The team']) +
                      ' described daily work, delays and manual steps in the current process.' for _ in range(90))
    return (f'{key.upper()} PROJECT {index}\nA Capstone Project Presented to the Department\f'
            f'CHAPTER I\nBackground of the Study\n{filler}\n'
            f'Statement of the Problem\n{filler}\nGeneral Objectives\n{purpose}\n'
            f'Proposed System Features\n{purpose} {filler}\fCHAPTER II\nReview of Related Literature\n{filler}\f'
            f'CHAPTER III\nMethodology\n{filler}\nReferences\nAuthor, A. (2024). A study.')


@unittest.skipUnless(os.environ.get('DEFENSYS_SCALE_BENCH') == '1', 'Set DEFENSYS_SCALE_BENCH=1 to run.')
class CurriculumScaleBenchmark(APITestCase):
    stored = {}

    def analysis(self, text):
        """What the upload pipeline stores (classification + per-document area), computed once per text."""
        if text not in self.stored:
            from repository.deliverables.naive_bayes_classifier import get_classifier
            from curriculum_analytics.application_areas import document_area
            self.stored[text] = {**get_classifier().classify_document(text), 'document_area': document_area(text)}
        return self.stored[text]

    def add_year(self, number, stage, admin, counter):
        year = SchoolYear.objects.create(label=f'{2020 + number}-{2021 + number}')
        sem = Semester.objects.create(school_year=year, label=Semester.FIRST, is_active=False)
        rubric = Rubric.objects.create(name=f'Panel {number}', semester=sem, defense_stage=stage,
                                       evaluation_type='panel', status='published')
        criteria = [RubricCriterion.objects.create(rubric=rubric, name=f'Criterion {c}', max_score=10)
                    for c in range(CRITERIA)]
        StageGradingConfig.objects.create(defense_stage=stage, semester=sem, panel_rubric=rubric)
        users = get_user_model()
        breakdowns, documents = [], []
        for t in range(TEAMS_PER_YEAR):
            counter[0] += 1
            n = counter[0]
            leader = users.objects.create_user(username=f'bench-s{n}a', role='student')
            member = users.objects.create_user(username=f'bench-s{n}b', role='student')
            team = StudentTeam.objects.create(name=f'Team {n}', project_title=f'{PURPOSES[n % 4][0]} project {n}',
                                              level=StudentTeam.LEVEL_4_CAPSTONE, year_level='4th Year',
                                              semester=sem, leader=leader)
            TeamMembership.objects.bulk_create([TeamMembership(team=team, student=leader),
                                                TeamMembership(team=team, student=member)])
            grade = TeamGrade.objects.create(team=team, semester=sem, scope='capstone', defense_stage=stage)
            TeamGrade.all_objects.filter(pk=grade.pk).update(status='published', final_grade=70 + n % 25)
            breakdowns += [GradeBreakdown(team_grade=grade, rubric=rubric, evaluation_type='panel',
                                          criterion_name=c.name, score=5 + (n + p) % 5, max_score=10)
                           for p in range(PANELISTS) for c in criteria]
            for label, kind in (('Chapter 1-3', 'pre'), ('Final Manuscript', 'post')):
                text = manuscript(n)
                analysis = self.analysis(text)
                documents.append(DeliverableSubmission(
                    team=team, stage_label=stage.label, deliverable_id=f'D{kind}', label=label, deliverable_type=kind,
                    extracted_text=text, classification=analysis, category=analysis['predicted_category'],
                    uploaded_by=admin, archive_semester=sem))
        GradeBreakdown.objects.bulk_create(breakdowns)
        DeliverableSubmission.objects.bulk_create(documents)

    def timed(self, **params):
        started = time.perf_counter()
        response = self.client.get('/api/curriculum-analytics/explorer/', {'scope': 'capstone', **params})
        self.assertEqual(response.status_code, 200, getattr(response, 'data', None))
        return round((time.perf_counter() - started) * 1000), len(response.content)

    def test_scaling(self):
        admin = get_user_model().objects.create_user(username='bench-admin', role='admin')
        self.client.force_authenticate(admin)
        stage, _ = DefenseStage.objects.get_or_create(label='Final Defense', defaults={'display_order': 9})
        counter, built, rows = [0], 0, []
        for years in (1, 3, 5):
            while built < years:
                self.add_year(built, stage, admin, counter)
                built += 1
            latest = f'{2020 + built - 1}-{2021 + built - 1}'
            row = {'years': years, 'teams': counter[0]}
            for name, params in (('overview', {'view': 'overview'}),
                                 ('year', {'view': 'year', 'academic_year': latest}),
                                 ('projects_range', {'view': 'projects', 'project_status': 'all'})):
                self.timed(**params)  # first read fills per-process caches
                row[name] = self.timed(**params)
            rows.append(row)
        print('\nCurriculum analytics scale benchmark (milliseconds, response bytes):')
        for row in rows:
            print(f"  {row['years']} year(s), {row['teams']:4} teams | overview {row['overview']} | "
                  f"year {row['year']} | projects (all years) {row['projects_range']}")
