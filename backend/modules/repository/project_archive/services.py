from grading.constants import PASS_GRADE_THRESHOLD
from defensys_backend.file_cleanup import delete_repository_file_on_commit, replacement_file_name
from defensys_backend.read_projection import read_memoize
from defensys_backend.upload_validation import MB, validate_upload
import csv
import io
import re
from datetime import datetime
from decimal import Decimal

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.exceptions import PermissionDenied, ValidationError
from django.db import transaction
from django.db.models import Q, F

from academic_period_management.models import Semester, SchoolYear
from authentication_access_control.audit import audit_scope_metadata, log_high_impact_action
from authentication_access_control.models import SystemAuditLog
from defense.scheduler.models import PitEventGradingConfig
from defense.stages.models import StageGradingConfig
from grading.grades.models import TeamGrade
from repository.deliverables.models import DeliverableSubmission
from repository.entry_payloads import apply_list_entry_options
from repository.archive.ml_search import filter_and_rank_entries
from repository.archive.models import PIT_SEMESTER_LABELS, PIT_YEAR_PREFIX_LABELS, ArchiveEntry
from student_teams.models import StudentTeam
from student_teams.term_scope import get_active_semester
from .constants import (
    DEFAULT_AUDIT_PAGE_LIMIT,
    MAX_AUDIT_PAGE_LIMIT,
    STATUS_OPTIONS,
    SUBMISSION_KIND_OPTIONS,
    TYPE_OPTIONS,
)
from .grouping import (
    augment_deliverable_missing_rows,
    deliverable_summary_payload,
    grouped_by_stage_for_team,
    options_payload,
    resolve_team_view_error,
    team_counts_payload,
    track_from_entry_type,
)
from .folders import academic_term_folder_key, archive_folder_payload
from .payloads import (
    _archive_pit_event,
    capstone_entry_payload,
    capstone_archive_entry_payload,
    pit_entry_payload,
)
from .models import ProjectArchiveLog

RepositoryAuditLog = ProjectArchiveLog
from .trail import audit_trail, log_action

User = get_user_model()


PIT_PREFIX_BY_YEAR = {
    '1st Year': '1stYear',
    '2nd Year': '2ndYear',
    '3rd Year': '3rdYear',
}

PIT_FILENAME_RE = re.compile(
    r'^(?P<prefix>1stYear|2ndYear|3rdYear)\.(?P<course>[A-Za-z0-9]+)\.'
    r'(?P<project>[A-Za-z0-9_-]+)\.(?P<semester>1stSemester|2ndSemester|Summer)\.pdf$',
    re.IGNORECASE,
)

CAPSTONE_DEFAULT_COURSE = 'CAP301'
CAPSTONE_YEAR_PREFIX = '3rdYear'
CAPSTONE_YEAR_LEVEL = '3rd Year'

CAPSTONE_PREFIX_BY_YEAR = {
    '3rd Year': '3rdYear',
    '4th Year': '4thYear',
}

CAPSTONE_COURSE_BY_YEAR = {
    '3rd Year': 'CAP301',
    '4th Year': 'CAP401',
}


def _default_capstone_course_for_year(year_level):
    return CAPSTONE_COURSE_BY_YEAR.get(year_level, 'CAP301')


VALID_ARCHIVE_EXTENSIONS = (
    'pdf', 'mp4', 'mov', 'webm', 'mkv', 'avi',
    'png', 'jpg', 'jpeg', 'webp', 'svg', 'gif',
    'zip', 'rar', '7z', 'tar', 'gz',
    'docx', 'doc', 'pptx', 'ppt', 'xlsx', 'xls', 'csv',
    'mp3', 'wav', 'aac', 'ogg',
)
VALID_EXTENSIONS_PATTERN = r'(pdf|mp4|mov|webm|mkv|avi|png|jpg|jpeg|webp|svg|gif|zip|rar|7z|docx|pptx|xlsx|csv|mp3|wav)'

CAPSTONE_FILENAME_RE = re.compile(
    r'^(?P<prefix>3rdYear|4thYear)\.(?P<course>[A-Za-z0-9]+)\.'
    rf'(?P<project>[A-Za-z0-9_-]+)\.(?P<semester>1stSemester|2ndSemester|Summer)\.(?P<ext>{VALID_EXTENSIONS_PATTERN})$',
    re.IGNORECASE,
)

def is_admin(user):
    return getattr(user, 'role', None) == 'admin' or getattr(user, 'is_superuser', False)



def pit_event_matches_year_level(event_name, year_level, semester=None):
    from defense.scheduler.event_scope import pit_year
    year = pit_year(year_level)
    semester = semester or get_active_semester()
    return bool(year and semester and PitEventGradingConfig.objects.filter(
        semester=semester, event_name__iexact=(event_name or '').strip(), year_level=year,
    ).exists())


def completed_pit_events(semester=None, year_level=None):
    semester = semester or get_active_semester()
    queryset = PitEventGradingConfig.objects.filter(is_officially_complete=True)
    if semester:
        queryset = queryset.filter(semester=semester)
    if year_level:
        queryset = queryset.filter(year_level=year_level)
    return queryset


@read_memoize(copy=True)
def all_completed_pit_event_ids(semester=None, year_level=None):
    semester = semester or get_active_semester()
    if not semester:
        return []
    return list(
        PitEventGradingConfig.objects.filter(
            semester=semester,
            is_officially_complete=True,
            **({'year_level': year_level} if year_level else {}),
        ).values_list('id', flat=True)
    )


@read_memoize(copy=True)
def all_completed_pit_event_names(semester=None, year_level=None):
    semester = semester or get_active_semester()
    if not semester:
        return []
    return list(
        PitEventGradingConfig.objects.filter(
            semester=semester,
            is_officially_complete=True,
            **({'year_level': year_level} if year_level else {}),
        ).values_list('event_name', flat=True)
    )


def pit_archive_queue_statuses():
    return [TeamGrade.STATUS_PUBLISHED]


def _complete_passing_grades(scope):
    """Archive eligibility: complete PIT scores, or passing Capstone grades."""
    grades = TeamGrade.objects.filter(
        scope=scope,
        panel_score__isnull=False,
        peer_score__isnull=False,
        final_grade__isnull=False,
    )
    if scope == TeamGrade.SCOPE_CAPSTONE:
        grades = grades.filter(status=TeamGrade.STATUS_PUBLISHED).filter(
            Q(verdict=TeamGrade.VERDICT_APPROVED) | Q(
                verdict=TeamGrade.VERDICT_APPROVED_WITH_REVISIONS, revisions_cleared_at__isnull=False)
        ).filter(Q(adviser_weight=0) | Q(adviser_score__isnull=False))
    return grades


def pit_upload_window_open(year_level, semester=None):
    if not year_level:
        return False
    queue = pit_archive_upload_queue(year_level, semester=semester)
    if queue:
        return True
    semester = semester or get_active_semester()
    event_names = all_completed_pit_event_names(semester=semester, year_level=year_level)
    event_ids = all_completed_pit_event_ids(semester=semester, year_level=year_level)
    if not event_names and not event_ids:
        return False
    return _complete_passing_grades(TeamGrade.SCOPE_PIT).filter(
        team__year_level=year_level,
    ).filter(
        Q(pit_event_config_id__in=event_ids)
        | Q(pit_event_config__isnull=True, stage_label__in=event_names)
    ).exists()


def _project_slug(value):
    cleaned = re.sub(r'[^A-Za-z0-9_-]', '', (value or '').replace(' ', ''))
    return cleaned or 'ProjectTitle'


def _default_course_for_year(year_level):
    return {
        '1st Year': 'PIT101',
        '2nd Year': 'PIT201',
        '3rd Year': 'PIT301',
    }.get(year_level, 'PIT301')


def suggested_pit_file_name(team, year_level, semester_label='1st Semester', event_name=''):
    prefix = PIT_PREFIX_BY_YEAR.get(year_level, '3rdYear')
    course = _default_course_for_year(year_level)
    project = _project_slug(team.project_title if team else 'ProjectTitle')
    semester_key = '1stSemester'
    for key, label in PIT_SEMESTER_LABELS.items():
        if label == semester_label:
            semester_key = key
            break

    # Look up PIT event configuration for custom template
    template = ''
    if event_name:
        from academic_period_management.models import Semester
        semester_obj = team.semester if team else Semester.objects.filter(is_active=True).first()
        if semester_obj:
            config = _archive_pit_event(semester_obj.pk, year_level, event_name)
            if config:
                template = config.archive_file_template.strip()

    if template:
        resolved = template.replace('{year}', prefix)
        resolved = resolved.replace('{course}', course)
        resolved = resolved.replace('{project}', project)
        resolved = resolved.replace('{event}', _stage_slug(event_name))
        resolved = resolved.replace('{stage}', _stage_slug(event_name))
        resolved = resolved.replace('{semester}', semester_key)

        if not resolved.lower().endswith('.pdf'):
            resolved += '.pdf'
        return resolved

    return f'{project}.pdf'


