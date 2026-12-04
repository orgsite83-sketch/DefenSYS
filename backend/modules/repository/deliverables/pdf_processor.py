"""
PDF Content Extraction and Topic Modeling
Uses pdfplumber for text extraction and scikit-learn for TF-IDF keyword extraction
"""

import os
import re
import tempfile
import logging
from typing import Dict, List

logger = logging.getLogger(__name__)

# Some Word-exported PDFs place glyphs so tightly that pdfplumber's default
# 3pt x_tolerance drops inter-word spaces ("3DVIRTUALREALITY-BASED...").
# Measured on 120 local manuscripts (2026-12-03): default settings glued 8 pages
# in 4 documents; x_tolerance=1.5 glued none and detected identical sections.
# Only pages that look glued are re-read, so ordinary pages stay byte-identical.
EXTRACTION_VERSION = 'pdf-text-2'
_LETTER_RUN = re.compile(r'[A-Za-z]+')
GLUED_MIN_LETTERS = 60
GLUED_THRESHOLD = 0.10
RETRY_X_TOLERANCE = 1.5


def glued_ratio(text) -> float:
    """Share of letters inside implausibly long runs (>= 18 letters).

    Ordinary pages average about 0.002; pages with lost spaces score 0.15 to
    0.9. A legitimate long word on a short page can also exceed the
    threshold, which only costs one re-read: the retry is kept solely when it
    is strictly less glued. Very short pages are never judged.
    """
    runs = _LETTER_RUN.findall(text or '')
    letters = sum(map(len, runs))
    if letters < GLUED_MIN_LETTERS:
        return 0.0
    return sum(len(run) for run in runs if len(run) >= 18) / letters


def _page_text(page):
    """Return (text, repaired) for one pdfplumber page."""
    text = page.extract_text() or ''
    if glued_ratio(text) <= GLUED_THRESHOLD:
        return text, False
    retry = page.extract_text(x_tolerance=RETRY_X_TOLERANCE) or ''
    if retry.strip() and glued_ratio(retry) < glued_ratio(text):
        return retry, True
    return text, False


def invalidate_changed_pdf_cache(instance, save_kwargs):
    """A replacement or removed file cannot keep the previous file's ML text.

    The upload processors run normally after this invalidation. Include the
    derived fields in partial saves so an update_fields=['file'] is safe too.
    """
    if not instance.pk:
        return
    update_fields = save_kwargs.get('update_fields')
    if update_fields is not None and 'file' not in update_fields:
        return
    old_name = type(instance)._base_manager.filter(pk=instance.pk).values_list('file', flat=True).first()
    field = instance.file
    changed = (field.name or '') != (old_name or '') or (bool(field) and not field._committed)
    if not changed:
        return
    fields = ['extracted_text', 'topics', 'summary', 'category', 'category_confidence', 'classification']
    instance.extracted_text = instance.summary = instance.category = ''
    instance.topics = []
    instance.category_confidence = None
    instance.classification = {}
    if update_fields is not None:
        save_kwargs['update_fields'] = set(update_fields) | set(fields)


def extract_pdf_from_file_object(file_obj, file_name: str = '', classify: bool = False) -> Dict[str, any]:
    """
    Extract PDF content from a Django UploadedFile or storage file handle.
    Works with local disk and S3-backed FileField (uses a temp file for pdfplumber).
    """
    # Keep the real extension so Word/PowerPoint uploads reach their reader;
    # anything else is still attempted as PDF (and yields no text if it is not one).
    extension = os.path.splitext((file_name or '').lower())[1]
    suffix = extension if extension in OFFICE_EXTENSIONS else '.pdf'
    tmp_path = None
    try:
        with tempfile.NamedTemporaryFile(delete=False, suffix=suffix) as tmp:
            if hasattr(file_obj, 'chunks'):
                for chunk in file_obj.chunks():
                    tmp.write(chunk)
            else:
                tmp.write(file_obj.read())
            tmp_path = tmp.name
        return extract_pdf_content(tmp_path, classify=classify)
    finally:
        if tmp_path and os.path.exists(tmp_path):
            os.unlink(tmp_path)


