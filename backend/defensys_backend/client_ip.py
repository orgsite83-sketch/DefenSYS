"""Client IP resolution that cannot be forged through X-Forwarded-For.

nginx appends the connecting address to X-Forwarded-For, so with N trusted proxies the real
client is the Nth entry from the RIGHT; anything to its left is client-supplied and untrusted.
With no trusted proxy (local development) only REMOTE_ADDR is used.
"""
from django.conf import settings


def client_ip(request):
    if request is None:
        return None
    meta = request.META
    remote = meta.get('REMOTE_ADDR') or None
    proxies = int(getattr(settings, 'TRUSTED_PROXY_COUNT', 0) or 0)
    forwarded = meta.get('HTTP_X_FORWARDED_FOR', '')
    if proxies > 0 and forwarded:
        addresses = [part.strip() for part in forwarded.split(',') if part.strip()]
        if addresses:
            return addresses[-min(proxies, len(addresses))]
    return remote