@read_memoize(copy=True)
def pit_archive_upload_queue(year_level, semester=None):
    if not year_level:
        return []

    semester = semester or get_active_semester()
    event_names = all_completed_pit_event_names(semester=semester, year_level=year_level)
    event_ids = all_completed_pit_event_ids(semester=semester, year_level=year_level)
    if not event_names and not event_ids:
        return []

    uploaded_event_keys = set(
        ArchiveEntry.objects.filter(
            entry_type=ArchiveEntry.TYPE_PIT,
            year_level=year_level,
            team_id__isnull=False,
            pit_event_config_id__isnull=False,
        ).values_list('team_id', 'pit_event_config_id')
    )
    legacy_uploaded_team_ids = set(
        ArchiveEntry.objects.filter(
            entry_type=ArchiveEntry.TYPE_PIT,
            year_level=year_level,
            team_id__isnull=False,
            pit_event_config_id__isnull=True,
        ).values_list('team_id', flat=True)
    )

    grades = (
        _complete_passing_grades(TeamGrade.SCOPE_PIT)
        .filter(
            team__year_level=year_level,
        )
        .filter(
            Q(pit_event_config_id__in=event_ids)
            | Q(pit_event_config__isnull=True, stage_label__in=event_names)
        )
        .select_related('team', 'team__semester', 'pit_event_config')
        .order_by('pit_event_config__event_name', 'stage_label', 'team__name')
    )

    queue = []
    seen_team_event = set()
    for grade in grades:
        team = grade.team
        event_name = grade.pit_event_config.event_name if grade.pit_event_config_id else grade.stage_label
        key = (team.id, grade.pit_event_config_id or event_name)
        uploaded = (
            (team.id, grade.pit_event_config_id) in uploaded_event_keys
            if grade.pit_event_config_id
            else team.id in legacy_uploaded_team_ids
        )
        if uploaded:
            continue
        if key in seen_team_event:
            continue
        seen_team_event.add(key)
        if team.semester:
            semester_label = team.semester.label
        else:
            semester_label = Semester.FIRST
        queue.append({
            'team_id': team.id,
            'team_name': team.name,
            'project_title': team.project_title or team.name,
            'pit_event_config_id': grade.pit_event_config_id,
            'event_name': event_name,
            'suggested_file_name': suggested_pit_file_name(team, year_level, semester_label, event_name=event_name),
            'archive_status': 'uploaded' if uploaded else 'pending',
        })
    return queue


def pit_upload_diagnostics(year_level, semester=None):
    semester = semester or get_active_semester()
    if not year_level or not semester:
        return {}

    all_completed = all_completed_pit_event_names(semester=semester, year_level=year_level)
    pit_grades = TeamGrade.objects.filter(
        semester=semester,
        scope=TeamGrade.SCOPE_PIT,
        team__year_level=year_level,
    )
    completed_for_year = sorted(
        {
            label
            for label in pit_grades.filter(
                status__in=pit_archive_queue_statuses(),
            ).filter(
                Q(pit_event_config_id__in=all_completed_pit_event_ids(semester=semester, year_level=year_level))
                | Q(pit_event_config__isnull=True, stage_label__in=all_completed)
            ).values_list('stage_label', flat=True)
            if label
        }
    )
    stage_labels = sorted(
        {
            label
            for label in pit_grades.values_list('stage_label', flat=True)
            if label
        }
    )
    ready_for_archive = len(pit_archive_upload_queue(year_level, semester=semester))
    unpublished_passed = pit_grades.filter(
        final_grade__gte=PASS_GRADE_THRESHOLD,
    ).exclude(
        status=TeamGrade.STATUS_PUBLISHED,
    ).count()

    return {
        'completed_events_for_year': completed_for_year,
        'completed_events_other_years': [
            name for name in all_completed if name not in completed_for_year
        ],
        'pit_stage_labels': stage_labels,
        'ready_for_archive_count': ready_for_archive,
        'unpublished_passed_count': unpublished_passed,
    }


def upload_window_payload(year_level, semester=None):
    open_window = pit_upload_window_open(year_level, semester=semester)
    completed = all_completed_pit_event_names(semester=semester)
    queue = pit_archive_upload_queue(year_level, semester=semester) if open_window else []
    diagnostics = {}
    if year_level and (not open_window or not queue):
        diagnostics = pit_upload_diagnostics(year_level, semester=semester)
    return {
        'open': open_window,
        'completed_events': completed,
        'queue': queue,
        'has_assigned_assistant': False,
        'diagnostics': diagnostics,
    }


@read_memoize(copy=True)
def all_completed_capstone_stage_labels(semester=None):
    semester = semester or get_active_semester()
    if not semester:
        return []
    return list(
        StageGradingConfig.objects.filter(
            semester=semester,
            is_officially_complete=True,
        ).values_list('defense_stage__label', flat=True)
    )


@read_memoize(copy=True)
def all_completed_capstone_stage_ids(semester=None):
    semester = semester or get_active_semester()
    if not semester:
        return []
    return list(
        StageGradingConfig.objects.filter(
            semester=semester,
            is_officially_complete=True,
        ).values_list('defense_stage_id', flat=True)
    )


def capstone_archive_queue_statuses():
    return pit_archive_queue_statuses()


def suggested_capstone_file_name(team, stage_label, semester_label='1st Semester'):
    project = _project_slug(team.project_title if team else 'ProjectTitle')
    semester_key = '1stSemester'
    for key, label in PIT_SEMESTER_LABELS.items():
        if label == semester_label:
            semester_key = key
            break
    return f'{project}.pdf'


def _stage_slug(stage_label):
    """Convert 'Concept Proposal' → 'ConceptProposal'."""
    return re.sub(r'[^A-Za-z0-9]', '', (stage_label or ''))


def _deliverable_slug(label):
    """Convert 'concept paper' → 'ConceptPaper'."""
    return re.sub(r'[^A-Za-z0-9]', '', (label or '').title())


def _semester_key_from_label(semester_label):
    """Convert '2nd Semester' → '2ndSemester'."""
    for key, label in PIT_SEMESTER_LABELS.items():
        if label == semester_label:
            return key
    return '1stSemester'


def _archive_file_name_with_extension(name, file_format, file_extension):
    formats = {
        'pdf': ('pdf',), 'archive': ('zip', 'rar', '7z', 'tar', 'gz'),
        'presentation': ('pptx', 'ppt', 'pdf'),
        'document': ('docx', 'doc', 'pdf', 'txt', 'rtf', 'odt'),
        'spreadsheet': ('xlsx', 'xls', 'csv'),
        'video': ('mp4', 'mov', 'avi', 'mkv', 'webm'),
        'image': ('png', 'jpg', 'jpeg', 'webp', 'gif', 'svg'),
        'audio': ('mp3', 'wav', 'aac', 'ogg', 'm4a', 'flac'),
    }
    allowed = formats.get((file_format or 'any').lower())
    known = set(VALID_ARCHIVE_EXTENSIONS).union(
        extension for extensions in formats.values() for extension in extensions
    )
    base, separator, suffix = name.rpartition('.')
    has_extension = bool(separator and suffix.lower() in known)
    explicit = (file_extension or '').strip().lower().lstrip('.')
    if explicit in known:
        extension = explicit
    elif has_extension and (allowed is None or suffix.lower() in allowed):
        return name
    else:
        extension = allowed[0] if allowed else 'pdf'
    return f"{base if has_extension else name}.{extension}"


def resolve_archive_file_template(
    template, team, stage_label, semester_label='1st Semester',
    deliverable_label='', file_extension='', file_format='any',
):
    """Resolve a vault filename template by substituting variables.

    Supported variables:
        {year}        - year prefix, e.g. '3rdYear'
        {course}      - course code, e.g. 'CAP301'
        {project}     - slugified project title
        {stage}       - slugified stage label, e.g. 'ConceptProposal'
        {deliverable} - slugified deliverable label, e.g. 'ConceptPaper'
        {semester}    - semester key, e.g. '2ndSemester'

    Returns the resolved filename.  Falls back to the default auto-generated
    name when *template* is empty. The uploaded extension takes precedence;
    otherwise preserve a compatible template suffix or use the required format.
    """
    template = (template or '').strip()
    is_pit = team.is_pit if team else False

    if not template:
        if is_pit:
            base_name = suggested_pit_file_name(team, team.year_level, semester_label, stage_label)
        else:
            base_name = suggested_capstone_file_name(team, stage_label, semester_label)
        if deliverable_label and not any(k in deliverable_label.lower() for k in ('concept paper', 'manuscript', 'final paper', 'camera-ready')):
            import os
            base, ext = os.path.splitext(base_name)
            slug = _deliverable_slug(deliverable_label)
            if slug:
                base_name = f"{base}_{slug}{ext or '.pdf'}"
        return _archive_file_name_with_extension(base_name, file_format, file_extension)

    project = _project_slug(team.project_title if team else 'ProjectTitle')
    semester_key = _semester_key_from_label(semester_label)

    if is_pit:
        prefix = PIT_PREFIX_BY_YEAR.get(team.year_level if team else '', '3rdYear')
        course = _default_course_for_year(team.year_level if team else '')
    else:
        from student_teams.team_levels import level_year
        year_level = (team.year_level if team else '') or level_year(team.level if team else '') or '3rd Year'
        prefix = CAPSTONE_PREFIX_BY_YEAR.get(year_level, '3rdYear')
        course = _default_capstone_course_for_year(year_level)

    resolved = template.replace('{year}', prefix)
    resolved = resolved.replace('{course}', course)
    resolved = resolved.replace('{project}', project)
    resolved = resolved.replace('{stage}', _stage_slug(stage_label))
    resolved = resolved.replace('{event}', _stage_slug(stage_label))
    resolved = resolved.replace('{deliverable}', _deliverable_slug(deliverable_label))
    resolved = resolved.replace('{semester}', semester_key)

    return _archive_file_name_with_extension(resolved, file_format, file_extension)


