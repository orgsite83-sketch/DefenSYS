"""
ASGI config for defensys_backend project.
"""

import os

from channels.routing import ProtocolTypeRouter, URLRouter
from django.core.asgi import get_asgi_application

os.environ.setdefault('DJANGO_SETTINGS_MODULE', 'defensys_backend.settings')

django_asgi_app = get_asgi_application()

from django.conf import settings  # noqa: E402
from channels.security.websocket import AllowedHostsOriginValidator  # noqa: E402
from realtime.routing import websocket_urlpatterns  # noqa: E402

_ws_router = URLRouter(websocket_urlpatterns)

class OptionalOriginValidator:
    """Check the Origin of browser WebSockets, but let non-browser clients connect.

    AllowedHostsOriginValidator rejects a connection that has no Origin header. Browsers always
    send one (and it is what stops a hostile page from opening a socket with the user's
    credentials), while native mobile clients (Flutter on Android/iOS) send none. The consumer
    authenticates every connection with a JWT, so a missing Origin is allowed through and any
    Origin that is present must match ALLOWED_HOSTS.
    """

    def __init__(self, application):
        self.application = application
        self.strict = AllowedHostsOriginValidator(application)

    async def __call__(self, scope, receive, send):
        headers = dict(scope.get('headers') or [])
        if scope['type'] == 'websocket' and not headers.get(b'origin'):
            return await self.application(scope, receive, send)
        return await self.strict(scope, receive, send)


if settings.DEBUG:
    _ws_application = _ws_router
else:
    _ws_application = OptionalOriginValidator(_ws_router)

application = ProtocolTypeRouter(
    {
        'http': django_asgi_app,
        'websocket': _ws_application,
    }
)
