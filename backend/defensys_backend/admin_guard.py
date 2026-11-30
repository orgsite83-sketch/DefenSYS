"""Protect the public Django admin: login attempt limit and an optional IP allowlist.

DJANGO_ADMIN_ALLOWED_IPS (comma-separated IPs/CIDRs) is empty by default, which keeps /admin/
reachable from anywhere. When set, every other address receives a plain 404. Independently,
POSTs to the admin login are limited per client IP per minute.
"""
import ipaddress
import logging

from asgiref.sync import iscoroutinefunction, markcoroutinefunction, sync_to_async
from django.conf import settings
from django.core.cache import caches
from django.http import HttpResponse, HttpResponseNotFound

from .client_ip import client_ip

logger = logging.getLogger(__name__)


def _networks():
    networks = []
    for raw in getattr(settings, 'ADMIN_ALLOWED_IPS', []):
        try:
            networks.append(ipaddress.ip_network(raw, strict=False))
        except ValueError:
            logger.error('Ignoring invalid DJANGO_ADMIN_ALLOWED_IPS entry %r', raw)
    return networks


class AdminAccessMiddleware:
    """Works under both WSGI and ASGI. Requests outside /admin/ pass straight through, so the
    async server does not pay a sync/async thread hop (or cancellation noise) for every request."""

    sync_capable = True
    async_capable = True

    def __init__(self, get_response):
        self.get_response = get_response
        if iscoroutinefunction(get_response):
            markcoroutinefunction(self)

    def __call__(self, request):
        if iscoroutinefunction(self):
            return self.__acall__(request)
        if request.path.startswith('/admin/'):
            blocked = self._check(request)
            if blocked is not None:
                return blocked
        return self.get_response(request)

    async def __acall__(self, request):
        if request.path.startswith('/admin/'):
            blocked = await sync_to_async(self._check)(request)
            if blocked is not None:
                return blocked
        return await self.get_response(request)

    def _check(self, request):
        ip = client_ip(request) or ''
        networks = _networks()
        if networks:
            try:
                address = ipaddress.ip_address(ip)
            except ValueError:
                return HttpResponseNotFound()
            if not any(address in network for network in networks):
                return HttpResponseNotFound()
        if request.method == 'POST' and request.path.rstrip('/').endswith('/admin/login'):
            limit = int(getattr(settings, 'ADMIN_LOGIN_ATTEMPTS_PER_MINUTE', 10))
            key = f'admin-login:{ip}'
            try:
                cache = caches['throttle']
                cache.add(key, 0, 60)
                if cache.incr(key) > limit:
                    response = HttpResponse('Too many login attempts. Try again in a minute.', status=429)
                    response['Retry-After'] = '60'
                    return response
            except Exception:  # Never lock administrators out because the cache is down.
                logger.exception('Admin login throttle unavailable; allowing the request')
        return None
