import io
import tempfile
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import override_settings
from django.db import transaction
from PIL import Image
from rest_framework.test import APITestCase

from authentication_access_control.signature_images import MAX_SIGNATURE_BYTES


class SignatureUploadTests(APITestCase):
    def setUp(self):
        media = tempfile.TemporaryDirectory()
        self.addCleanup(media.cleanup)
        settings = override_settings(MEDIA_ROOT=media.name)
        settings.enable()
        self.addCleanup(settings.disable)
        self.user = get_user_model().objects.create_user(
            username='signature-owner', role='faculty', password='TestSignature!29',
        )
        self.client.force_authenticate(self.user)

    def image(self, name='signature.png', image_format='PNG', padded_size=None):
        buffer = io.BytesIO()
        Image.new('RGBA' if image_format == 'PNG' else 'RGB', (600, 200)).save(
            buffer, format=image_format,
        )
        data = buffer.getvalue()
        if padded_size:
            data += b'\0' * (padded_size - len(data))
        return SimpleUploadedFile(name, data, content_type='application/octet-stream')

    def upload(self, file, field='e_signature', profile=False):
        if profile:
            return self.client.patch('/api/me/', {field: file}, format='multipart')
        return self.client.post('/api/users/e-signature/', {field: file}, format='multipart')

    def test_accepts_png_jpeg_and_legacy_file_key(self):
        for name, fmt, field in [('signature.PNG', 'PNG', 'e_signature'),
                                 ('signature.jpeg', 'JPEG', 'e_signature'),
                                 ('signature.jpg', 'JPEG', 'file')]:
            with self.subTest(name=name, field=field):
                response = self.upload(self.image(name, fmt), field)
                self.assertEqual(response.status_code, 200, response.data)
                self.user.refresh_from_db()
                self.assertTrue(self.user.e_signature.storage.exists(self.user.e_signature.name))

    def test_limit_is_inclusive_and_both_routes_reject_one_byte_over(self):
        self.assertEqual(self.upload(self.image(padded_size=MAX_SIGNATURE_BYTES)).status_code, 200)
        self.user.refresh_from_db()
        previous = self.user.e_signature.name
        for profile in [False, True]:
            with self.subTest(profile=profile):
                response = self.upload(self.image(padded_size=MAX_SIGNATURE_BYTES + 1), profile=profile)
                self.assertEqual(response.status_code, 400)
                self.assertIn('2 MB', str(response.data))
                self.user.refresh_from_db()
                self.assertEqual(self.user.e_signature.name, previous)
                self.assertTrue(self.user.e_signature.storage.exists(previous))

    def test_invalid_format_content_and_extension_preserve_previous_image(self):
        self.assertEqual(self.upload(self.image()).status_code, 200)
        self.user.refresh_from_db()
        previous = self.user.e_signature.name
        for profile in [False, True]:
            for name, fmt in [('signature.gif', 'GIF'), ('signature.png', 'GIF'),
                              ('signature.webp', 'WEBP')]:
                with self.subTest(profile=profile, name=name, fmt=fmt):
                    response = self.upload(self.image(name, fmt), profile=profile)
                    self.assertEqual(response.status_code, 400)
                    self.user.refresh_from_db()
                    self.assertEqual(self.user.e_signature.name, previous)
                    self.assertTrue(self.user.e_signature.storage.exists(previous))
            response = self.upload(SimpleUploadedFile('signature.png', b'not an image'), profile=profile)
            self.assertEqual(response.status_code, 400)
            self.user.refresh_from_db()
            self.assertEqual(self.user.e_signature.name, previous)

    def test_successful_replace_removes_old_file_after_save(self):
        self.assertEqual(self.upload(self.image()).status_code, 200)
        self.user.refresh_from_db()
        previous = self.user.e_signature.name
        self.assertEqual(self.upload(self.image('replacement.png')).status_code, 200)
        self.user.refresh_from_db()
        self.assertNotEqual(self.user.e_signature.name, previous)
        self.assertFalse(self.user.e_signature.storage.exists(previous))

    def test_storage_failure_keeps_previous_image(self):
        self.assertEqual(self.upload(self.image()).status_code, 200)
        self.user.refresh_from_db()
        previous = self.user.e_signature.name
        storage = self.user.e_signature.storage
        with patch.object(storage, 'save', side_effect=OSError('Disk unavailable')):
            with self.assertRaises(OSError):
                with transaction.atomic():
                    self.upload(self.image('replacement.png'))
        self.user.refresh_from_db()
        self.assertEqual(self.user.e_signature.name, previous)
        self.assertTrue(storage.exists(previous))

    def test_profile_accepts_valid_signature_and_keeps_avatar_rules(self):
        self.assertEqual(self.upload(self.image(), profile=True).status_code, 200)
        response = self.client.patch('/api/me/', {'avatar': self.image('avatar.webp', 'WEBP')}, format='multipart')
        self.assertEqual(response.status_code, 200)

    def test_student_cannot_use_signature_endpoint(self):
        student = get_user_model().objects.create_user(username='signature-student', role='student')
        self.client.force_authenticate(student)
        self.assertEqual(self.upload(self.image()).status_code, 403)
