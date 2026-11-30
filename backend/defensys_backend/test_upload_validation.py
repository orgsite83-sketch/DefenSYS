"""Uploads are untrusted: extension, size and content must all agree (audit High #2)."""
from django.core.exceptions import ValidationError
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import SimpleTestCase

from defensys_backend.upload_validation import DOCUMENT_EXTENSIONS, MB, validate_upload

PDF = b'%PDF-1.7\n1 0 obj\n<<>>\nendobj\n'
PNG = b'\x89PNG\r\n\x1a\n' + b'0' * 16
ZIP = b'PK\x03\x04' + b'0' * 16
HTML = b'<!DOCTYPE html><script>alert(document.domain)</script>'


def upload(name, content):
    return SimpleUploadedFile(name, content)


class ValidateUploadTests(SimpleTestCase):
    def test_accepts_genuine_files(self):
        for name, content in (('a.pdf', PDF), ('b.PNG', PNG), ('c.docx', ZIP), ('d.zip', ZIP),
                              ('e.doc', ZIP), ('f.jpg', b'\xff\xd8\xff\xe0' + b'0' * 8)):
            with self.subTest(name=name):
                validate_upload(upload(name, content), extensions=DOCUMENT_EXTENSIONS)

    def test_rejects_active_content_renamed_as_a_document(self):
        for name in ('x.pdf', 'x.png', 'x.docx', 'x.jpg', 'x.zip'):
            with self.subTest(name=name), self.assertRaises(ValidationError):
                validate_upload(upload(name, HTML), extensions=DOCUMENT_EXTENSIONS)

    def test_rejects_markup_and_script_extensions_even_when_hidden_in_the_name(self):
        for name in ('x.html', 'x.svg', 'x.js', 'x.exe', 'x.html.pdf', 'x.php.png'):
            with self.subTest(name=name), self.assertRaises(ValidationError):
                validate_upload(upload(name, PDF), extensions=DOCUMENT_EXTENSIONS)

    def test_any_file_mode_still_blocks_executable_and_markup_types(self):
        validate_upload(upload('notes.mp4', b'0' * 32))
        for name in ('x.html', 'x.svg', 'x.js', 'x.bat', 'x.html.mp4', 'noextension'):
            with self.subTest(name=name), self.assertRaises(ValidationError):
                validate_upload(upload(name, b'0' * 32))

    def test_text_types_cannot_carry_markup(self):
        validate_upload(upload('rows.csv', b'a,b\n1,2\n'))
        with self.assertRaises(ValidationError):
            validate_upload(upload('rows.csv', HTML), extensions={'csv'})

    def test_enforces_size_and_non_empty(self):
        with self.assertRaises(ValidationError):
            validate_upload(upload('a.pdf', PDF), extensions={'pdf'}, max_bytes=4)
        with self.assertRaises(ValidationError):
            validate_upload(upload('a.pdf', b''), extensions={'pdf'})
        self.assertEqual(MB, 1024 * 1024)

    def test_reads_do_not_consume_the_stream(self):
        file = upload('a.pdf', PDF)
        validate_upload(file, extensions={'pdf'})
        self.assertEqual(file.read(), PDF)
