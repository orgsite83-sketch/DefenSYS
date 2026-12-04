"""Deterministic presentation metadata for already-public repository files.

Document stages come from their labels, never a research-topic classifier.
Overviews quote an existing section; they do not generate paper summaries.
"""

from collections import OrderedDict
import hashlib
import html
import re
import json
from pathlib import PurePosixPath
from threading import Lock


DOCUMENT_LABELS = {
    'concept': 'Concept Paper',
    'chapters': 'Chapters 1–3',
    'final': 'Final Manuscript',
    'document': 'Document',
    'poster': 'Poster',
    'video': 'Video',
    'other': 'Other Output',
}
VIDEO_EXTENSIONS = {'.mp4', '.webm', '.mov', '.m4v', '.avi', '.mkv'}
IMAGE_EXTENSIONS = {'.png', '.jpg', '.jpeg', '.webp', '.gif', '.svg'}
DOCUMENT_EXTENSIONS = {'.pdf', '.doc', '.docx', '.txt', '.odt', '.rtf'}

def clean_document_text(text):
    value = html.unescape(str(text or ''))
    value = re.sub(r'<br\s*/?>|</(?:p|div)>', '\n', value, flags=re.I)
    value = re.sub(r'<[^>]+>', '', value)
    value = re.sub(r'\(cid:\d+\)', '', value)
    return value.replace('\r\n', '\n').replace('\r', '\n')


# Preferred overview sections, best first. Canonical names come from the
# shared manuscript reader, so the repository, curriculum insights and the
# classifier agree on what "Background of the Study" is.
OVERVIEW_SECTIONS = (
    ('Abstract', {'abstract'}),
    ('Background of the Study', {'background of the study', 'background of study', 'background',
                                 'background and rationale', 'introduction / background'}),
    ('Introduction', {'introduction'}),
    ('Project Description', {'project description'}),
    # Short concept papers and PIT outputs often have only these (2026-12-04).
    ('Project Purpose', {'project purpose'}),
    ('Proposed System', {'proposed system features', 'proposed system and key functions', 'system features',
                         'main features', 'system functionality'}),
    ('Statement of the Problem', {'statement of the problem', 'problem statement'}),
    ('Objectives', {'general objectives', 'objectives', 'project objectives'}),
)
# overview-3: concept/PIT sections, then the first genuine prose paragraph.
OVERVIEW_VERSION = 'overview-3'
# Approval sheets, certifications and acknowledgements are prose too, but not about the project.
FRONT_MATTER_PROSE = re.compile(
    r'partial fulfil|hereby|recommended for (?:approval|acceptance)|accepted and approved|approved by|'
    r'submitted (?:by|to)|in compliance with|acknowledg|dedicat|table of contents|curriculum vitae|'
    r'all rights reserved', re.I)
_SENTENCE = re.compile(r'[^.!?]{25,}?[.!?](?=\s|$)')
OVERVIEW_MIN_CHARACTERS = 40
OVERVIEW_MAX_CHARACTERS = 3500


_overview_cache = OrderedDict()
_overview_lock = Lock()
OVERVIEW_CACHE_SIZE = 2048  # small dicts (<= ~3.5 KB each); text itself is not kept


def document_overview(text, fallback=''):
    """Quote an authored abstract/background section, or nothing.

    Cover pages, approval sheets, tables of contents, Chapter II and
    references are excluded by the shared reader. There is deliberately no
    "first N characters" fallback: that showed cover pages as overviews.
    `fallback` is accepted for compatibility and intentionally unused.

    Search builds overviews for every visible entry on each request, so pure
    results are cached per text digest in bounded process memory.
    """
    key = hashlib.sha256(str(text or '').encode('utf-8', 'surrogatepass')).digest()
    with _overview_lock:
        cached = _overview_cache.get(key)
        if cached is not None:
            _overview_cache.move_to_end(key)
            return dict(cached)
    overview = _document_overview(text)
    with _overview_lock:
        _overview_cache[key] = overview
        while len(_overview_cache) > OVERVIEW_CACHE_SIZE:
            _overview_cache.popitem(last=False)
    return dict(overview)


def _document_overview(text):
    from repository.deliverables.manuscript_sections import has_headings, manuscript_sections

    source = clean_document_text(text)[:180000]
    structured = has_headings(source)
    passages = manuscript_sections(source)
    for label, names in OVERVIEW_SECTIONS:
        if label == 'Project Description' and not structured:
            continue  # the reader's unstructured fallback, not an authored section
        # Join consecutive passages of the first matching section (it may span pages).
        chosen, started = [], False
        for passage in passages:
            if passage['section'].casefold() in names and (not started or
                                                           passage['section'] == chosen[0]['section']):
                chosen.append(passage)
                started = True
            elif started:
                break
        content = ' '.join(p['text'] for p in chosen).strip()
        if len(content) >= OVERVIEW_MIN_CHARACTERS:
            return {'overview_label': label, 'overview_text': content[:OVERVIEW_MAX_CHARACTERS],
                    'overview_page': chosen[0]['page'] if '\f' in source else None}
    paragraph = _first_prose_paragraph(source)
    if paragraph:
        text, page = paragraph
        return {'overview_label': 'Excerpt', 'overview_text': text,
                'overview_page': page if '\f' in source else None}
    return {'overview_label': '', 'overview_text': '', 'overview_page': None}


