"""Server-side snapshots of curriculum analytics responses.

A response is reused until anything relevant in the database changes. Change
detection uses PostgreSQL's per-table counters of inserted, updated and deleted
rows (pg_stat_user_tables), which also see bulk updates, deletes and raw SQL that
model signals would miss. PostgreSQL publishes them within about a second of a
commit, so a just-saved change can take up to that long to appear.

Snapshots are keyed by user (permissions differ), every query parameter, the
pipeline versions and that change fingerprint. Finished academic years therefore
cost one cache lookup until something is edited. Never used outside PostgreSQL
or under the test runner (settings.CURRICULUM_SNAPSHOTS).
"""
import hashlib
import json
import logging

from django.conf import settings
from django.core.cache import caches
from django.db import connection

logger = logging.getLogger(__name__)

SNAPSHOT_VERSION = 'curriculum-snapshot-1'
SNAPSHOT_SECONDS = 6 * 3600
# High-churn tables that never affect analytics (sign-ins, notifications, audit trail).
IGNORED_TABLES = (
    'notifications_notification', 'token_blacklist_outstandingtoken', 'token_blacklist_blacklistedtoken',
    'authentication_access_control_systemauditlog', 'django_session', 'django_admin_log',
)


def _versions():
    from repository.deliverables.manuscript_sections import SECTION_VERSION
    from repository.deliverables.project_classification import FEATURE_VERSION
    from repository.deliverables.naive_bayes_classifier import get_classifier
    from .application_areas import AREA_KEY
    return [SNAPSHOT_VERSION, SECTION_VERSION, FEATURE_VERSION, AREA_KEY, get_classifier().model_version]


def data_fingerprint():
    """Changes to every relevant table, plus stats-reset identity; None when unavailable."""
    if connection.vendor != 'postgresql':
        return None
    with connection.cursor() as cursor:
        # Read current, not transaction-cached, statistics.
        cursor.execute('SELECT pg_stat_clear_snapshot()')
        cursor.execute(
            'SELECT coalesce(sum(n_tup_ins + n_tup_upd + n_tup_del), 0), count(*) '
            'FROM pg_stat_user_tables WHERE NOT (relname = ANY(%s))', [list(IGNORED_TABLES)])
        changes, tables = cursor.fetchone()
        cursor.execute(
            'SELECT coalesce(sum(n_tup_ins + n_tup_upd + n_tup_del), 0) '
            'FROM pg_stat_xact_user_tables WHERE NOT (relname = ANY(%s))', [list(IGNORED_TABLES)])
        own_changes = cursor.fetchone()[0]  # this request's uncommitted writes, if any
        cursor.execute('SELECT stats_reset FROM pg_stat_database WHERE datname = current_database()')
        reset = cursor.fetchone()[0]
    return f'{changes}:{own_changes}:{tables}:{reset}'


def snapshot(kind, user, params, compute):
    """Return compute(), reusing a stored copy while the data fingerprint is unchanged."""
    if not getattr(settings, 'CURRICULUM_SNAPSHOTS', False):
        return compute()
    try:
        fingerprint = data_fingerprint()
    except Exception:  # statistics unavailable: correctness over speed
        logger.exception('Curriculum snapshot fingerprint failed; computing directly.')
        return compute()
    if fingerprint is None:
        return compute()
    query = sorted((key, sorted(params.getlist(key)) if hasattr(params, 'getlist') else params[key])
                   for key in params)
    key = 'curriculum-snapshot:' + hashlib.sha256(json.dumps(
        [kind, user.pk, query, fingerprint, _versions()], default=str).encode()).hexdigest()
    cache = caches['curriculum']
    stored = cache.get(key)
    if stored is not None:
        return stored
    result = compute()  # exceptions (validation, permission) are never stored
    cache.set(key, result, SNAPSHOT_SECONDS)
    return result
