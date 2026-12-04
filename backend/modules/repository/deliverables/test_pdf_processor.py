"""PDF extraction must produce database-safe text without changing uploads."""
from tempfile import NamedTemporaryFile, TemporaryDirectory
from unittest.mock import MagicMock, patch

from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import SimpleTestCase, override_settings
from rest_framework.test import APITestCase

from . import tests as deliverable_tests
from .models import DeliverableSubmission
from .pdf_processor import extract_pdf_content


class PdfTextExtractionTests(SimpleTestCase):
    def extract_pages(self, pages):
        pdf = MagicMock()
        pdf.pages = [MagicMock(extract_text=MagicMock(return_value=text)) for text in pages]
        with NamedTemporaryFile(suffix='.pdf') as source, \
                patch('pdfplumber.open') as open_pdf, \
                patch('repository.deliverables.pdf_processor.extract_topics_tfidf', return_value=[]) as topics, \
                patch('repository.deliverables.naive_bayes_classifier.classify_document') as classify:
            open_pdf.return_value.__enter__.return_value = pdf
            classify.return_value = {'predicted_category': 'Technology', 'confidence': 0.9}
            result = extract_pdf_content(source.name, classify=True)
        return result, topics, classify

    def test_nul_is_removed_before_summary_topics_and_classification(self):
        result, topics, classify = self.extract_pages(['Thrive\x00 United\nChapter 1-3', 'Café\x00 manuscript'])
        expected = 'Thrive United\nChapter 1-3\fCafé manuscript'
        self.assertEqual(result['text'], expected)
        self.assertEqual(result['summary'], 'Thrive United Chapter 1-3 Café manuscript')
        topics.assert_called_once_with(expected)
        classify.assert_called_once_with(expected)

    def test_ordinary_text_and_page_boundaries_are_preserved(self):
        expected = 'Thrive United\nChapter 1-3\t— Café\f\fNext page'
        result, _, _ = self.extract_pages(['Thrive United\nChapter 1-3\t— Café', None, 'Next page'])
        self.assertEqual(result['text'], expected)

    def test_nul_only_document_has_no_derived_metadata(self):
        result, topics, classify = self.extract_pages(['\x00\x00'])
        self.assertEqual(result['text'], '')
        self.assertEqual(result['summary'], '')
        self.assertEqual(result['topics'], [])
        topics.assert_not_called()
        classify.assert_not_called()


class GluedWordRetryTests(SimpleTestCase):
    GLUED = ('3DVIRTUALREALITY-BASEDDISASTERTRAINING ACapstoneProjectandResearchStudyProposal '
             'PresentedtotheDepartmentofInformationTechnology UniversityofScienceandTechnology')
    SPACED = ('3D VIRTUAL REALITY-BASED DISASTER TRAINING A Capstone Project and Research Study Proposal '
              'Presented to the Department of Information Technology University of Science and Technology')

    def page(self, default, tight):
        return MagicMock(extract_text=MagicMock(
            side_effect=lambda **kw: tight if kw.get('x_tolerance') else default))

    def extract(self, *pages):
        pdf = MagicMock()
        pdf.pages = list(pages)
        with NamedTemporaryFile(suffix='.pdf') as source, patch('pdfplumber.open') as open_pdf, \
                patch('repository.deliverables.pdf_processor.extract_topics_tfidf', return_value=[]):
            open_pdf.return_value.__enter__.return_value = pdf
            return extract_pdf_content(source.name)

    def test_glued_page_is_reread_with_tighter_spacing(self):
        result = self.extract(self.page(self.GLUED, self.SPACED))
        self.assertEqual(result['text'], self.SPACED)
        self.assertEqual(result['extraction']['repaired_pages'], [1])

    def test_ordinary_page_is_not_reread(self):
        page = self.page(self.SPACED, 'should not be used')
        result = self.extract(page)
        self.assertEqual(result['text'], self.SPACED)
        page.extract_text.assert_called_once_with()
        self.assertEqual(result['extraction']['repaired_pages'], [])

    def test_retry_is_discarded_when_it_is_not_better(self):
        result = self.extract(self.page(self.GLUED, self.GLUED), self.page(self.GLUED, ''))
        self.assertEqual(result['text'], self.GLUED + '\f' + self.GLUED)
        self.assertEqual(result['extraction']['repaired_pages'], [])

    def test_long_legitimate_words_are_kept_unchanged(self):
        from .pdf_processor import glued_ratio
        prose = ('Telecommunications and internationalization requirements were analysed for the '
                 'proposed system, which supports students, advisers and administrators.')
        result = self.extract(self.page(prose, prose))
        self.assertEqual(result['text'], prose)
        self.assertEqual(result['extraction']['repaired_pages'], [])
        self.assertGreater(glued_ratio(self.GLUED), 0.5)


