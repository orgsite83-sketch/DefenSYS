"""Shared upload checks: filename, extension, size, and content sniffing.

Uploaded files are untrusted. A client-supplied name or Content-Type proves nothing, so
every upload path validates the extension against an allowlist (or, for "any file"
deliverables, a blocklist of executable/markup types), caps the size, and checks that the
leading bytes match the claimed type. Serving is hardened separately in media_views.py.
"""
from pathlib import PurePath

from django.core.exceptions import ValidationError

MB = 1024 * 1024

# Document and image types most upload paths accept.
DOCUMENT_EXTENSIONS = frozenset('pdf doc docx ppt pptx xls xlsx png jpg jpeg zip'.split())

# For "any file" deliverables: never accept types a browser or OS would execute or render as markup.
BLOCKED_EXTENSIONS = frozenset((
    'html htm xhtml shtml xht svg svgz xml xsl xslt js mjs cjs jsx ts php phtml asp aspx jsp '
    'exe dll msi bat cmd com scr ps1 psm1 vbs vbe wsf hta jar sh bash apk cpl lnk reg py rb pl swf'
).split())

_ZIP = (b'PK\x03\x04', b'PK\x05\x06')
_OLE = (b'\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1',)
_SIGNATURES = {
    'pdf': (b'%PDF-',),
    'png': (b'\x89PNG\r\n\x1a\n',),
    'jpg': (b'\xff\xd8\xff',),
    'jpeg': (b'\xff\xd8\xff',),
    'gif': (b'GIF87a', b'GIF89a'),
    'zip': _ZIP, 'docx': _ZIP, 'pptx': _ZIP, 'xlsx': _ZIP,
    # Legacy Office names are often OOXML (zip) files saved under the old extension.
    'doc': _OLE + _ZIP, 'xls': _OLE + _ZIP, 'ppt': _OLE + _ZIP,
}
_TEXT_EXTENSIONS = frozenset('txt csv tsv md markdown'.split())
_MARKUP_PREFIXES = (b'<!doctype', b'<html', b'<script', b'<svg', b'<?xml', b'<iframe', b'<body', b'<head')


def _extension(name):
    return PurePath(str(name or '').replace('\\', '/')).suffix.lower().lstrip('.')


def _head(file, size=2048):
    file.seek(0)
    data = file.read(size)
    file.seek(0)
    return data


def _looks_like_markup(head):
    return head.lstrip(b'\xef\xbb\xbf \t\r\n').lower().startswith(_MARKUP_PREFIXES)


def validate_upload(file, *, extensions=None, max_bytes=50 * MB, label='file'):
    """Validate an uploaded file; raise django ValidationError with a user-facing message.

    extensions: allowlist of extensions (no dot). None means "any file": the blocklist applies.
    Returns the lowercase extension.
    """
    name = getattr(file, 'name', '') or ''
    base = PurePath(name.replace('\\', '/')).name
    if not base or len(base) > 255 or any(ord(c) < 32 for c in base):
        raise ValidationError(f'Choose a {label} with a valid filename of up to 255 characters.')
    size = getattr(file, 'size', None)
    if not size:
        raise ValidationError(f'The {label} is empty.')
    if size > max_bytes:
        raise ValidationError(f'The {label} cannot exceed {max_bytes // MB} MB.')

    ext = _extension(base)
    # Inner extensions count too, so "report.html.pdf" or "a.php.jpg" cannot hide a blocked type.
    if {part.lower() for part in base.split('.')[1:-1]} & BLOCKED_EXTENSIONS:
        raise ValidationError(f'This {label} type is not allowed.')
    if extensions is not None:
        if ext not in extensions:
            allowed = ', '.join(sorted(extensions))
            raise ValidationError(f'This {label} type is not supported. Allowed: {allowed}.')
    elif not ext:
        raise ValidationError(f'The {label} needs a file extension.')
    elif ext in BLOCKED_EXTENSIONS:
        raise ValidationError(f'This {label} type is not allowed.')

    head = _head(file)
    signatures = _SIGNATURES.get(ext)
    if signatures and not head.startswith(signatures):
        raise ValidationError(f'The {label} content does not match its .{ext} type.')
    if ext == 'webp' and not (head[:4] == b'RIFF' and head[8:12] == b'WEBP'):
        raise ValidationError(f'The {label} content does not match its .webp type.')
    if ext in _TEXT_EXTENSIONS and _looks_like_markup(head):
        raise ValidationError(f'The {label} content does not match its .{ext} type.')
    return ext