def extract_pdf_content(file_path: str, classify: bool = False) -> Dict[str, any]:
    """
    Extract text content from PDF and generate topics/keywords using TF-IDF
    
    Args:
        file_path: Path to the PDF file
        classify: Whether to classify document category using Naive Bayes
        
    Returns:
        Dictionary with:
        - text: Full extracted text
        - topics: List of top keywords/topics
        - summary: First 500 characters as summary
        - category: ML-predicted category (if classify=True)
        - confidence: Classification confidence (if classify=True)
    """
    result = {
        'text': '',
        'topics': [],
        'summary': '',
        'category': None,
        'confidence': None,
        'classification': None
    }
    
    # Check if file exists
    if not os.path.exists(file_path):
        logger.warning(f'PDF file not found: {file_path}')
        return result
    
    extension = os.path.splitext(file_path.lower())[1]
    if extension in OFFICE_EXTENSIONS:
        try:
            pages = _office_pages(file_path)
        except Exception as e:  # corrupt, renamed or oversized file: no text, never a crash
            logger.warning(f'Office document extraction failed: {e}')
            return result
        return _finish(result, pages, classify, {'version': EXTRACTION_VERSION, 'format': extension[1:],
                                                 'pages': len(pages),
                                                 'empty_pages': sum(not p.strip() for p in pages)})
    if extension != '.pdf':
        logger.warning(f'Unsupported document type: {file_path}')
        return result

    try:
        import pdfplumber
        
        # Extract text from PDF
        full_text = []
        repaired_pages = []
        with pdfplumber.open(file_path) as pdf:
            logger.info(f'Extracting text from {len(pdf.pages)} pages...')

            for page_num, page in enumerate(pdf.pages, 1):
                try:
                    text, repaired = _page_text(page)
                    if repaired:
                        repaired_pages.append(page_num)
                    if text:
                        full_text.append(text)
                        logger.info(f'Page {page_num}: {len(text)} chars')
                    else:
                        full_text.append('')
                except Exception as e:
                    logger.warning(f'Page {page_num} extraction failed: {e}')
                    full_text.append('')
                    continue
        
        if repaired_pages:
            logger.info(f'Re-read pages with lost word spacing: {repaired_pages}')
        return _finish(result, full_text, classify, {
            'version': EXTRACTION_VERSION, 'format': 'pdf', 'pages': len(full_text),
            'empty_pages': sum(not page.strip() for page in full_text), 'repaired_pages': repaired_pages})

    except ImportError:
        logger.error('pdfplumber not installed. Run: pip install pdfplumber')
    except Exception as e:
        logger.error(f'PDF extraction error: {e}')

    return result


def _finish(result, pages, classify, extraction):
    """Shared by every format: text, summary, keywords and optional classification."""
    # Font mappings can produce NULs, which PostgreSQL text fields cannot store.
    # Clean derived text while preserving page boundaries and the original upload bytes.
    combined_text = '\f'.join(pages).replace('\x00', '')
    result['text'] = combined_text
    result['extraction'] = extraction
    clean_text = re.sub(r'\s+', ' ', combined_text).strip()
    result['summary'] = clean_text[:500] + ('...' if len(clean_text) > 500 else '')
    logger.info(f'Extracted {len(combined_text)} characters')
    if combined_text:
        topics = extract_topics_tfidf(combined_text)
        result['topics'] = topics
        logger.info(f'Extracted {len(topics)} topics: {topics[:5]}...')
    if classify and combined_text:
        try:
            from .naive_bayes_classifier import classify_document
            classification = classify_document(combined_text)
            try:
                # Stored with the upload so analytics reads never re-parse the manuscript.
                from curriculum_analytics.application_areas import document_area
                classification = {**classification, 'document_area': document_area(combined_text)}
            except Exception as e:
                logger.warning(f'Application area pre-computation failed: {e}')
            result['category'] = classification['predicted_category']
            result['confidence'] = classification['confidence']
            result['classification'] = classification
            logger.info(f'Classified as: {classification["predicted_category"]} ({classification["confidence"]})')
        except Exception as e:
            logger.warning(f'Classification failed: {e}')
    return result


# Word and PowerPoint files are ZIP archives of XML: read them with the standard
# library (no extra dependency). Each slide becomes one "page" ('\f'-separated);
# a Word document is one page whose paragraphs are lines, so headings still work.
OFFICE_EXTENSIONS = {'.docx', '.pptx'}
OFFICE_MAX_PART_BYTES = 20 * 1024 * 1024   # one XML part; guards against zip bombs
OFFICE_MAX_SLIDES = 300
_WORD = '{http://schemas.openxmlformats.org/wordprocessingml/2006/main}'
_DRAWING = '{http://schemas.openxmlformats.org/drawingml/2006/main}'


