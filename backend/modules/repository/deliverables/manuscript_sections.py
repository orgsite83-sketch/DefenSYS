"""Conservative manuscript sections shared by evidence readers, without I/O.

Headings must occupy a line or use an explicit colon. Ordinary sentences such
as "implementation improves ..." must not silently change section identity.
"""
import re


# v2 (2026-12-03): front-matter headings close sections; TOC pages without dot
# leaders are recognised; unstructured documents restart on each page.
# v3 (2026-12-04): concept-paper template headings ("Proposed Solution",
# "Comparisons of Related System", "Technologies Used in <Name>").
# v4 (2026-12-04): general pitch-deck slide titles and "NN / Title" slide numbers.
SECTION_VERSION = 'manuscript-sections-4'
ALIASES = {
    'general objective': 'general objectives', 'specific objective': 'specific objectives',
    'statement of objectives': 'objectives', 'statement of the objectives': 'objectives',
    'objectives of the study': 'objectives', 'objectives of study': 'objectives',
    'objectives of the project': 'project objectives', 'objectives of project': 'project objectives',
    'system objectives': 'project objectives',
    'overview of the proposed system': 'proposed system features',
    'proposed key features': 'proposed system features', 'proposed system': 'proposed system features',
    'proposed innovation': 'project purpose', 'beneficiaries': 'target beneficiaries',
    'target users': 'target beneficiaries',
    'hardware and software requirements': 'technology stack',
    'software requirements': 'technology stack', 'development tools and technologies': 'technology stack',
    'system architecture': 'technical architecture', 'system architecture and development': 'technical architecture',
    'scope and limitation': 'scope and limitations',
    # Concept-paper template (2026-12-04).
    'proposed solution': 'proposed system features', 'proposed solutions': 'proposed system features',
    'technologies used': 'technology stack', 'technology used': 'technology stack',
    'tools and technologies': 'technology stack', 'technologies': 'technology stack',
    # General pitch-deck slide titles (2026-12-04), used by concept/PIT presentations.
    'problem': 'statement of the problem', 'the problem': 'statement of the problem',
    'the challenge': 'statement of the problem', 'challenge': 'statement of the problem',
    'solution': 'proposed system features', 'our solution': 'proposed system features',
    'the solution': 'proposed system features', 'our concept': 'proposed system features',
    'the concept': 'proposed system features', 'the proposal': 'proposed system features',
    'our proposal': 'proposed system features', 'how it works': 'proposed system features',
    'features': 'proposed system features', 'key features': 'proposed system features',
    'core features': 'proposed system features', 'capabilities': 'proposed system features',
    'product capabilities': 'proposed system features', 'system capabilities': 'proposed system features',
    'tech stack': 'technology stack', 'technology': 'technology stack',
    'expected impact': 'expected outputs and outcomes', 'impact': 'expected outputs and outcomes',
}
# "03 / Core features": slide numbers in presentation exports.
_SLIDE_NUMBER = re.compile(r'^\d{1,2}\s*/\s*(?=[A-Za-z])')
# Template headings often name the project: "System Architecture for WasteLess",
# "Technologies Used in WasteLess". Only these titles accept such a suffix.
NAMED_HEADINGS = ('system architecture', 'technical architecture', 'technologies used', 'technology used',
                  'technology stack', 'proposed solution', 'system features')
_NAMED = re.compile(r'^(' + '|'.join(NAMED_HEADINGS) + r')\s*(?:for|of|in)\s*(\S.{0,60})$', re.I)
_NAMED_GLUED = re.compile(r'^(' + '|'.join(t.replace(' ', '') for t in NAMED_HEADINGS) + r')(?:for|of|in)\w')
_NAMED_BY_COMPACT = {title.replace(' ', ''): title for title in NAMED_HEADINGS}
KNOWN = {
    'abstract', 'introduction', 'introduction / background', 'background',
    'background and rationale', 'background of study', 'background of the study',
    'problem statement', 'statement of the problem', 'project purpose', 'project description',
    'objectives', 'project objectives', 'general objectives', 'specific objectives',
    'proposed system features', 'proposed system and key functions', 'system features',
    'functional requirements', 'main features', 'system functionality',
    'target beneficiaries', 'target users and information requirements',
    'implementation', 'technical architecture', 'technology stack', 'methodology',
    'scope', 'scope and limitations', 'scope and boundaries', 'success indicators',
    'expected output', 'expected outputs', 'expected outputs and outcomes',
    'expected outputs and initial success indicators', 'proposed development and validation plan',
    'results', 'conclusion',
}
EXCLUDED = re.compile(
    r'^(?:review of (?:the )?related (?:literature|literatures|studies|systems)|'
    r'review of literature|related (?:work|literature|studies|systems)|literature review|'
    r'references|bibliography|significance of (?:the )?study|definition of terms|'
    r'conceptual framework|theoretical framework|risk considerations and safeguards|'
    r'preliminary technology considerations|research design|research methodology|'
    r'data gathering|scope and limitation(?:s)? of (?:the )?study)\b', re.I)
