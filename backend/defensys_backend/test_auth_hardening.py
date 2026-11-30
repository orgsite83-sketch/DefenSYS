"""Auth hardening (audit High #4 and #9): shared throttles, trusted client IP, admin guard, WebSocket origin."""
import asyncio
from unittest.mock import patch

from django.core.cache import caches
from django.test import RequestFactory, SimpleTestCase, TestCase, override_settings
from rest_framework.test import APITestCase

from authentication_access_control.audit import request_ip
from defensys_backend.client_ip import client_ip


def _request(remote='10.0.0.9', forwarded=None):
    extra = {'REMOTE_ADDR': remote}
    if forwarded is not None:
        extra['HTTP_X_FORWARDED_FOR'] = forwarded
    return RequestFactory().get('/', **extra)


class ClientIpTests(SimpleTestCase):
    @override_settings(TRUSTED_PROXY_COUNT=1)
    def test_forged_forwarded_prefix_is_ignored_behind_one_proxy(self):
        # nginx appends the real address; everything the client typed sits to its left.
        self.assertEqual(client_ip(_request(forwarded='6.6.6.6, 1.2.3.4')), '1.2.3.4')
        self.assertEqual(client_ip(_request(forwarded='1.2.3.4')), '1.2.3.4')

    @override_settings(TRUSTED_PROXY_COUNT=0)
    def test_without_a_proxy_only_the_socket_address_counts(self):
        self.assertEqual(client_ip(_request(forwarded='6.6.6.6')), '10.0.0.9')

    @override_settings(TRUSTED_PROXY_COUNT=1)
    def test_missing_header_falls_back_to_the_socket_address(self):
        self.assertEqual(client_ip(_request()), '10.0.0.9')

    @override_settings(TRUSTED_PROXY_COUNT=1)
    def test_audit_log_ip_cannot_be_forged(self):
        self.assertEqual(request_ip(_request(forwarded='6.6.6.6, 203.0.113.5')), '203.0.113.5')


@override_settings(TRUSTED_PROXY_COUNT=1)
class SharedThrottleTests(APITestCase):
    def setUp(self):
        caches['throttle'].clear()
        self.addCleanup(caches['throttle'].clear)

    def test_rotating_a_fake_forwarded_for_prefix_does_not_reset_the_limit(self):
        from authentication_access_control.views import LoginRateThrottle
        with patch.object(LoginRateThrottle, 'get_rate', return_value='3/min'):
            statuses = [
                self.client.post('/api/login/', {'username': 'nobody', 'password': 'x'}, format='json',
                                 HTTP_X_FORWARDED_FOR=f'9.9.9.{n}, 203.0.113.5').status_code
                for n in range(6)
            ]
        self.assertEqual(statuses[:3], [401, 401, 401])
        self.assertEqual(set(statuses[3:]), {429})

    def test_a_cache_outage_does_not_lock_everyone_out(self):
        from authentication_access_control.views import LoginRateThrottle
        with patch.object(LoginRateThrottle.cache.__class__, 'get', side_effect=ConnectionError('redis down')):
            response = self.client.post('/api/login/', {'username': 'nobody', 'password': 'x'}, format='json')
        self.assertEqual(response.status_code, 401)


@override_settings(TRUSTED_PROXY_COUNT=0)
class AdminGuardTests(TestCase):
    def setUp(self):
        caches['throttle'].clear()
        self.addCleanup(caches['throttle'].clear)

    def test_admin_login_page_is_open_by_default(self):
        self.assertEqual(self.client.get('/admin/login/').status_code, 200)

    @override_settings(ADMIN_LOGIN_ATTEMPTS_PER_MINUTE=3)
    def test_admin_login_attempts_are_limited_per_client(self):
        codes = [self.client.post('/admin/login/', {'username': 'a', 'password': 'b'}).status_code for _ in range(5)]
        self.assertEqual(codes[:3], [200, 200, 200])
        self.assertEqual(codes[3:], [429, 429])

    @override_settings(ADMIN_ALLOWED_IPS=['203.0.113.0/24'])
    def test_optional_allowlist_hides_the_admin_from_other_addresses(self):
        self.assertEqual(self.client.get('/admin/login/', REMOTE_ADDR='198.51.100.7').status_code, 404)
        self.assertEqual(self.client.get('/admin/login/', REMOTE_ADDR='203.0.113.9').status_code, 200)

    async def test_the_guard_also_works_under_the_async_server(self):
        # The async test client always connects from 127.0.0.1, so vary the allowlist instead.
        with override_settings(ADMIN_ALLOWED_IPS=['198.51.100.0/24']):
            blocked = await self.async_client.get('/admin/login/')
        with override_settings(ADMIN_ALLOWED_IPS=['127.0.0.1']):
            allowed = await self.async_client.get('/admin/login/')
        self.assertEqual((blocked.status_code, allowed.status_code), (404, 200))

    @override_settings(ADMIN_ALLOWED_IPS=['203.0.113.0/24'])
    def test_allowlist_does_not_affect_the_api(self):
        self.assertNotEqual(self.client.get('/api/health/', REMOTE_ADDR='198.51.100.7').status_code, 404)


class WebSocketOriginTests(SimpleTestCase):
    def _run(self, headers):
        from defensys_backend.asgi import OptionalOriginValidator
        reached = []

        async def app(scope, receive, send):
            reached.append(True)

        async def go():
            await OptionalOriginValidator(app)({'type': 'websocket', 'headers': headers}, None, None)

        asyncio.run(go())
        return bool(reached)

    def test_mobile_client_without_an_origin_header_is_allowed_through_to_jwt_auth(self):
        self.assertTrue(self._run([]))

    @override_settings(ALLOWED_HOSTS=['defensys.example'])
    def test_a_browser_origin_that_does_not_match_allowed_hosts_is_still_rejected(self):
        from defensys_backend.asgi import OptionalOriginValidator
        reached, sent = [], []

        async def app(scope, receive, send):
            reached.append(True)

        messages = iter([{'type': 'websocket.connect'}, {'type': 'websocket.disconnect', 'code': 1000}])

        async def receive():
            return next(messages)

        async def send(message):
            sent.append(message['type'])

        async def go(origin):
            nonlocal messages
            messages = iter([{'type': 'websocket.connect'}, {'type': 'websocket.disconnect', 'code': 1000}])
            scope = {'type': 'websocket', 'headers': [(b'origin', origin)]}
            await OptionalOriginValidator(app)(scope, receive, send)

        asyncio.run(go(b'https://evil.example'))
        self.assertFalse(reached)
        self.assertEqual(sent, ['websocket.close'])
        asyncio.run(go(b'https://defensys.example'))
        self.assertTrue(reached)