@read_memoize(copy=True)
def capstone_archive_upload_queue(semester=None):
    semester = semester or get_active_semester()
    stage_labels = all_completed_capstone_stage_labels(semester=semester)
    stage_ids = all_completed_capstone_stage_ids(semester=semester)
    if not stage_labels and not stage_ids:
        return []

    uploaded_keys = {
        (team_id, defense_stage_id or stage_label)
        for team_id, defense_stage_id, stage_label in (
            ArchiveEntry.objects.filter(
                entry_type=ArchiveEntry.TYPE_CAPSTONE,
                team_id__isnull=False,
                project_version=F('team__project_version'),
            ).values_list('team_id', 'defense_stage_id', 'stage_label')
        )
    }
    uploaded_legacy_keys = set(
        ArchiveEntry.objects.filter(
            entry_type=ArchiveEntry.TYPE_CAPSTONE,
            team_id__isnull=False,
            project_version=F('team__project_version'),
        ).values_list('team_id', 'stage_label')
    )
    
    from repository.deliverables.models import DeliverableSubmission
    for t_id, s_label, f_name in DeliverableSubmission.objects.filter(
        deliverable_type=DeliverableSubmission.TYPE_POST,
        team_id__isnull=False,
    ).values_list('team_id', 'stage_label', 'file_name'):
        if CAPSTONE_FILENAME_RE.fullmatch((f_name or '').strip()):
            uploaded_legacy_keys.add((t_id, s_label))

    grades = (
        _complete_passing_grades(TeamGrade.SCOPE_CAPSTONE)
        .filter(
            Q(defense_stage_id__in=stage_ids)
            | Q(defense_stage__isnull=True, stage_label__in=stage_labels)
        )
        .select_related('team', 'team__semester', 'defense_stage')
        .order_by('defense_stage__display_order', 'stage_label', 'team__name')
    )
    if semester:
        grades = grades.filter(semester=semester)

    queue = []
    seen = set()
    for grade in grades:
        team = grade.team
        stage_label = grade.defense_stage.label if grade.defense_stage_id else grade.stage_label
        key = (team.id, grade.defense_stage_id or stage_label)
        legacy_key = (team.id, stage_label)
        if key in uploaded_keys or legacy_key in uploaded_legacy_keys or key in seen:
            continue
        seen.add(key)
        semester_label = team.semester.label if team.semester_id else Semester.FIRST
        queue.append({
            'team_id': team.id,
            'team_name': team.name,
            'project_title': team.project_title or team.name,
            'defense_stage_id': grade.defense_stage_id,
            'stage_label': stage_label,
            'suggested_file_name': suggested_capstone_file_name(
                team,
                stage_label,
                semester_label,
            ),
            'archive_status': 'pending',
        })
    return queue


def capstone_upload_diagnostics(semester=None):
    semester = semester or get_active_semester()
    if not semester:
        return {}

    completed_stages = all_completed_capstone_stage_labels(semester=semester)
    capstone_grades = TeamGrade.objects.filter(
        semester=semester,
        scope=TeamGrade.SCOPE_CAPSTONE,
    )
    ready_for_archive = len(capstone_archive_upload_queue(semester=semester))
    unpublished_passed = capstone_grades.filter(
        Q(verdict=TeamGrade.VERDICT_APPROVED) | Q(
            verdict=TeamGrade.VERDICT_APPROVED_WITH_REVISIONS, revisions_cleared_at__isnull=False),
        final_grade__isnull=False,
    ).exclude(
        status=TeamGrade.STATUS_PUBLISHED,
    ).count()

    return {
        'completed_stages': completed_stages,
        'capstone_stage_labels': sorted(
            {
                label
                for label in capstone_grades.values_list('stage_label', flat=True)
                if label
            }
        ),
        'ready_for_archive_count': ready_for_archive,
        'unpublished_passed_count': unpublished_passed,
    }


def capstone_upload_window_open(semester=None):
    semester = semester or get_active_semester()
    queue = capstone_archive_upload_queue(semester=semester)
    if queue:
        return True
    stage_labels = all_completed_capstone_stage_labels(semester=semester)
    stage_ids = all_completed_capstone_stage_ids(semester=semester)
    if not stage_labels and not stage_ids:
        return False
    return _complete_passing_grades(TeamGrade.SCOPE_CAPSTONE).filter(
        semester=semester,
    ).filter(
        Q(defense_stage_id__in=stage_ids)
        | Q(defense_stage__isnull=True, stage_label__in=stage_labels)
    ).exists()


def capstone_upload_window_payload(semester=None):
    semester = semester or get_active_semester()
    open_window = capstone_upload_window_open(semester=semester)
    completed = all_completed_capstone_stage_labels(semester=semester)
    queue = capstone_archive_upload_queue(semester=semester) if open_window else []
    diagnostics = {}
    if not open_window or not queue:
        diagnostics = capstone_upload_diagnostics(semester=semester)
    return {
        'open': open_window,
        'completed_stages': completed,
        'queue': queue,
        'diagnostics': diagnostics,
    }


def validate_capstone_file_name(file_name):
    clean_name = (file_name or '').strip()
    match = CAPSTONE_FILENAME_RE.fullmatch(clean_name)
    if match:
        prefix = _canonical_year_prefix(match.group('prefix'))
        semester = _canonical_semester_key(match.group('semester'))
        return {
            'prefix': prefix,
            'year_level': PIT_YEAR_PREFIX_LABELS.get(prefix, CAPSTONE_YEAR_LEVEL),
            'course_code': match.group('course').upper(),
            'project_slug': match.group('project'),
            'semester_label': PIT_SEMESTER_LABELS[semester],
            'extension': match.group('ext').lower(),
        }
    
    # Fallback to project-name-only format with any valid deliverable extension
    dot_idx = clean_name.rfind('.')
    if dot_idx != -1:
        ext = clean_name[dot_idx + 1:].lower()
        if ext in VALID_ARCHIVE_EXTENSIONS:
            project_slug = clean_name[:dot_idx]
            if project_slug and re.match(r'^[A-Za-z0-9_-]+$', project_slug):
                active_sem = get_active_semester()
                semester_label = active_sem.label if active_sem else '1st Semester'
                return {
                    'prefix': CAPSTONE_YEAR_PREFIX,
                    'year_level': CAPSTONE_YEAR_LEVEL,
                    'course_code': CAPSTONE_DEFAULT_COURSE,
                    'project_slug': project_slug,
                    'semester_label': semester_label,
                    'extension': ext,
                }
            
    raise ValidationError(
        'Use format: ProjectTitle.pdf (or .mp4, .png, etc.), 3rdYear.CAP301.ProjectTitle.1stSemester.pdf, etc.'
    )


def repository_scope(user):
    if is_admin(user):
        return {
            'scope': 'admin',
            'label': 'Admin repository audit',
            'pit_year_level': '',
            'can_upload_pit': False,
            'can_upload_capstone': False,
            'can_override': True,
            'can_export': True,
            'has_assigned_assistant': False,
        }
    if getattr(user, 'role', None) == 'faculty' and getattr(user, 'is_pit_lead', False):
        pit_year = user.pit_lead_year or ''
        if not pit_year:
            raise PermissionDenied('A PIT year assignment is required to browse the project archive.')
        return {
            'scope': 'pit_lead',
            'label': 'PIT lead repository audit',
            'pit_year_level': pit_year,
            'can_upload_pit': False,
            'can_upload_capstone': False,
            'can_override': True,
            'can_export': True,
            'has_assigned_assistant': False,
        }
    raise PermissionDenied('Repository audit is available to admins and PIT leads.')


def active_academic_year_label():
    semester = Semester.objects.select_related('school_year').filter(is_active=True).first()
    if semester:
        return semester.school_year.label
    now = datetime.now()
    return f'{now.year}-{now.year + 1}'


def normalize(value):
    return re.sub(r'[^a-z0-9]', '', (value or '').lower())


def _canonical_year_prefix(raw_prefix):
    for key in PIT_YEAR_PREFIX_LABELS:
        if key.lower() == (raw_prefix or '').lower():
            return key
    raise ValidationError(
        'Use format: 3rdYear.PIT301.ProjectTitle.1stSemester.pdf'
    )


def _canonical_semester_key(raw_semester):
    for key in PIT_SEMESTER_LABELS:
        if key.lower() == (raw_semester or '').lower():
            return key
    raise ValidationError(
        'Use format: 3rdYear.PIT301.ProjectTitle.1stSemester.pdf'
    )


def validate_pit_file_name(file_name):
    clean_name = (file_name or '').strip()
    match = PIT_FILENAME_RE.fullmatch(clean_name)
    if match:
        prefix = _canonical_year_prefix(match.group('prefix'))
        semester = _canonical_semester_key(match.group('semester'))
        return {
            'prefix': prefix,
            'year_level': PIT_YEAR_PREFIX_LABELS[prefix],
            'course_code': match.group('course').upper(),
            'project_slug': match.group('project'),
            'semester_label': PIT_SEMESTER_LABELS[semester],
        }
    
    # Fallback to project-name-only format
    if clean_name.lower().endswith('.pdf'):
        project_slug = clean_name[:-4]
        if project_slug and re.match(r'^[A-Za-z0-9_-]+$', project_slug):
            active_sem = get_active_semester()
            semester_label = active_sem.label if active_sem else '1st Semester'
            return {
                'prefix': '3rdYear',
                'year_level': '3rd Year',
                'course_code': 'PIT301',
                'project_slug': project_slug,
                'semester_label': semester_label,
            }
            
    raise ValidationError(
        'Use format: ProjectTitle.pdf or 3rdYear.PIT301.ProjectTitle.1stSemester.pdf'
    )