NUMBER = re.compile(r'^\s*\d+(?:\.\d+)*[.)]?\s*(?=[A-Za-z])')
EXCLUDED_TITLES = {
    'significance of the study', 'significance of study', 'definition of terms',
    'conceptual framework', 'theoretical framework', 'research design', 'research methodology',
    'review of related literature', 'review of related literatures', 'review of related literature and studies',
    'review of related literature and related systems', 'review of related systems', 'references', 'bibliography',
    'risk considerations and safeguards', 'preliminary technology considerations',
    'scope and limitation of the study', 'scope and limitations of the study',
    # Other people's systems: their features are never evidence for this project.
    'comparisons of related system', 'comparisons of related systems', 'comparison of related system',
    'comparison of related systems', 'comparison of existing systems', 'comparison of similar systems',
    'related system', 'existing systems', 'similar systems',
}
# Front-matter/back-matter page titles. Recognised only when the whole line is
# the title (never as a prose prefix), and they close any active section, so
# "DEDICATION" can no longer be read as the body of a preceding "ABSTRACT".
FRONT_MATTER = {
    'title page', 'approval sheet', 'certificate of approval', 'dedication', 'acknowledgement',
    'acknowledgment', 'acknowledgements', 'acknowledgments', 'aknowledgement', 'aknowledgment',
    'table of contents', 'list of figures', 'list of tables', 'list of appendices',
    'appendix', 'appendices', 'curriculum vitae',
}
COMPACT_HEADINGS = [(re.compile(r'^' + r'\s*'.join(re.escape(word) for word in title.split()), re.I),
                     ALIASES.get(title, title))
                    for title in sorted(KNOWN | set(ALIASES) | EXCLUDED_TITLES, key=len, reverse=True)]
COMPACT_LOOKUP = {re.sub(r'\s+', '', title): ALIASES.get(title, title)
                  for title in KNOWN | set(ALIASES) | EXCLUDED_TITLES | FRONT_MATTER}
CHAPTER = re.compile(r'^chapter\s*(\d+|[ivx]+)\b\s*[:.\-–—\ufffd]?\s*(.*)$', re.I)
LEADER = re.compile(r'\.{3,}|(?:\.\s){4,}|\ufffd{4,}|\u2026{3,}')
METADATA = re.compile(r'^(?:team members?|adviser|advisor|submitted by|submitted to|'
                      r'concept paper page|page \d)\b', re.I)
CONTEXT = {'abstract', 'introduction', 'introduction / background', 'background',
           'background and rationale', 'background of study', 'background of the study',
           'problem statement', 'statement of the problem', 'project description'}
PRIMARY = {'general objectives', 'objectives', 'project objectives', 'project purpose'}
FUNCTIONS = {'specific objectives', 'proposed system features', 'proposed system and key functions',
             'system features', 'functional requirements', 'main features', 'system functionality'}
# Precompiled: these run once or twice per manuscript line on analytics reads.
_SLASH = re.compile(r'\s*/\s*')
_SPACE = re.compile(r'\s+')
_CID = re.compile(r'\(cid:\d+\)')
_PAGE_NUMBER = re.compile(r'\d+|[ivx]+', re.I)
_SUBSECTION = re.compile(r'^\d+(?:\.\d+)+[.)]?\s+(?!to\b)', re.I)
_LIST_PAGE = re.compile(r'(?im)^\s*(?:table\s*of\s*contents|list\s*of\s*(?:figures|tables))\s*$')
_BIBLIOGRAPHY = re.compile(r'^(?:references|bibliography)\b')
# "1.3 Project Objectives 29" / "ABSTRACT iii": a heading followed by a page number.
_TOC_ENTRY = re.compile(r'^(.*?\S)\s+(?:\d{1,3}|[ivxlc]{1,6})$', re.I)


def heading(line):
    """Return (canonical heading, explicit inline content), or None."""
    value = NUMBER.sub('', _SLIDE_NUMBER.sub('', line.strip())).strip().strip('#').strip()
    title, separator, body = value.partition(':')
    title = _SLASH.sub(' / ', title).strip(' .').casefold()
    title = ALIASES.get(title, title)
    if title in KNOWN or EXCLUDED.match(title):
        return title, body.strip() if separator else ''
    # PDF fonts sometimes lose spaces inside headings. A numbered heading may
    # also share a line with its paragraph; ordinary unnumbered prose cannot.
    numbered = bool(NUMBER.match(line))
    if not numbered:
        canonical = COMPACT_LOOKUP.get(_SPACE.sub('', value.strip(' .:')).casefold())
        return (canonical, '') if canonical else _named_heading(value)
    for pattern, canonical in COMPACT_HEADINGS:
        match = pattern.match(value)
        if match and (numbered or not value[match.end():].strip(' .:')):
            return canonical, value[match.end():].strip(' .:')
    return None