def _office_pages(path):
    import zipfile
    from xml.etree import ElementTree

    def paragraphs(root, namespace):
        lines = []
        for paragraph in root.iter(namespace + 'p'):
            # Text boxes nest paragraphs; take each paragraph's own runs only once.
            text = ''.join(node.text or '' for node in paragraph.iter(namespace + 't'))
            if text.strip() and (not lines or lines[-1] != text):
                lines.append(text)
        return '\n'.join(lines)

    with zipfile.ZipFile(path) as archive:
        def part(name):
            if archive.getinfo(name).file_size > OFFICE_MAX_PART_BYTES:
                raise ValueError(f'{name} is too large to extract')
            return ElementTree.fromstring(archive.read(name))

        if path.lower().endswith('.docx'):
            return [paragraphs(part('word/document.xml'), _WORD)]
        slides = sorted((n for n in archive.namelist() if re.fullmatch(r'ppt/slides/slide\d+\.xml', n)),
                        key=lambda n: int(re.search(r'(\d+)\.xml$', n).group(1)))
        return [paragraphs(part(name), _DRAWING) for name in slides[:OFFICE_MAX_SLIDES]]


def extract_topics_tfidf(text: str, max_topics: int = 10) -> List[str]:
    """
    Extract top keywords/topics from text using TF-IDF
    
    Args:
        text: Input text
        max_topics: Maximum number of topics to extract
        
    Returns:
        List of top keywords
    """
    try:
        from sklearn.feature_extraction.text import TfidfVectorizer
        import numpy as np
        
        # Clean and preprocess text
        text = text.lower()
        text = re.sub(r'[^\w\s]', ' ', text)  # Remove punctuation
        text = re.sub(r'\s+', ' ', text).strip()  # Normalize whitespace
        
        # Check if text is too short
        if len(text.split()) < 10:
            logger.warning('Text too short for topic extraction')
            return []
        
        # TF-IDF vectorization with adjusted parameters for small corpus
        vectorizer = TfidfVectorizer(
            max_features=50,  # Consider top 50 terms (reduced from 100)
            stop_words='english',  # Remove common English words
            ngram_range=(1, 2),  # Include single words and 2-word phrases
            min_df=1,  # Minimum document frequency (must appear in at least 1 doc)
            max_df=1.0,  # Maximum document frequency (allow all frequencies)
        )
        
        # Fit and transform
        tfidf_matrix = vectorizer.fit_transform([text])
        feature_names = vectorizer.get_feature_names_out()
        
        # Get TF-IDF scores
        tfidf_scores = tfidf_matrix.toarray()[0]
        
        # Sort by score and get top keywords
        top_indices = np.argsort(tfidf_scores)[::-1][:max_topics]
        topics = [feature_names[i] for i in top_indices if tfidf_scores[i] > 0]
        
        return topics
        
    except ImportError:
        logger.error('scikit-learn not installed. Run: pip install scikit-learn')
        return []
    except Exception as e:
        logger.error(f'Topic extraction error: {e}')
        return []


def clean_text_for_search(text: str) -> str:
    """
    Clean extracted text for search indexing
    
    Args:
        text: Raw extracted text
        
    Returns:
        Cleaned text suitable for search
    """
    # Remove excessive whitespace
    text = re.sub(r'\s+', ' ', text)
    
    # Remove special characters but keep alphanumeric and basic punctuation
    text = re.sub(r'[^\w\s.,!?-]', '', text)
    
    # Normalize case
    text = text.lower()
    
    return text.strip()


def extract_metadata_from_text(text: str) -> Dict[str, str]:
    """
    Extract common metadata patterns from PDF text
    
    Args:
        text: Extracted PDF text
        
    Returns:
        Dictionary with extracted metadata
    """
    metadata = {}
    
    # Common patterns
    patterns = {
        'title': r'(?i)title[:\s]+([^\n]{5,100})',
        'author': r'(?i)author[:\s]+([^\n]{3,50})',
        'date': r'(?i)date[:\s]+([^\n]{5,30})',
        'abstract': r'(?i)abstract[:\s]+([^\n]{20,500})',
    }
    
    for key, pattern in patterns.items():
        match = re.search(pattern, text)
        if match:
            metadata[key] = match.group(1).strip()
    
    return metadata