def pit_queryset_for_scope(scope):
    queryset = ArchiveEntry.objects.select_related('team', 'uploaded_by').filter(
        entry_type=ArchiveEntry.TYPE_PIT,
    )
    if scope['scope'] == 'pit_lead' and scope.get('pit_year_level'):
        queryset = queryset.filter(year_level=scope['pit_year_level'])
    return queryset


def capstone_archive_queryset_for_scope(scope):
    if scope['scope'] != 'admin':
        return ArchiveEntry.objects.none()
    return (
        ArchiveEntry.objects.select_related('team', 'uploaded_by')
        .filter(entry_type=ArchiveEntry.TYPE_CAPSTONE)
    )


def capstone_deliverable_queryset_for_scope(scope):
    if scope['scope'] != 'admin':
        return DeliverableSubmission.objects.none()
    return (
        DeliverableSubmission.objects.select_related(
            'team',
            'team__semester',
            'team__semester__school_year',
            'archive_semester',
            'archive_semester__school_year',
            'pit_event_config',
            'uploaded_by',
        )
        .prefetch_related('files')
        .filter(
            Q(archive_team_level__icontains='Capstone')
            | Q(archive_team_level='', team__level__icontains='Capstone')
        )
        .order_by('-uploaded_at', 'file_name')
    )


def pit_deliverable_queryset_for_scope(scope):
    if scope['scope'] not in ('admin', 'pit_lead'):
        return DeliverableSubmission.objects.none()
    queryset = (
        DeliverableSubmission.objects.select_related(
            'team',
            'team__semester',
            'team__semester__school_year',
            'archive_semester',
            'archive_semester__school_year',
            'pit_event_config',
            'uploaded_by',
        )
        .prefetch_related('files')
        .filter(
            Q(archive_team_level__icontains='PIT')
            | Q(archive_team_level='', team__level__icontains='PIT')
        )
        .order_by('-uploaded_at', 'file_name')
    )
    if scope['scope'] == 'pit_lead' and scope.get('pit_year_level'):
        queryset = queryset.filter(
            Q(archive_year_level=scope['pit_year_level'])
            | Q(archive_year_level='', team__year_level=scope['pit_year_level'])
        )
    return queryset


def _query_flag(value):
    return str(value or '').strip().lower() in ('1', 'true', 'yes')


def scoped_entries(user, request=None, *, include_ml=False, include_audit_trail=False):
    scope = repository_scope(user)
    payload_kwargs = {
        'request': request,
        'include_ml': include_ml,
        'include_audit_trail': include_audit_trail,
    }
    pit_submissions = list(pit_deliverable_queryset_for_scope(scope))
    capstone_submissions = list(capstone_deliverable_queryset_for_scope(scope))

    submission_keys = set()
    for s in pit_submissions + capstone_submissions:
        if s.team_id and s.stage_label and s.deliverable_type == DeliverableSubmission.TYPE_POST:
            submission_keys.add((s.team_id, s.stage_label))

    pit_legacy = []
    for entry in pit_queryset_for_scope(scope):
        if entry.team_id and entry.stage_label and (entry.team_id, entry.stage_label) in submission_keys:
            continue
        pit_legacy.append(entry)

    capstone_legacy = []
    for entry in capstone_archive_queryset_for_scope(scope):
        if entry.team_id and entry.stage_label and (entry.team_id, entry.stage_label) in submission_keys:
            continue
        capstone_legacy.append(entry)

    entries = [
        pit_entry_payload(entry, **payload_kwargs)
        for entry in pit_legacy
    ]
    entries.extend(
        capstone_archive_entry_payload(entry, **payload_kwargs)
        for entry in capstone_legacy
    )
    for submission in capstone_submissions:
        entries.extend(capstone_entry_payload(submission, **payload_kwargs))
    for submission in pit_submissions:
        entries.extend(capstone_entry_payload(submission, **payload_kwargs))
    from .shared_concepts import shared_project_entries, attach_shared_team_context
    entries.extend(shared_project_entries(scope, request=request))
    if scope['scope'] == 'admin':
        from defense.minutes.requirements import signed_minutes_archive_entries
        entries.extend(signed_minutes_archive_entries())
    attach_shared_team_context(entries)
    if scope['scope'] != 'admin':
        for entry in entries:
            if entry.get('deliverable_type') == DeliverableSubmission.TYPE_POST and entry.get('status') == 'Approved':
                entry['can_override'] = False
    return sorted(entries, key=lambda item: item.get('uploaded_at'), reverse=True), scope


def filter_entries(entries, query_params):
    filtered, _suggestions = filter_and_rank_entries(entries, query_params)
    return filtered


def counts_payload(entries, filtered_entries):
    actual_entries = [entry for entry in filtered_entries if not entry.get('is_missing')]
    return {
        'total': len(actual_entries),
        'filtered': len(actual_entries),
        'pit': sum(1 for entry in actual_entries if entry.get('submission_kind') == 'pit'),
        'capstone': sum(
            1
            for entry in actual_entries
            if entry.get('type') == ArchiveEntry.TYPE_CAPSTONE
            and entry.get('submission_kind') != 'pit'
        ),
        'approved': sum(
            1
            for entry in actual_entries
            if entry['status'] in [ArchiveEntry.STATUS_APPROVED, 'Post-Defense', 'Uploaded']
        ),
        'needs_revision': sum(
            1 for entry in actual_entries if entry['status'] == ArchiveEntry.STATUS_NEEDS_REVISION
        ),
        'pre_defense': sum(1 for entry in actual_entries if entry.get('submission_kind') == 'pre'),
        'archive_submissions': sum(
            1 for entry in actual_entries if entry.get('submission_kind') == 'post'
        ),
        'missing_required': sum(1 for entry in filtered_entries if entry.get('is_missing')),
        'uploaded': sum(
            1
            for entry in actual_entries
            if entry.get('has_file') and not entry.get('is_missing')
        ),
    }


def _parse_pagination(request):
    try:
        limit = int(request.query_params.get('limit', DEFAULT_AUDIT_PAGE_LIMIT))
    except (TypeError, ValueError):
        limit = DEFAULT_AUDIT_PAGE_LIMIT
    try:
        offset = int(request.query_params.get('offset', 0))
    except (TypeError, ValueError):
        offset = 0
    limit = max(1, min(limit, MAX_AUDIT_PAGE_LIMIT))
    offset = max(0, offset)
    return limit, offset


def repository_audit_payload(request):
    include_ml = _query_flag(request.query_params.get('include_ml'))
    include_audit_trail = _query_flag(request.query_params.get('include_audit_trail'))
    entries, scope = scoped_entries(
        request.user,
        request=request,
        include_ml=True,
        include_audit_trail=include_audit_trail,
    )
    query_params = request.query_params.copy()
    if scope.get('scope') != 'admin':
        query_params['type'] = ArchiveEntry.TYPE_PIT
    deliverable_id = (query_params.get('deliverable_id') or '').strip()
    stage_filter = (query_params.get('stage') or '').strip()
    view_mode = (query_params.get('view') or '').strip()
    team_id = (query_params.get('team_id') or '').strip()

    if (deliverable_id or query_params.get('group_by') == 'deliverable') and scope.get('scope') in ('admin', 'pit_lead'):
        entries = augment_deliverable_missing_rows(
            entries, deliverable_id, stage_filter, scope=scope,
        )

    filtered, suggestions = filter_and_rank_entries(entries, query_params)
    for entry in filtered:
        if entry['type'] == ArchiveEntry.TYPE_PIT:
            entry['can_override'] = scope['can_override'] and not (
                scope['scope'] != 'admin'
                and entry.get('deliverable_type') == DeliverableSubmission.TYPE_POST
                and entry.get('status') == 'Approved'
            )
        apply_list_entry_options(
            entry,
            include_ml=include_ml,
            include_audit_trail=include_audit_trail,
        )

    track = track_from_entry_type(query_params.get('type', ''))
    grouped_by_stage = []
    deliverable_summary = {}
    team_view_error = ''
    if view_mode == 'team' and team_id:
        try:
            team = (
                StudentTeam.objects.select_related(
                    'semester',
                    'semester__school_year',
                )
                .prefetch_related('deliverable_submissions')
                .get(pk=int(team_id))
            )
            team_view_error = resolve_team_view_error(team, track)
            if not team_view_error and team.is_capstone and track in ('capstone', 'all', ''):
                grouped_by_stage = grouped_by_stage_for_team(
                    team,
                    filtered,
                    stage_filter=stage_filter,
                    request=request,
                    include_ml=include_ml,
                    include_audit_trail=include_audit_trail,
                )
        except (StudentTeam.DoesNotExist, ValueError):
            team_view_error = 'Team not found.'
    if deliverable_id:
        deliverable_summary = deliverable_summary_payload(
            deliverable_id,
            filtered,
            stage_filter=stage_filter,
        )

    folder_key = query_params.get('folder_key') or ''
    if (not folder_key and query_params.get('open_current_semester') == '1'
            and not query_params.get('academic_year') and not query_params.get('semester')):
        active_semester = get_active_semester()
        if active_semester:
            folder_key = academic_term_folder_key(
                active_semester.school_year.label, active_semester.label,
            )
    folder_browser = archive_folder_payload(
        filtered,
        group_by=query_params.get('group_by') or 'team',
        folder_key=folder_key,
    )

    limit, offset = _parse_pagination(request)
    visible_entries = folder_browser['entries'] if folder_browser['is_leaf'] else filtered
    total_filtered = len(visible_entries)
    page_entries = visible_entries[offset:offset + limit]

    year_for_window = scope.get('pit_year_level') or ''
    upload_window = upload_window_payload(year_for_window) if year_for_window else {
        'open': False,
        'completed_events': [],
        'queue': [],
        'has_assigned_assistant': scope.get('has_assigned_assistant', False),
    }
    return {
        'entries': page_entries,
        'suggestions': suggestions,
        'counts': counts_payload(entries, filtered),
        'pagination': {
            'total': total_filtered,
            'limit': limit,
            'offset': offset,
            'has_more': offset + limit < total_filtered,
        },
        'options': options_payload(filtered, track=track),
        'scope': scope,
        'upload_window': upload_window,
        'capstone_upload_window': capstone_upload_window_payload(),
        'grouped_by_stage': grouped_by_stage,
        'folder_browser': {key: value for key, value in folder_browser.items() if key != 'entries'},
        'deliverable_summary': deliverable_summary,
        'team_view_error': team_view_error,
        'filters': {
            'search': query_params.get('search', ''),
            'type': query_params.get('type', ''),
            'year_level': query_params.get('year_level', ''),
            'academic_year': query_params.get('academic_year', ''),
            'status': query_params.get('status', ''),
            'semester': query_params.get('semester', ''),
            'team_id': team_id,
            'stage': stage_filter,
            'deliverable_id': deliverable_id,
            'submission_kind': query_params.get('submission_kind', ''),
            'view': view_mode,
            'group_by': folder_browser['group_by'],
            'folder_key': folder_browser['folder_key'],
        },
    }


