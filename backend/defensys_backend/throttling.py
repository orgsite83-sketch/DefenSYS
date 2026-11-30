"""Rate limits shared by every worker process, keyed on the trusted client IP.

DRF's default throttle cache is per process (LocMemCache), so with several gunicorn workers the
real limit is multiplied and resets on restart. These throttles use the 'throttle' cache alias,
which is Redis in production, and ignore client-supplied X-Forwarded-For entries.
"""
import logging

from django.core.cache import caches
from rest_framework.throttling import AnonRateThrottle

from .client_ip import client_ip

logger = logging.getLogger(__name__)


class SharedAnonRateThrottle(AnonRateThrottle):
    cache = caches['throttle']

    def get_ident(self, request):
        return client_ip(request) or 'unknown'

    def allow_request(self, request, view):
        try:
            return super().allow_request(request, view)
        except Exception:  # A cache outage must not lock every user out of signing in.
            logger.exception('Throttle cache unavailable; allowing the request for scope=%s', self.scope)
            return True
