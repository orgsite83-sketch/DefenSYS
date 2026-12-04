"""Capstone concept-only projects without enough evidence are 'waiting', not 'needs review' (2026-12-04)."""
from types import SimpleNamespace

from django.test import SimpleTestCase

from .explorer import UNCLASSIFIED, CurriculumExplorer


def document(label, reason_code='insufficient_evidence'):
    return {
        'id': f'file:{label}', 'label': label, 'display_name': label, 'file_name': f'{label}.pdf',
        'uploaded_at': '2026-12-01T00:00:00', 'readable': True,
        '_raw_text': 'The proposed system records requests. ' * 5, '_text': 'The proposed system records requests.',
        'classification': {
            'status': 'unresolved', 'reason_code': reason_code, 'reason': 'Model reason.',
            'confidence_score': 40.0, 'model_version': 'test', 'top_3': [], 'evidence': [],
            'domain': 'Unresolved domain', 'domain_evidence': [], 'technologies': [],
        },
    }


class AwaitingManuscriptTests(SimpleTestCase):
    def classify(self, *documents, scope='capstone'):
        explorer = SimpleNamespace(_classification_cache={}, scope=scope)
        project = {'key': 'p1', 'title': 'Records request system'}
        docs = list(documents)
        return CurriculumExplorer._classify_documents(explorer, project, ('p1', None, None), docs, docs, docs)

    def test_concept_paper_only_waits_for_chapters(self):
        result = self.classify(document('Approved Concept Paper'))
        self.assertEqual(result['label'], UNCLASSIFIED)  # still counted in the unresolved bucket
        self.assertEqual(result['reason_code'], 'awaiting_manuscript')

    def test_chapters_keep_the_model_reason(self):
        result = self.classify(document('Approved Concept Paper'), document('Chapter 1-3'))
        self.assertEqual(result['reason_code'], 'insufficient_evidence')

    def test_pit_concept_paper_is_final_so_it_keeps_the_model_reason(self):
        result = self.classify(document('Concept Paper'), scope='pit')
        self.assertEqual(result['reason_code'], 'insufficient_evidence')

    def test_other_reasons_are_not_relabelled(self):
        result = self.classify(document('Concept Paper', reason_code='unreadable'))
        self.assertEqual(result['reason_code'], 'unreadable')