def resolve_pit_entry(user, entry_id):
    scope = repository_scope(user)
    if not scope['can_override']:
        raise PermissionDenied('You do not have permission to modify this PIT entry.')
    source_id = str(entry_id).replace('pit-', '')
    if not source_id.isdigit():
        raise ValidationError('Invalid PIT entry id.')
    entry = pit_queryset_for_scope(scope).filter(pk=int(source_id)).first()
    if entry is None:
        raise PermissionDenied('PIT entry is outside your repository audit scope.')
    return entry, scope


def _pit_archive_grade_for_team(team, *, semester=None, pit_event_config_id=None):
    semester = semester or get_active_semester()
    event_names = all_completed_pit_event_names(semester=semester)
    event_ids = all_completed_pit_event_ids(semester=semester)
    grades = _complete_passing_grades(TeamGrade.SCOPE_PIT).filter(
        team=team,
    )
    if semester:
        grades = grades.filter(semester=semester)
    if pit_event_config_id:
        grades = grades.filter(pit_event_config_id=pit_event_config_id)
    else:
        grades = grades.filter(
            Q(pit_event_config_id__in=event_ids)
            | Q(pit_event_config__isnull=True, stage_label__in=event_names)
        )
    return grades.order_by('pit_event_config__event_name', 'stage_label', '-updated_at').first()


def eligible_pit_team_ids(year_level, semester=None):
    return {
        item['team_id']
        for item in pit_archive_upload_queue(year_level, semester=semester)
    }


def eligible_pit_teams(year_level, semester=None):
    team_ids = eligible_pit_team_ids(year_level, semester=semester)
    if not team_ids:
        return StudentTeam.objects.none()
    return StudentTeam.objects.filter(pk__in=team_ids).select_related(
        'semester',
        'semester__school_year',
    )


def match_pit_team_by_suggested_filename(file_name, year_level, semester=None):
    queue = pit_archive_upload_queue(year_level, semester=semester)
    file_name_clean = file_name.strip().lower()
    for item in queue:
        if item['suggested_file_name'].strip().lower() == file_name_clean:
            try:
                team = StudentTeam.objects.select_related('semester').get(pk=item['team_id'])
                return team, item
            except StudentTeam.DoesNotExist:
                pass
    return None, None


def match_pit_team(file_name, year_level, semester=None):
    metadata = validate_pit_file_name(file_name)
    file_key = normalize(file_name)
    for team in eligible_pit_teams(year_level, semester=semester):
        project_key = normalize(team.project_title or team.name)
        team_key = normalize(team.name).replace('team', '')
        if project_key and project_key[:10] in file_key:
            return team
        if team_key and team_key in file_key:
            return team
    return None


def _no_eligible_teams_skip_reason(file_name, active_semester, selected_year=None):
    year_level = selected_year or ''
    event_names = all_completed_pit_event_names(semester=active_semester)
    event_hint = ', '.join(event_names) if event_names else 'none'
    diagnostics = pit_upload_diagnostics(year_level, active_semester) if year_level else {}
    other_events = diagnostics.get('completed_events_other_years') or []
    stage_labels = diagnostics.get('pit_stage_labels') or []
    unpublished_passed = diagnostics.get('unpublished_passed_count', 0)

    ready_count = diagnostics.get('ready_for_archive_count', 0)
    parts = [
        'No passed teams are ready to archive for your year level.',
        f'Officially complete events this semester: {event_hint}.',
    ]
    if stage_labels:
        parts.append(f'Team grade event names in use: {", ".join(stage_labels)}.')
    if ready_count:
        parts.append(f'{ready_count} team(s) are ready for archive but did not match this upload.')
    if unpublished_passed:
        parts.append(
            f'{unpublished_passed} team(s) have passing scores but are not ready for archive yet. '
            'Mark the matching PIT event officially complete in Grade Center.'
        )
    else:
        parts.append(
            'Ensure TeamGrade stage_label matches the completed event name exactly.'
        )
    return {'file_name': file_name, 'reason': ' '.join(parts)}


def _pit_team_match_skip_reason(file_name, selected_year, active_semester):
    queue = pit_archive_upload_queue(selected_year, semester=active_semester)
    pending = [item for item in queue if item['archive_status'] == 'pending']
    if pending:
        example = pending[0]['suggested_file_name']
        return {
            'file_name': file_name,
            'reason': (
                f'No eligible team matched "{file_name}". '
                f'Rename the PDF to the exact queue filename, e.g. {example}.'
            ),
        }
    return {
        'file_name': file_name,
        'reason': (
            'No eligible team matched this filename. '
            'Use format: 3rdYear.PIT301.ProjectTitle.1stSemester.pdf with the project slug from the team title.'
        ),
    }


ARCHIVE_UPLOAD_EXTENSIONS = frozenset(('pdf png jpg jpeg webp gif mp4 mov avi mkv zip rar 7z doc docx ppt pptx '
                                       'xls xlsx csv').split())
ARCHIVE_UPLOAD_MAX_BYTES = 200 * MB


def _save_pit_archive_entry(user, *, file_name, file_obj, selected_year, academic_year, active_semester, eligible_ids):
    if not eligible_ids:
        return None, _no_eligible_teams_skip_reason(
            file_name,
            active_semester,
            selected_year=selected_year,
        )

    team, queue_item = match_pit_team_by_suggested_filename(file_name, selected_year, semester=active_semester)
    if team is not None:
        prefix = PIT_PREFIX_BY_YEAR.get(selected_year, '3rdYear')
        course = _default_course_for_year(selected_year)
        project = _project_slug(team.project_title)
        semester_label = team.semester.label if team.semester else '1st Semester'
        metadata = {
            'prefix': prefix,
            'year_level': selected_year,
            'course_code': course,
            'project_slug': project,
            'semester_label': semester_label,
        }
    else:
        try:
            metadata = validate_pit_file_name(file_name)
            if metadata['year_level'] != selected_year:
                raise ValidationError(f'{file_name} does not match {selected_year}.')
        except ValidationError as exc:
            return None, {'file_name': file_name, 'reason': '; '.join(exc.messages)}

        team = match_pit_team(file_name, selected_year, semester=active_semester)

    if team is None or team.id not in eligible_ids:
        return None, _pit_team_match_skip_reason(file_name, selected_year, active_semester)
    archive_grade = _pit_archive_grade_for_team(team, semester=active_semester)

    entry, made = ArchiveEntry.objects.update_or_create(
        entry_type=ArchiveEntry.TYPE_PIT,
        file_name=file_name,
        academic_year=academic_year,
        defaults={
            'team': team,
            'team_name': team.name if team else 'Unmatched',
            'year_level': selected_year,
            'course_code': metadata['course_code'],
            'semester_label': metadata['semester_label'],
            'stage_label': metadata['course_code'],
            'pit_event_config_id': archive_grade.pit_event_config_id if archive_grade else None,
            'status': ArchiveEntry.STATUS_APPROVED,
            'uploaded_by': user,
            'metadata': {
                'project_slug': metadata['project_slug'],
                'matched': bool(team),
                'project_title': team.project_title if team else metadata['project_slug'],
            },
        },
    )
    if file_obj is not None:
        delete_repository_file_on_commit(entry.file)
        entry.file.save(replacement_file_name(file_name), file_obj, save=False)
        entry.file_size = str(getattr(file_obj, 'size', '') or entry.file_size or '')
        entry.save()
        message = 'PIT file uploaded with document'
    else:
        message = 'PIT file uploaded' if made else 'PIT file metadata refreshed'

    log_action(
        ArchiveEntry.TYPE_PIT,
        entry.id,
        entry.file_name,
        RepositoryAuditLog.ACTION_UPLOAD,
        user,
        new_status=entry.status,
        message=message,
    )
    log_high_impact_action(
        category=SystemAuditLog.CATEGORY_REPOSITORY,
        action='repository.archive_upload',
        target=entry,
        target_type='ArchiveEntry',
        target_id=entry.pk,
        actor=user,
        old_values={'status': '' if made else entry.status},
        new_values={
            'entry_type': entry.entry_type,
            'file_name': entry.file_name,
            'status': entry.status,
            'team_id': entry.team_id,
            'track': entry.entry_type,
            'year_level': entry.year_level,
            'replaced_existing': not made,
        },
        reason=message,
    )
    return entry, None