def _first_prose_paragraph(source):
    """First run of real sentences, for documents without recognised sections.

    Cover pages are short title-case lines; approval and acknowledgement pages
    are excluded by wording. Requires two full sentences of mostly lower-case
    words, so titles, names and lists cannot qualify. Returns (text, page) or None.
    """
    for page_number, page in enumerate(source.split('\f'), 1):
        if FRONT_MATTER_PROSE.search(page):
            continue
        flat = re.sub(r'\s+', ' ', page).strip()
        sentences = [m.group(0).strip() for m in _SENTENCE.finditer(flat)]
        run = []
        for sentence in sentences:
            words = re.findall(r'[A-Za-z]+', sentence)
            prose = (len(words) >= 8 and '....' not in sentence and
                     sum(w[0].isupper() for w in words) / len(words) < 0.4)
            if prose:
                run.append(sentence)
                if len(' '.join(run)) >= 600:
                    break
            elif len(run) >= 2:
                break
            else:
                run = []
        if len(run) >= 2:
            return ' '.join(run)[:OVERVIEW_MAX_CHARACTERS], page_number
    return None


def document_kind(entry):
    filename = str(entry.get('file_name') or '')
    extension = PurePosixPath(filename.lower()).suffix
    label = str(entry.get('deliverable_label') or '')
    words = re.sub(r'[_–—.-]', ' ', f'{label} {filename}').lower()
    if extension in VIDEO_EXTENSIONS:
        return 'video'
    if re.search(r'\bposter\b', words):
        return 'poster'
    if extension in IMAGE_EXTENSIONS:
        return 'other'
    if extension and extension not in DOCUMENT_EXTENSIONS:
        return 'other'
    if re.search(r'\bconcept(?:\s+(?:paper|proposal))?\b', words):
        return 'concept'
    if re.search(r'\bchapters?\s*1\s*(?:to\s*|\s+)?[23]\b', words):
        return 'chapters'
    if re.search(r'\b(?:final|approved|full)\s+(?:manuscript|paper|research)\b|\bmanuscript\b', words):
        return 'final'
    return 'document'


def enrich_library_entry(entry):
    deliverable_id = str(entry.get('deliverable_id') or '').strip()
    # IDs are local to a stage/event and academic context. Legacy filenames
    # and inferred document kinds do not establish a deliverable association.
    entry['deliverable_key'] = json.dumps([
        entry.get('type'), entry.get('academic_year'), entry.get('semester'),
        entry.get('stage'), entry.get('pit_event_config_id'), deliverable_id,
    ], separators=(',', ':'), ensure_ascii=False) if deliverable_id else ''
    entry['deliverable_group_label'] = (
        str(entry.get('deliverable_label') or '').strip() if deliverable_id else ''
    ) or 'Other materials'
    kind = document_kind(entry)
    document_label = DOCUMENT_LABELS[kind]
    if kind == 'chapters':
        chapter_range = re.search(r'chapters?\s*1\s*(?:[-_–—]|to|\s)\s*([23])\b',
                                  f"{entry.get('deliverable_label', '')} {entry.get('file_name', '')}".replace('_', ' '), re.I)
        if chapter_range:
            document_label = f'Chapters 1–{chapter_range[1]}'
    title = str(entry.get('project_title') or '').strip()
    if not title:
        filename = str(entry.get('file_name') or '')
        candidate = re.sub(r'[_]+', ' ', PurePosixPath(filename).stem).strip()
        generic = re.search(r'\b(?:approved concept|concept paper|final manuscript|chapter[s]? 1)\b', candidate, re.I)
        title = candidate if candidate and not generic else str(entry.get('team_name') or 'Research project')
    team_id = entry.get('team_id')
    # Unlinked uploads remain independent; matching team names is insufficient.
    project_key = ':'.join(str(part or '') for part in (
        entry.get('type'), team_id, entry.get('project_version', 1),
        entry.get('academic_year'), entry.get('semester'),
    )) if team_id else f"entry:{entry['id']}"
    is_document = kind in ('concept', 'chapters', 'final', 'document')
    overview = document_overview(entry.get('extracted_text'), entry.get('summary')) if is_document else {
        'overview_label': 'Description', 'overview_text': str(entry.get('description') or ''),
        'overview_page': None,
    }
    entry.update(project_key=project_key, display_title=title, document_kind=kind,
                 document_label=document_label, overview_source=entry.get('deliverable_label') or document_label,
                 **overview)
    return entry
