"""PIT keeps data with a relaxed, explicit policy; Capstone stays strict (owner decision 2026-12-04)."""
from datetime import datetime, timezone
from types import SimpleNamespace
from unittest.mock import patch

from django.test import SimpleTestCase

from .explorer import UNCLASSIFIED, CurriculumExplorer, _document, _pit_estimate


def prediction(status='unresolved', reason='insufficient_evidence', candidate='Cybersecurity', evidence=(),
               secondary=(), label=None):
    return {
        'status': status, 'predicted_category': label or ('Other' if status != 'estimated' else candidate),
        'candidate_category': candidate, 'reason_code': reason if status != 'estimated' else 'supported',
        'reason': 'Model reason.', 'decision_method': 'naive_bayes', 'confidence_score': 99.0, 'margin': 90.0,
        'model_version': 'test', 'training_source': 'test', 'classified_at': '2026-12-04T00:00:00+00:00',
        'input_hash': f'{candidate}{reason}{status}', 'top_3': [{'category': candidate, 'probability': 99.0}],
        'all_probabilities': [{'category': candidate, 'probability': 99.0}, {'category': 'IoT', 'probability': 1.0}],
        'evidence': [{'term': t, 'section': 'Objectives', 'page': 1, 'excerpt': t} for t in evidence],
        'secondary_categories': list(secondary), 'domain': 'Unresolved domain', 'domain_evidence': [],
        'technologies': [],
    }


class PitEstimateTests(SimpleTestCase):
    def estimate(self, **kwargs):
        result = _pit_estimate({'label': 'Concept Paper', 'classification': prediction(**kwargs)})
        return result and (result['classification']['predicted_category'], result['classification']['decision_method'])

    def test_specialist_with_two_independent_terms_wins(self):
        self.assertEqual(self.estimate(secondary=['IoT', 'Information Systems']), ('IoT', 'pit_specialist_evidence'))

    def test_platform_candidate_needs_one_supporting_term(self):
        self.assertEqual(self.estimate(candidate='Web Development', evidence=['website']),
                         ('Web Development', 'pit_platform_evidence'))

    def test_style_prone_specialist_with_one_term_falls_back_to_the_default(self):
        self.assertEqual(self.estimate(candidate='Cybersecurity', evidence=['vulnerability']),
                         ('Information Systems', 'pit_default'))

    def test_unreadable_or_unrelated_text_never_gets_a_default(self):
        self.assertIsNone(self.estimate(reason='unreadable'))
        self.assertIsNone(self.estimate(status='estimated', label='IoT', candidate='IoT'))


class PitPolicyInExplorerTests(SimpleTestCase):
    def categorize(self, scope, *predictions):
        explorer = CurriculumExplorer.__new__(CurriculumExplorer)
        explorer._classification_cache, explorer.year, explorer.semester_id = {}, None, None
        explorer.semesters, explorer.scope = {}, scope
        documents = []
        for index, value in enumerate(predictions):
            source = SimpleNamespace(pk=index, file_name=f'{index}.pdf', file=None, topics=[], classification={},
                                     extracted_text='Clinic visit records and reminders. ' * 5, category='',
                                     category_confidence=None, uploaded_at=datetime(2026, 12, 1, tzinfo=timezone.utc))
            with patch('curriculum_analytics.explorer.classification_for_document', return_value=value):
                document = _document(source, 'Concept Paper', 'submission')
            document['period_ids'] = ['1']
            documents.append(document)
        project = {'key': 'p', 'title': 'Clinic', 'documents': documents, 'fallback_documents': []}
        return explorer._category(project)

    def test_pit_project_with_weak_evidence_gets_the_labelled_default(self):
        result = self.categorize('pit', prediction())
        self.assertEqual((result['label'], result['decision_method']), ('Information Systems', 'pit_default'))
        self.assertIn('PIT default', result['reason'])
        self.assertIsNone(result['model_score'])

    def test_capstone_stays_strict(self):
        result = self.categorize('capstone', prediction())
        self.assertEqual(result['label'], UNCLASSIFIED)

    def test_strict_evidence_beats_the_pit_default(self):
        result = self.categorize('pit', prediction(), prediction(status='estimated', label='IoT', candidate='IoT'))
        self.assertEqual((result['label'], result['decision_method']), ('IoT', 'naive_bayes'))