@transaction.atomic
def upload_pit_files(user, file_names=None, uploaded_files=None, year_level=None, academic_year=None):
    scope = repository_scope(user)
    if not scope['can_upload_pit']:
        raise PermissionDenied('You do not have permission to upload PIT entries.')
    selected_year = year_level or scope['pit_year_level']
    if scope['scope'] == 'pit_lead':
        selected_year = scope['pit_year_level']
    if selected_year not in PIT_PREFIX_BY_YEAR:
        raise ValidationError('Select a PIT year level before uploading.')
    if not pit_upload_window_open(selected_year):
        raise ValidationError(
            'Repository uploads open after a PIT event is marked officially complete in Grade Center.'
        )

    academic_year = academic_year or active_academic_year_label()
    active_semester = get_active_semester()
    eligible_ids = eligible_pit_team_ids(selected_year, semester=active_semester)
    created = []
    skipped = []

    upload_items = []
    if uploaded_files:
        for uploaded in uploaded_files:
            validate_upload(uploaded, extensions=ARCHIVE_UPLOAD_EXTENSIONS, max_bytes=ARCHIVE_UPLOAD_MAX_BYTES,
                            label='archive file')
            upload_items.append((uploaded.name, uploaded))
    if file_names:
        for raw_name in file_names:
            name = (raw_name or '').strip()
            if name:
                upload_items.append((name, None))

    if not upload_items:
        raise ValidationError(
            {'files': 'Provide at least one PIT PDF file or filename.'}
        )

    for file_name, file_obj in upload_items:
        entry, skip = _save_pit_archive_entry(
            user,
            file_name=file_name,
            file_obj=file_obj,
            selected_year=selected_year,
            academic_year=academic_year,
            active_semester=active_semester,
            eligible_ids=eligible_ids,
        )
        if skip:
            skipped.append(skip)
            continue
        if entry:
            created.append(entry)

    return created, skipped


def eligible_capstone_queue_keys(semester=None):
    return {
        (item['team_id'], item.get('defense_stage_id') or item['stage_label'])
        for item in capstone_archive_upload_queue(semester=semester)
    }


def match_capstone_team(file_name, semester=None):
    file_key = normalize(file_name)
    validate_capstone_file_name(file_name)
    for item in capstone_archive_upload_queue(semester=semester):
        team = StudentTeam.objects.filter(pk=item['team_id']).first()
        if team is None:
            continue
        project_key = normalize(team.project_title or team.name)
        team_key = normalize(team.name).replace('team', '')
        if project_key and project_key[:10] in file_key:
            return team, item['stage_label'], item.get('defense_stage_id')
        if team_key and team_key in file_key:
            return team, item['stage_label'], item.get('defense_stage_id')
    return None, None, None


def _capstone_team_match_skip_reason(file_name, active_semester):
    queue = capstone_archive_upload_queue(semester=active_semester)
    pending = [item for item in queue if item['archive_status'] == 'pending']
    if pending:
        example = pending[0]['suggested_file_name']
        return {
            'file_name': file_name,
            'reason': (
                f'No eligible team matched "{file_name}". '
                f'Rename the PDF to the exact queue filename, e.g. {example}.'
            ),
        }
    return {
        'file_name': file_name,
        'reason': (
            'No eligible team matched this filename. '
            'Use format: 3rdYear.CAP301.ProjectTitle.1stSemester.pdf with the project slug from the team title.'
        ),
    }


def _no_eligible_capstone_skip_reason(file_name, active_semester):
    diagnostics = capstone_upload_diagnostics(semester=active_semester)
    completed = diagnostics.get('completed_stages') or []
    stage_hint = ', '.join(completed) if completed else 'none'
    ready_count = diagnostics.get('ready_for_archive_count', 0)
    unpublished = diagnostics.get('unpublished_passed_count', 0)
    parts = [
        'No passed Capstone teams are ready to archive.',
        f'Officially complete stages this semester: {stage_hint}.',
    ]
    if ready_count:
        parts.append(f'{ready_count} team(s) are ready for archive but did not match this upload.')
    if unpublished:
        parts.append(
            f'{unpublished} team(s) have passing scores but are not ready for archive yet. '
            'Mark the Capstone stage officially complete in Grade Center.'
        )
    else:
        parts.append('Ensure TeamGrade stage_label matches the completed defense stage exactly.')
    return {'file_name': file_name, 'reason': ' '.join(parts)}


def _save_capstone_archive_entry(
    user,
    *,
    file_name,
    file_obj,
    academic_year,
    active_semester,
    eligible_keys,
):
    if not eligible_keys:
        return None, _no_eligible_capstone_skip_reason(file_name, active_semester)

    try:
        metadata = validate_capstone_file_name(file_name)
    except ValidationError as exc:
        return None, {'file_name': file_name, 'reason': '; '.join(exc.messages)}

    team, stage_label, defense_stage_id = match_capstone_team(file_name, semester=active_semester)
    eligible_key = (team.id, defense_stage_id or stage_label) if team else None
    if team is None or eligible_key not in eligible_keys:
        return None, _capstone_team_match_skip_reason(file_name, active_semester)

    entry, made = ArchiveEntry.objects.update_or_create(
        entry_type=ArchiveEntry.TYPE_CAPSTONE,
        file_name=file_name,
        academic_year=academic_year,
        project_version=team.project_version,
        defaults={
            'team': team,
            'team_name': team.name if team else 'Unmatched',
            'year_level': metadata['year_level'],
            'course_code': metadata['course_code'],
            'semester_label': metadata['semester_label'],
            'stage_label': stage_label,
            'defense_stage_id': defense_stage_id,
            'status': ArchiveEntry.STATUS_APPROVED,
            'uploaded_by': user,
            'metadata': {
                'project_slug': metadata['project_slug'],
                'matched': bool(team),
                'project_title': team.project_title if team else metadata['project_slug'],
            },
        },
    )
    if file_obj is not None:
        delete_repository_file_on_commit(entry.file)
        entry.file.save(replacement_file_name(file_name), file_obj, save=False)
        entry.file_size = str(getattr(file_obj, 'size', '') or entry.file_size or '')
        entry.save()
        message = 'Capstone file uploaded with document'
    else:
        message = 'Capstone file uploaded' if made else 'Capstone file metadata refreshed'

    log_action(
        ArchiveEntry.TYPE_CAPSTONE,
        entry.id,
        entry.file_name,
        RepositoryAuditLog.ACTION_UPLOAD,
        user,
        new_status=entry.status,
        message=message,
    )
    log_high_impact_action(
        category=SystemAuditLog.CATEGORY_REPOSITORY,
        action='repository.archive_upload',
        target=entry,
        target_type='ArchiveEntry',
        target_id=entry.pk,
        actor=user,
        old_values={'status': '' if made else entry.status},
        new_values={
            'entry_type': entry.entry_type,
            'file_name': entry.file_name,
            'status': entry.status,
            'team_id': entry.team_id,
            'track': entry.entry_type,
            'year_level': entry.year_level,
            'replaced_existing': not made,
        },
        reason=message,
    )
    return entry, None


@transaction.atomic
def upload_capstone_files(user, file_names=None, uploaded_files=None, academic_year=None):
    scope = repository_scope(user)
    if not scope.get('can_upload_capstone'):
        raise PermissionDenied('You do not have permission to upload Capstone archive PDFs.')
    if not capstone_upload_window_open():
        raise ValidationError(
            'Capstone repository uploads open after a defense stage is marked officially complete in Grade Center.'
        )

    academic_year = academic_year or active_academic_year_label()
    active_semester = get_active_semester()
    eligible_keys = eligible_capstone_queue_keys(semester=active_semester)
    created = []
    skipped = []

    upload_items = []
    if uploaded_files:
        for uploaded in uploaded_files:
            validate_upload(uploaded, extensions=ARCHIVE_UPLOAD_EXTENSIONS, max_bytes=ARCHIVE_UPLOAD_MAX_BYTES,
                            label='archive file')
            upload_items.append((uploaded.name, uploaded))
    if file_names:
        for raw_name in file_names:
            name = (raw_name or '').strip()
            if name:
                upload_items.append((name, None))

    if not upload_items:
        raise ValidationError(
            {'files': 'Provide at least one Capstone PDF file or filename.'}
        )

    for file_name, file_obj in upload_items:
        entry, skip = _save_capstone_archive_entry(
            user,
            file_name=file_name,
            file_obj=file_obj,
            academic_year=academic_year,
            active_semester=active_semester,
            eligible_keys=eligible_keys,
        )
        if skip:
            skipped.append(skip)
            continue
        if entry:
            created.append(entry)

    return created, skipped


