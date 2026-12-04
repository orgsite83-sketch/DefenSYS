"""Any non-administrative upload can classify a project when no project document can (2026-12-04)."""
from datetime import datetime, timezone
from types import SimpleNamespace
from unittest.mock import patch

from django.test import SimpleTestCase

from .explorer import CurriculumExplorer, _document_eligibility

TEXT = 'The proposed records system tracks clinic visits and generates monthly reports for the midwife. ' * 3


def prediction(category):
    estimated = category is not None
    return {
        'status': 'estimated' if estimated else 'unresolved', 'predicted_category': category or 'Other',
        'reason_code': 'supported' if estimated else 'insufficient_evidence', 'reason': 'Test reason.',
        'decision_method': 'naive_bayes', 'confidence_score': 90.0 if estimated else 40.0, 'margin': 50.0,
        'model_version': 'test', 'training_source': 'test', 'classified_at': '2026-12-04T00:00:00+00:00',
        'input_hash': category or 'none', 'top_3': [], 'evidence': [], 'secondary_categories': [],
        'domain': 'Unresolved domain', 'domain_evidence': [], 'technologies': [],
    }


def upload(pk, label):
    return SimpleNamespace(pk=pk, file_name=f'{label}.pdf', file=None, topics=[], extracted_text=f'{label}. {TEXT}',
                           classification={}, category='', category_confidence=None,
                           uploaded_at=datetime(2026, 12, 1, tzinfo=timezone.utc), label=label)


class FallbackDocumentTests(SimpleTestCase):
    def explorer(self, scope='pit'):
        explorer = CurriculumExplorer.__new__(CurriculumExplorer)
        explorer._classification_cache, explorer.year, explorer.semester_id = {}, None, None
        explorer.semesters, explorer.scope = {}, scope
        return explorer

    def pending(self, source):
        return {'source': source, 'label': source.label, 'kind': 'submission', 'period_ids': ['1'],
                'details': {'display_name': source.label, 'period_ids': ['1']}}

    def categorize(self, project, by_label, scope='pit'):
        with patch('curriculum_analytics.explorer.classification_for_document',
                   side_effect=lambda text, cached: prediction(next(v for k, v in by_label.items() if text.startswith(k)))):
            return self.explorer(scope)._category(project)

    def test_other_upload_classifies_a_project_without_project_documents(self):
        project = {'key': 'p1', 'title': 'Clinic visits', 'documents': [],
                   'fallback_documents': [self.pending(upload(1, 'System Prototype Report'))]}
        result = self.categorize(project, {'System Prototype Report': 'Information Systems'})
        self.assertEqual(result['label'], 'Information Systems')
        self.assertEqual(result['source_basis'], 'other_upload')

    def test_project_document_keeps_priority_and_fallback_is_not_classified(self):
        from .explorer import _document
        with patch('curriculum_analytics.explorer.classification_for_document', return_value=prediction('IoT')):
            concept = _document(upload(2, 'Concept Paper'), 'Concept Paper', 'submission')
        concept['period_ids'] = ['1']
        pending = self.pending(upload(3, 'System Prototype Report'))
        project = {'key': 'p2', 'title': 'Clinic visits', 'documents': [concept], 'fallback_documents': [pending]}
        result = self.categorize(project, {'Concept Paper': 'IoT', 'System Prototype Report': 'Information Systems'})
        self.assertEqual(result['label'], 'IoT')
        self.assertNotIn('source_basis', result)
        self.assertNotIn('document', pending)  # never built or classified

    def test_unsupported_fallback_keeps_the_original_reason(self):
        project = {'key': 'p3', 'title': 'Clinic visits', 'documents': [],
                   'fallback_documents': [self.pending(upload(4, 'Prototype Screens'))]}
        # Strict scope; PIT would apply its labelled default (see test_pit_policy).
        result = self.categorize(project, {'Prototype Screens': None}, scope='capstone')
        self.assertEqual(result['status'], 'unresolved')

    def test_eligibility(self):
        self.assertEqual(_document_eligibility('Concept Paper'), 'project')
        self.assertEqual(_document_eligibility('System Prototype Report'), 'fallback')
        self.assertIsNone(_document_eligibility('Panel Evaluation Form'))
        self.assertIsNone(_document_eligibility('Defense Minutes'))
