"""Analytics reads stored per-document application areas instead of re-parsing (2026-12-04)."""
from unittest.mock import patch

from django.test import SimpleTestCase

from . import application_areas
from .application_areas import AREA_KEY, application_area, document_area

TEXT = ('Objectives\nThe library system manages book circulation, borrowing and catalog records for librarians.\n'
        'Proposed System Features\nLibrarians record borrowed books and track the catalog.')


def document(stored=None):
    return {'id': 'file:1', 'display_name': 'Chapter 1-3', 'uploaded_at': '2026-12-01', '_raw_text': TEXT,
            'classification': {'document_area': stored} if stored is not None else {}}


class StoredAreaTests(SimpleTestCase):
    def test_current_stored_area_is_used_without_parsing(self):
        stored = document_area(TEXT)
        with patch.object(application_areas, '_compute_document_area', side_effect=AssertionError('re-parsed')):
            result = application_area([document(stored)], 'file:1')
        self.assertEqual(result['application_area'], 'Library & Resource Services')
        self.assertEqual(result['application_area_evidence'][0]['document_id'], 'file:1')

    def test_outdated_stored_area_is_recomputed(self):
        outdated = {**document_area(TEXT), 'version': 'application-area-0|old', 'candidates': []}
        result = application_area([document(outdated)], 'file:1')
        self.assertEqual(result['application_area'], 'Library & Resource Services')

    def test_stored_and_computed_results_are_identical(self):
        self.assertEqual(application_area([document(document_area(TEXT))], 'file:1'),
                         application_area([document()], 'file:1'))
        self.assertEqual(document_area(TEXT)['version'], AREA_KEY)