@transaction.atomic
def request_archive_resubmission(user, entry_id, status=ArchiveEntry.STATUS_NEEDS_REVISION, feedback='', request=None):
    target_type, instance, scope = resolve_archive_target(user, entry_id)
    if not scope['can_override']:
        raise PermissionDenied('You do not have permission to request repository resubmissions.')
    
    requested_file_id = instance.pk if target_type == 'submission_file' else None
    if target_type == 'submission_file' and hasattr(instance, 'submission'):
        instance = instance.submission

    if isinstance(instance, DeliverableSubmission):
        instance.team = StudentTeam.objects.select_for_update().get(pk=instance.team_id)
    # Serialize a request with uploads so an in-flight replacement cannot consume a new unlock.
    instance = instance.__class__.objects.select_for_update().get(pk=instance.pk)
    if not isinstance(feedback, str):
        raise ValidationError({'feedback': 'A reason must be text.'})
    reason = feedback.strip()

    previous = getattr(instance, 'status', 'Approved')
    previous_feedback = getattr(instance, 'feedback', '') or (getattr(instance, 'metadata', {}) or {}).get('feedback', '')
    previous_replacement = getattr(instance, 'file_replacement_unlocked', False)
    previous_replacement_reason = getattr(instance, 'file_replacement_reason', '')
    previous_revision_review = getattr(instance, 'revision_review_unlocked', False)
    keep_approved = isinstance(instance, DeliverableSubmission) and status in {'Approved', 'accepted'}
    needs_revision = status in {'Needs Revision', 'rejected'}
    if isinstance(instance, DeliverableSubmission) and needs_revision and not reason:
        raise ValidationError({'feedback': 'Give a reason for requesting a file revision.'})
    if isinstance(instance, DeliverableSubmission) and instance.deliverable_type == DeliverableSubmission.TYPE_POST:
        if status in {'Approved', 'accepted'}:
            raise ValidationError('Post-defense files must be approved through deliverable review.')
        if previous == DeliverableSubmission.STATUS_ACCEPTED:
            if not is_admin(user):
                raise PermissionDenied('Only an Admin can reopen an archived post-defense file.')
            if status not in {'Needs Revision', 'rejected'}:
                raise ValidationError('Reopen an archived file with Needs Revision status.')
            if not (feedback or '').strip():
                raise ValidationError('Give a reason before reopening an archived file.')

    if keep_approved:
        if not isinstance(instance, DeliverableSubmission) or instance.deliverable_type != DeliverableSubmission.TYPE_PRE:
            raise ValidationError('Student file replacement is available only for pre-defense deliverable submissions.')
        if previous != DeliverableSubmission.STATUS_ACCEPTED:
            raise ValidationError('Only an already approved file can be unlocked while keeping its approval.')
        if not reason:
            raise ValidationError({'feedback': 'Give a reason for unlocking file replacement.'})

    # Format feedback with explicit author attribution to avoid misleading students/teams
    user_role = getattr(user, 'role', '') or 'admin'
    user_role_label = 'Admin' if user_role == 'admin' else ('Adviser' if user_role == 'faculty' else user_role.title())
    if user_role == 'faculty' and getattr(user, 'is_pit_lead', False) and getattr(getattr(instance, 'team', None), 'is_pit', False):
        user_role_label = 'PIT Lead'
    user_name = user.get_full_name() or user.username
    author_tag = f"{user_name} ({user_role_label})"

    formatted_feedback = (feedback or '').strip()
    if formatted_feedback and not (formatted_feedback.startswith("Remarks by ") or formatted_feedback.startswith("[")):
        formatted_feedback = f"Remarks by {author_tag}: {formatted_feedback}"

    if isinstance(instance, DeliverableSubmission):
        if status in {'Needs Revision', 'rejected'}:
            instance.status = DeliverableSubmission.STATUS_REJECTED
        elif status in {'Approved', 'accepted'}:
            instance.status = DeliverableSubmission.STATUS_ACCEPTED
        elif status in {'Pending Review', 'pending'}:
            instance.status = DeliverableSubmission.STATUS_PENDING
        else:
            instance.status = DeliverableSubmission.STATUS_REJECTED
            
        instance.file_replacement_unlocked = keep_approved
        instance.file_replacement_reason = reason if keep_approved else ''
        instance.revision_review_unlocked = needs_revision and instance.deliverable_type == DeliverableSubmission.TYPE_PRE
        if formatted_feedback and not keep_approved:
            instance.feedback = formatted_feedback

        if not keep_approved and hasattr(instance, 'reviewed_by'):
            instance.reviewed_by = user
            from django.utils import timezone
            instance.reviewed_at = timezone.now()
        
        update_fields = ['status', 'file_replacement_unlocked', 'file_replacement_reason', 'revision_review_unlocked']
        if hasattr(instance, 'feedback') and formatted_feedback and not keep_approved:
            update_fields.append('feedback')
        if not keep_approved and hasattr(instance, 'reviewed_by') and instance.reviewed_by:
            update_fields.extend(['reviewed_by', 'reviewed_at'])
        instance.save(update_fields=update_fields)
        from repository.deliverables.services import definition_for
        definition = definition_for(instance.team, instance.stage_label, instance.deliverable_id) or {}
        if definition.get('file_policy'):
            if keep_approved:
                raise ValidationError('For document groups, request corrections to the selected document so the replacement can be reviewed.')
            from repository.deliverables.documents import sync_submission
            from repository.deliverables.concepts import stage_for
            targets = instance.files.filter(is_current=True)
            if requested_file_id:
                targets = targets.filter(pk=requested_file_id)
            targets.update(status=instance.status, feedback=formatted_feedback, reviewed_by=user, reviewed_at=timezone.now())
            sync_submission(instance, definition,
                stage_for(instance.team, instance.stage_label))
            from repository.deliverables.concepts import invalidate_clearance
            invalidate_clearance(instance.team, instance.stage_label, instance.deliverable_id)

    else:
        instance.status = status
        if not instance.metadata:
            instance.metadata = {}
        if formatted_feedback:
            instance.metadata['feedback'] = formatted_feedback
            instance.metadata['feedback_by'] = user_name
            instance.metadata['feedback_role'] = user_role_label

        if hasattr(instance, 'updated_at'):
            instance.save(update_fields=['status', 'metadata', 'updated_at'])
        else:
            instance.save(update_fields=['status', 'metadata'])

    file_name_val = getattr(instance, 'file_name', '') or getattr(instance, 'label', '')
    team = getattr(instance, 'team', None)
    entry_type_val = ('pit' if team.is_pit else 'capstone') if isinstance(instance, DeliverableSubmission) else instance.entry_type
    context = {
        **audit_scope_metadata(scope=entry_type_val, team=team, year_level=getattr(instance, 'year_level', '')),
        'file_name': file_name_val,
        'stage_label': getattr(instance, 'stage_label', '') or getattr(getattr(instance, 'defense_stage', None), 'label', ''),
    }
    event_message = (
        f'File replacement unlocked by {author_tag}; approval retained. Reason: {reason}'
        if keep_approved else
        f'Resubmission requested by {author_tag} (status: {status}). Feedback: {formatted_feedback}'
    )

    log_action(
        entry_type_val,
        instance.id,
        file_name_val,
        RepositoryAuditLog.ACTION_OVERRIDE,
        user,
        previous_status=previous,
        new_status=status,
        message=event_message,
    )
    log_high_impact_action(
        category=SystemAuditLog.CATEGORY_REPOSITORY,
        action='repository.file_replacement_unlock' if keep_approved else 'repository.request_resubmission',
        target=instance,
        target_type=instance.__class__.__name__,
        target_id=instance.pk,
        actor=user,
        old_values={
            **context, 'status': previous, 'feedback': previous_feedback,
            'file_replacement_unlocked': previous_replacement,
            'file_replacement_reason': previous_replacement_reason,
            'revision_review_unlocked': previous_revision_review,
        },
        new_values={
            **context, 'status': instance.status,
            'feedback': getattr(instance, 'feedback', '') or (getattr(instance, 'metadata', {}) or {}).get('feedback', ''),
            'file_replacement_unlocked': getattr(instance, 'file_replacement_unlocked', False),
            'file_replacement_reason': getattr(instance, 'file_replacement_reason', ''),
            'revision_review_unlocked': getattr(instance, 'revision_review_unlocked', False),
        },
        reason=reason,
        request=request,
        strict=True,
    )
    return instance