def _named_heading(value):
    """'Technologies Used in WasteLess' / 'SystemArchitectureforWasteLess' -> canonical title.

    Only short, unpunctuated lines starting with a NAMED_HEADINGS title qualify,
    so ordinary sentences cannot open a section.
    """
    text = value.strip(' :')
    # Cheap length guard first: this runs for most prose lines on every read.
    if not text or len(text) > 90 or text.endswith('.') or len(text.split()) > 9:
        return None
    match = _NAMED.match(text)
    if match:
        title = match[1].casefold()
    else:
        glued = _NAMED_GLUED.match(_SPACE.sub('', text).casefold())
        title = _NAMED_BY_COMPACT[glued[1]] if glued else None
    if not title:
        return None
    title = ALIASES.get(title, title)
    return (title, '') if title in KNOWN else None


def _content_heading(line):
    found = heading(line)
    return found if found and found[0] not in FRONT_MATTER else None


def has_headings(text):
    """True when at least one recognised content heading or chapter line exists.

    Without headings, manuscript_sections() labels all text 'project
    description' — including cover pages — so presentation callers must not
    treat that fallback as an authored section. Front-matter titles alone do
    not make a document structured.
    """
    return any(_content_heading(line) or CHAPTER.match(line.strip()) for line in (text or '').splitlines()
               if not LEADER.search(line))


def _toc_entry(line):
    """'1.3 Project Objectives 29' — a bare heading followed by a page number.

    A heading with inline content ('General Objective: ... within 30') is not
    an entry, so real objectives ending in a number are never discarded.
    """
    entry = _TOC_ENTRY.match(line.strip())
    if not entry:
        return False
    found = heading(entry[1])
    return bool(CHAPTER.match(entry[1]) or (found and not found[1]))


def _list_line(line):
    return bool(LEADER.search(line) or _LIST_PAGE.search(line) or _toc_entry(line))


def _is_list_page(page, lines):
    """Table of contents / list of figures, with or without dot leaders."""
    if _LIST_PAGE.search(page) or sum(bool(LEADER.search(line)) for line in lines) >= 3:
        return True
    return sum(_toc_entry(line) for line in lines) >= 3


def _after_list(lines):
    """Lines after a list block when Chapter I starts on the same extracted page.

    Some PDFs put "LIST OF TABLES" and "CHAPTER I / INTRODUCTION" on one page.
    Resume only at a real chapter line after the last list line; otherwise the
    whole page stays excluded, as before.
    """
    last = max((index for index, line in enumerate(lines) if _list_line(line)), default=-1)
    for index in range(last + 1, len(lines)):
        if CHAPTER.match(lines[index].strip()):
            return lines[index:]
    return []


def manuscript_sections(text):
    """Read full documents, retaining page/section boundaries and excluding RRL.

    TOC pages cannot establish a section. Chapter II stays excluded even when
    a cited paper has headings like Objectives or Implementation. Unknown
    numbered subsections close an active section rather than inheriting it.
    """
    pages = (text or '').split('\f')
    structured = has_headings(text)
    section = '' if structured else 'project description'
    literature = False
    bibliography = False
    passages, seen = [], set()
    for page_number, page in enumerate(pages, 1):
        lines = page.splitlines()
        if not structured:
            # Without headings every page is description, except list and
            # front-matter pages, which only suppress themselves.
            section = 'project description'
        if _is_list_page(page, lines):
            section = ''
            lines = _after_list(lines)
            if not lines:
                continue
        for raw in lines:
            line = _SPACE.sub(' ', _CID.sub(' ', raw)).strip(' •\t')
            if (not line or LEADER.search(line) or METADATA.match(line) or
                    _PAGE_NUMBER.fullmatch(line)):
                continue
            chapter = CHAPTER.match(line)
            if chapter:
                literature = chapter[1].casefold() in ('ii', '2')
                bibliography = False
                section = ''
                line = chapter[2]
                if not line:
                    continue
            if literature or bibliography:
                continue
            match = heading(line)
            if match:
                section, line = match
                bibliography = bool(_BIBLIOGRAPHY.match(section))
                if EXCLUDED.match(section) or section in FRONT_MATTER or section in EXCLUDED_TITLES:
                    section = ''
            elif _SUBSECTION.match(line):
                section = ''
                continue
            if not section or not line:
                continue
            fingerprint = (section, line.casefold())
            if fingerprint in seen:
                continue
            seen.add(fingerprint)
            tier = 4 if section == 'general objectives' else 3 if section in PRIMARY else 2 if section in FUNCTIONS else 1
            weight = 1 if section in CONTEXT or section.startswith('scope') or section == 'methodology' else 3
            if passages and (passages[-1]['section'], passages[-1]['page']) == (section.title(), page_number):
                passages[-1]['text'] += ' ' + line
            else:
                passages.append({'section': section.title(), 'page': page_number, 'tier': tier,
                                 'weight': weight, 'text': line})
    return passages
