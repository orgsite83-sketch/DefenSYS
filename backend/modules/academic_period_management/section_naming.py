"""Section generation and conservative formatting matches, shared by all scopes.

Official labels retain their stored spelling. Never fuzzy-match a different class,
and never merge ambiguous legacy labels. Reads do not materialize any sections.
"""
import re
import unicodedata
from contextlib import contextmanager
from contextvars import ContextVar

from rest_framework.exceptions import ValidationError
from .models import SectionNamingPattern

DEFAULT_PATTERN = 'BSIT-{year}{section}'
YEARS = {'1st Year': '1', '2nd Year': '2', '3rd Year': '3', '4th Year': '4'}
BSIT = re.compile(r'^BSIT\s*[- ]?\s*([1-4])\s*([A-Z]+)$', re.I)
_resolvers = ContextVar('section_naming_resolvers', default=None)


@contextmanager
def section_resolution_context():
    if _resolvers.get() is not None:
        yield
        return
    token = _resolvers.set({})
    try:
        yield
    finally:
        _resolvers.reset(token)


def clean_section(value):
    if value is not None and not isinstance(value, str):
        raise ValidationError({'section': 'Section names must be text.'})
    value = unicodedata.normalize('NFC', value or '')
    return ' '.join(value.translate(str.maketrans('\u2010\u2011\u2012\u2013\u2212', '-----')).split())


def section_key(value):
    value = clean_section(value)
    match = BSIT.fullmatch(value)
    if match:
        return f'bsit-{match[1]}{match[2].casefold()}'
    return re.sub(r'\s*-\s*', '-', value).casefold()


def validate_pattern(value):
    if not isinstance(value, str):
        raise ValidationError({'pattern': 'Enter a section naming pattern.'})
    value = clean_section(value)
    if value.count('{year}') != 1 or value.count('{section}') != 1:
        raise ValidationError({'pattern': 'Include {year} and {section} exactly once.'})
    literals = value.replace('{year}', '').replace('{section}', '')
    if not re.fullmatch(r'[A-Za-z0-9 ._/-]*', literals) or len(value) > 80:
        raise ValidationError({'pattern': 'Use letters, numbers, spaces, separators, {year} and {section} (up to 80 characters).'})
    return value.replace('{year}', '\x00').replace('{section}', '\x01').upper().replace('\x00', '{year}').replace('\x01', '{section}')


def patterns():
    return dict(SectionNamingPattern.objects.values_list('year_level', 'pattern'))


def effective_pattern(year, settings=None):
    settings = patterns() if settings is None else settings
    return settings.get(year, settings.get('', DEFAULT_PATTERN))


def render_section(pattern, year, letter):
    return pattern.replace('{year}', YEARS[year]).replace('{section}', letter)


def section_letter(index):
    result = ''
    while index:
        index, remainder = divmod(index - 1, 26)
        result = chr(65 + remainder) + result
    return result


def pattern_parts(value, pattern):
    # Allow harmless spacing around literals and between the year and letter.
    regex = re.escape(pattern).replace(r'\{year\}', r'(?P<year>[1-4])').replace(
        r'\{section\}', r'(?P<section>[A-Z]+)')
    regex = regex.replace(r'\ ', r'\s*').replace(r'\-', r'\s*-\s*')
    regex = regex.replace('(?P<section>', r'\s*(?P<section>')
    match = re.fullmatch(regex, clean_section(value), re.I)
    return match.groupdict() if match else None


def known_sections(semester_id, year):
    from user_management.academic_records.models import StudentAcademicRecord
    from user_management.models import SectionInstructorAssignment
    from student_teams.models import StudentTeam, SectionAssignment, PITSectionRoster, PITEventRoster
    labels = set()
    for model in (StudentAcademicRecord, StudentTeam, SectionAssignment, SectionInstructorAssignment, PITSectionRoster):
        labels.update(model.objects.filter(semester_id=semester_id, year_level=year)
            .exclude(section='').values_list('section', flat=True).distinct())
    labels.update(PITEventRoster.objects.filter(event__semester_id=semester_id,
        event__year_level=year).exclude(section='').values_list('section', flat=True).distinct())
    return sorted(labels, key=section_key)


class SectionResolver:
    """A batch-local snapshot; construct again at commit to recheck current labels."""
    def __init__(self, semester_id):
        self.semester_id = semester_id
        self.settings = patterns()
        self.by_year = {}

    def resolve(self, value, year, *, require_pattern=False):
        raw_value = value
        value = clean_section(value)
        if not value:
            return ''
        if len(value) > 80:
            raise ValidationError({'section': 'Section names must be at most 80 characters.'})
        if year not in self.by_year:
            self.by_year[year] = known_sections(self.semester_id, year) if self.semester_id else []
        matches = [label for label in self.by_year[year] if section_key(label) == section_key(value)]
        pattern = effective_pattern(year, self.settings)
        parts = pattern_parts(value, pattern)
        if parts:
            rendered = render_section(pattern, year, parts['section'].upper()) if year in YEARS else value
            matches = list(set(matches) | {label for label in self.by_year[year]
                if section_key(label) == section_key(rendered)}) if parts['year'] == YEARS.get(year) else matches
        if len(matches) > 1:
            # An exact existing label remains addressable; variants are ambiguous.
            if raw_value in matches:
                return raw_value
            raise ValidationError({'section': 'Several existing sections match this spelling. Select the exact official section.'})
        if matches:
            return matches[0]
        if require_pattern and (not parts or parts['year'] != YEARS.get(year)):
            raise ValidationError({'section': 'Choose an existing section or a name generated by the section pattern.'})
        if parts and parts['year'] == YEARS.get(year):
            result = render_section(pattern, year, parts['section'].upper())
        else:
            match = BSIT.fullmatch(value)
            result = f'BSIT-{match[1]}{match[2].upper()}' if match else value
        self.by_year[year].append(result)
        return result


def get_section_resolver(semester_id):
    cache = _resolvers.get()
    if cache is None:
        resolver = SectionResolver(semester_id)
    else:
        if semester_id not in cache:
            cache[semester_id] = SectionResolver(semester_id)
        resolver = cache[semester_id]
    return resolver


def resolve_section(value, semester_id, year, *, require_pattern=False):
    return get_section_resolver(semester_id).resolve(value, year, require_pattern=require_pattern)


def section_pattern_warning(value, year, settings):
    if not value or year not in YEARS:
        return ''
    pattern = effective_pattern(year, settings)
    parts = pattern_parts(value, pattern)
    match = BSIT.fullmatch(clean_section(value)) if pattern == DEFAULT_PATTERN else None
    if (parts and parts['year'] == YEARS[year]) or (match and match[1] == YEARS[year]):
        return ''
    return 'Official section differs from the naming format. Its name will be kept.'


def normalize_import_sections(rows, semester, *, section='', year=''):
    """Normalize sheet/row labels together before grouping metadata or validation."""
    from student_teams.team_levels import normalize_year_level
    resolver = SectionResolver(semester.pk if semester else None)

    def resolve(value, row_year=''):
        match = BSIT.fullmatch(clean_section(value))
        inferred = next((y for y, n in YEARS.items() if match and n == match[1]), '')
        return resolver.resolve(value, normalize_year_level(row_year) or year or inferred)

    section = resolve(section) if ',' not in section else section
    normalized = []
    for row in rows:
        if isinstance(row, dict):
            row = dict(row)
            row['section'] = resolve(row.get('section') or (section if ',' not in section else ''),
                row.get('year_level') or row.get('level', '').rsplit(' ', 1)[0])
        normalized.append(row)
    return normalized, section