@transaction.atomic
def cancel_archive_file_replacement(user, entry_id, reason='', request=None):
    target_type, instance, scope = resolve_archive_target(user, entry_id)
    if target_type == 'submission_file':
        instance = instance.submission
    if not isinstance(instance, DeliverableSubmission):
        raise ValidationError('Only a student deliverable replacement unlock can be canceled.')
    # Use the same lock order as replacement uploads and access changes.
    team = StudentTeam.objects.select_for_update().get(pk=instance.team_id)
    instance = DeliverableSubmission.objects.select_for_update().get(pk=instance.pk)
    if scope['scope'] == 'pit_lead':
        from student_teams.team_levels import normalize_year_level
        assigned_year = normalize_year_level(scope.get('pit_year_level') or '')
        if not assigned_year or not team.is_pit or normalize_year_level(team.year_level) != assigned_year:
            raise PermissionDenied('PIT Leads can manage replacement unlocks only in their assigned year.')
    if not isinstance(reason, str) or not reason.strip():
        raise ValidationError({'reason': 'Give a reason for canceling the replacement unlock.'})
    if instance.deliverable_type != DeliverableSubmission.TYPE_PRE or instance.status != DeliverableSubmission.STATUS_ACCEPTED:
        raise ValidationError('Only an approved pre-defense file can have its replacement unlock canceled.')
    if not instance.file_replacement_unlocked:
        raise ValidationError('There is no active replacement unlock. The file may already have been replaced or locked.')
    reason = reason.strip()
    previous_reason = instance.file_replacement_reason
    instance.file_replacement_unlocked = False
    instance.file_replacement_reason = ''
    instance.save(update_fields=['file_replacement_unlocked', 'file_replacement_reason'])
    track = 'pit' if team.is_pit else 'capstone'
    context = {
        **audit_scope_metadata(scope=track, team=team),
        'stage_label': instance.stage_label, 'deliverable_id': instance.deliverable_id,
        'file_name': instance.file_name, 'status': instance.status,
    }
    log_action(
        track, instance.pk, instance.file_name, RepositoryAuditLog.ACTION_OVERRIDE, user,
        previous_status='Approved', new_status='Approved',
        message=f'File replacement unlock canceled by {user.get_full_name() or user.username}; approval retained. Reason: {reason}',
    )
    log_high_impact_action(
        category=SystemAuditLog.CATEGORY_REPOSITORY, action='repository.file_replacement_cancel',
        target=instance, actor=user, request=request, reason=reason, strict=True,
        old_values={**context, 'file_replacement_unlocked': True, 'file_replacement_reason': previous_reason},
        new_values={**context, 'file_replacement_unlocked': False, 'file_replacement_reason': ''},
    )
    return instance


def override_pit_status(user, entry_id, status):
    return request_archive_resubmission(user, entry_id, status)


def resolve_archive_target(user, entry_id):
    scope = repository_scope(user)
    if not scope['can_override']:
        raise PermissionDenied('You do not have permission to replace repository files.')

    raw_id = str(entry_id).strip()
    target_type = None
    instance = None

    if raw_id.startswith('pit-deliverable-') or raw_id.startswith('capstone-'):
        clean = raw_id.replace('pit-deliverable-', '').replace('capstone-', '')
        parts = clean.split('-')
        submission_id = parts[0]
        file_id = parts[1] if len(parts) > 1 else None

        if not submission_id.isdigit():
            raise ValidationError('Invalid deliverable submission id.')

        submission = DeliverableSubmission.objects.filter(pk=int(submission_id)).first()
        if not submission:
            raise ValidationError('Deliverable submission not found.')

        if file_id and file_id.isdigit():
            from repository.deliverables.models import DeliverableSubmissionFile
            sub_file = DeliverableSubmissionFile.objects.filter(pk=int(file_id), submission=submission).first()
            if sub_file:
                if not sub_file.is_current:
                    raise ValidationError('Historical file revisions are read-only.')
                target_type, instance = ('submission_file', sub_file)
            else:
                target_type, instance = ('submission', submission)
        else:
            target_type, instance = ('submission', submission)

    else:
        clean_id = raw_id.replace('pit-', '').replace('capstone-vault-', '')
        if not clean_id.isdigit():
            raise ValidationError('Invalid archive entry id.')

        entry = ArchiveEntry.objects.filter(pk=int(clean_id)).first()
        if not entry:
            raise ValidationError('Archive entry not found.')
        target_type, instance = ('archive_entry', entry)

    if scope['scope'] == 'pit_lead':
        pit_year = scope.get('pit_year_level') or ''
        if target_type in ('submission', 'submission_file'):
            sub = instance.submission if target_type == 'submission_file' else instance
            team = sub.team
            if not team or not team.is_pit:
                raise PermissionDenied('PIT leads cannot modify Capstone submissions.')
            if pit_year and team.year_level != pit_year:
                raise PermissionDenied(f'PIT lead is restricted to {pit_year} entries.')
        elif target_type == 'archive_entry':
            if instance.entry_type != ArchiveEntry.TYPE_PIT:
                raise PermissionDenied('PIT leads cannot modify Capstone archive entries.')
            if pit_year and instance.year_level != pit_year:
                raise PermissionDenied(f'PIT lead is restricted to {pit_year} entries.')

    return (target_type, instance, scope)


@transaction.atomic
def replace_archive_file(user, entry_id, file_obj):
    from django.utils import timezone
    from repository.archive.models import ArchiveEntry

    if not file_obj:
        raise ValidationError({'file': 'A replacement PDF file is required.'})
    validate_upload(file_obj, extensions={'pdf'}, max_bytes=ARCHIVE_UPLOAD_MAX_BYTES, label='replacement PDF')

    target_type, instance, scope = resolve_archive_target(user, entry_id)
    submission = instance.submission if target_type == 'submission_file' else instance
    if isinstance(submission, DeliverableSubmission):
        from repository.deliverables.services import definition_for
        policy = (definition_for(submission.team, submission.stage_label, submission.deliverable_id) or {}).get('file_policy') or {}
        if policy.get('mode') in ('named', 'multiple', 'concepts'):
            raise ValidationError('Request corrections for the selected document and review its replacement through the deliverable workspace.')
    if isinstance(submission, DeliverableSubmission) and submission.deliverable_type == DeliverableSubmission.TYPE_POST:
        raise ValidationError(
            'Reopen this post-defense file for student revision and review instead of replacing it directly.'
        )
    previous_filename = getattr(instance, 'file_name', '') or ''

    file_name = getattr(file_obj, 'name', 'replacement.pdf')
    file_size_val = getattr(file_obj, 'size', None)
    file_size_str = f"{file_size_val} bytes" if file_size_val is not None else ''

    if target_type == 'archive_entry':
        instance.file = file_obj
        instance.file_name = file_name
        if file_size_str:
            instance.file_size = file_size_str
        instance.uploaded_at = timezone.now()
        instance.uploaded_by_name = user.get_full_name() or user.username
        instance.uploaded_by = user
        instance.extracted_text = ''
        instance.save()

        log_action(
            instance.entry_type,
            instance.id,
            instance.file_name,
            RepositoryAuditLog.ACTION_OVERRIDE,
            user,
            previous_status=instance.status,
            new_status=instance.status,
            message=f'Replaced PDF file attachment (previously: {previous_filename}).',
        )

    elif target_type in ('submission', 'submission_file'):
        instance.file = file_obj
        instance.file_name = file_name
        if file_size_str:
            instance.file_size = file_size_str
        if hasattr(instance, 'uploaded_by'):
            instance.uploaded_by = user
        if hasattr(instance, 'uploaded_at'):
            instance.uploaded_at = timezone.now()
        if hasattr(instance, 'extracted_text'):
            instance.extracted_text = ''
        instance.save()

        log_action(
            ArchiveEntry.TYPE_CAPSTONE,
            instance.id,
            file_name,
            RepositoryAuditLog.ACTION_OVERRIDE,
            user,
            message=f'Replaced deliverable PDF file (previously: {previous_filename}).',
        )

    log_high_impact_action(
        category=SystemAuditLog.CATEGORY_REPOSITORY,
        action='repository.file_replace',
        target=instance,
        target_type=instance.__class__.__name__,
        target_id=instance.pk,
        actor=user,
        reason=f'Replaced PDF file attachment: {file_name}',
    )
    return instance



def repository_entries_count():
    return ArchiveEntry.objects.filter(entry_type=ArchiveEntry.TYPE_PIT).count() + DeliverableSubmission.objects.filter(
        team__level__icontains='Capstone',
    ).count()


def repository_pending_count():
    """Legacy dashboard hook: pending AI gate removed; report needs-revision PIT files."""
    return ArchiveEntry.objects.filter(
        entry_type=ArchiveEntry.TYPE_PIT,
        status=ArchiveEntry.STATUS_NEEDS_REVISION,
    ).count()


def repository_approved_count():
    return ArchiveEntry.objects.filter(
        entry_type=ArchiveEntry.TYPE_PIT,
        status=ArchiveEntry.STATUS_APPROVED,
    ).count() + DeliverableSubmission.objects.filter(
        team__level__icontains='Capstone',
        deliverable_type=DeliverableSubmission.TYPE_POST,
    ).count()


def repository_csv(entries):
    output = io.StringIO()
    writer = csv.writer(output)
    writer.writerow([
        'Type',
        'File Name',
        'Team',
        'Year Level',
        'Academic Year',
        'Semester',
        'Stage',
        'Status',
        'Uploaded By',
        'Uploaded At',
    ])
    for entry in entries:
        file_name = entry.get('file_name') or entry.get('deliverable_label') or ''
        entry_type = 'Capstone' if entry.get('type') == ArchiveEntry.TYPE_CAPSTONE else 'PIT'
        uploaded_at = entry.get('uploaded_at')
        if hasattr(uploaded_at, 'strftime'):
            uploaded_at_str = uploaded_at.strftime('%Y-%m-%d %H:%M:%S')
        else:
            uploaded_at_str = str(uploaded_at or '')
        writer.writerow([
            entry_type,
            file_name,
            entry.get('team_name') or '',
            entry.get('year_level') or '',
            entry.get('academic_year') or '',
            entry.get('semester') or '',
            entry.get('stage') or '',
            entry.get('status') or '',
            entry.get('uploaded_by') or '',
            uploaded_at_str,
        ])
    return output.getvalue()