class OfficeDocumentTests(SimpleTestCase):
    """Word and PowerPoint uploads are read with the standard library (2026-12-04)."""
    W = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'
    A = 'http://schemas.openxmlformats.org/drawingml/2006/main'

    def office_file(self, suffix, parts):
        import zipfile
        source = NamedTemporaryFile(suffix=suffix, delete=False)
        source.close()
        with zipfile.ZipFile(source.name, 'w') as archive:
            for name, xml in parts.items():
                archive.writestr(name, xml)
        self.addCleanup(lambda: __import__('os').unlink(source.name))
        return source.name

    def paragraphs(self, ns, prefix, lines):
        return ''.join(f'<{prefix}:p><{prefix}:r><{prefix}:t>{line}</{prefix}:t></{prefix}:r></{prefix}:p>' for line in lines)

    def test_word_paragraphs_become_lines(self):
        body = self.paragraphs(self.W, 'w', ['Background of the Study', 'Clinics keep paper records.'])
        path = self.office_file('.docx', {'word/document.xml': f'<w:document xmlns:w="{self.W}"><w:body>{body}</w:body></w:document>'})
        with patch('repository.deliverables.pdf_processor.extract_topics_tfidf', return_value=[]):
            result = extract_pdf_content(path)
        self.assertEqual(result['text'], 'Background of the Study\nClinics keep paper records.')
        self.assertEqual(result['extraction']['format'], 'docx')

    def test_slides_become_pages_in_slide_order(self):
        slide = lambda lines: f'<p:sld xmlns:p="p" xmlns:a="{self.A}">{self.paragraphs(self.A, "a", lines)}</p:sld>'
        path = self.office_file('.pptx', {'ppt/slides/slide10.xml': slide(['Last']),
                                          'ppt/slides/slide2.xml': slide(['02 / Core features', 'Track visits']),
                                          'ppt/slides/slide1.xml': slide(['Clinic Tracker'])})
        with patch('repository.deliverables.pdf_processor.extract_topics_tfidf', return_value=[]):
            result = extract_pdf_content(path)
        self.assertEqual(result['text'], 'Clinic Tracker\f02 / Core features\nTrack visits\fLast')

    def test_a_fake_office_file_yields_no_text_instead_of_failing(self):
        source = NamedTemporaryFile(suffix='.pptx', delete=False)
        source.write(b'not a zip archive')
        source.close()
        self.addCleanup(lambda: __import__('os').unlink(source.name))
        self.assertEqual(extract_pdf_content(source.name)['text'], '')


class PdfUploadTextTests(APITestCase):
    setUp = deliverable_tests.CapstoneDeliverablesApiTests.setUp
    upload_payload = deliverable_tests.CapstoneDeliverablesApiTests.upload_payload

    def test_student_upload_with_nul_in_pdf_text_preserves_name_and_bytes(self):
        self.client.force_authenticate(self.student)
        filename = 'Thrive United_Manuscript(Chapter 1-3).pdf'
        content = b'%PDF-1.4\noriginal upload bytes\x00'
        pdf = MagicMock()
        pdf.pages = [MagicMock(extract_text=MagicMock(return_value='Thrive\x00 United manuscript'))]
        with TemporaryDirectory() as media, override_settings(MEDIA_ROOT=media), \
                patch('pdfplumber.open') as open_pdf, \
                patch('repository.deliverables.pdf_processor.extract_topics_tfidf', return_value=[]), \
                patch('repository.deliverables.naive_bayes_classifier.classify_document', return_value={
                    'predicted_category': 'Technology', 'confidence': 0.9,
                }):
            open_pdf.return_value.__enter__.return_value = pdf
            response = self.client.post('/api/repository/deliverables/upload/', self.upload_payload(
                file_name=filename,
                file=SimpleUploadedFile(filename, content, content_type='application/pdf'),
            ), format='multipart')
            self.assertEqual(response.status_code, 200, response.data)
            submission = DeliverableSubmission.objects.get(team=self.team, deliverable_id='D1')
            document = submission.files.get(is_current=True)
            for row in (submission, document):
                self.assertEqual(row.file_name, filename)
                self.assertEqual(row.extracted_text, 'Thrive United manuscript')
                self.assertEqual(row.summary, 'Thrive United manuscript')
                with row.file.open('rb') as stored:
                    self.assertEqual(stored.read(), content)

    def test_actual_nul_in_filename_is_rejected_before_saving(self):
        response = self.client.post('/api/repository/deliverables/upload/', self.upload_payload(
            file_name='Manu\x00script.pdf',
        ), format='json')
        self.assertEqual(response.status_code, 400, response.data)
        self.assertIn('file_name', response.data)
        self.assertFalse(DeliverableSubmission.objects.filter(team=self.team).exists())
