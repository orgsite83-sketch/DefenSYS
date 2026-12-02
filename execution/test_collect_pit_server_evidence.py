"""Safety tests for the IT412 PIT evidence collector (no network access)."""
import re
import tempfile
import unittest
from pathlib import Path

from execution import collect_pit_server_evidence as c

FORBIDDEN = re.compile(
    r'(?<![/\w.-])passwd\b|'  # the passwd command, not a read of /etc/passwd
    r'(?<![/\w.-])(rm|mv|cp|chmod|chown|tee|dd|kill|pkill|reboot|shutdown|useradd|usermod|userdel|mkfs|'
    r'apt-get|apt\s+install|pip\s+install|createdb|dropdb|truncate|insert|alter|drop|delete)(?![\w-])|'
    r'\bcrontab\s+-[re]\b|\bsed\s+-i\b|'
    r'\bsystemctl\s+(start|stop|restart|reload|enable|disable|mask|daemon-reload)\b|'
    r'\bufw\s+(allow|deny|enable|disable|delete|reset|limit)\b|'
    r'\bupdate\s+\w+\s+set\b|\bcertbot\s+(renew|--nginx|certonly|delete)\b')
SAFE_REDIRECTS = re.compile(r'2>&1|2>/dev/null|>/dev/null')


class ReadOnlyCommands(unittest.TestCase):
    def test_no_state_changing_verbs_or_file_writes(self):
        for task, slug, _title, command in c.READ_ONLY:
            stripped = SAFE_REDIRECTS.sub('', command)
            self.assertIsNone(FORBIDDEN.search(stripped), f'{task}/{slug} contains a mutating verb')
            self.assertNotIn('>', stripped.replace('->', ''), f'{task}/{slug} redirects output to a file')

    def test_secret_file_contents_are_never_read(self):
        for _t, slug, _title, command in c.READ_ONLY:
            self.assertNotRegex(command, r'\b(cat|less|more|head|tail|grep)\b[^;|]*\.env\b', slug)

    def test_every_job_has_unique_name(self):
        names = [f'{t}_{s}' for t, s, *_ in c.READ_ONLY] + [f'{t}_{s}' for t, s, *_ in c.ACTIONS]
        self.assertEqual(len(names), len(set(names)))


class ActionScripts(unittest.TestCase):
    def test_scripts_exist(self):
        for *_x, filename in c.ACTIONS:
            self.assertTrue((c.PIT_DIR / filename).is_file(), filename)

    def test_restore_demo_only_drops_scratch_database(self):
        text = (c.PIT_DIR / '05_backup_restore_demo.sh').read_text(encoding='utf-8')
        for match in re.finditer(r'DROP DATABASE\s+(IF EXISTS\s+)?(\S+)', text, re.I):
            self.assertEqual(match.group(2).strip('"'), '$SCRATCH')
        self.assertIn('SCRATCH=defensys_pit_restore', text)
        self.assertNotIn('pg_restore --clean', text)

    def test_troubleshooting_demo_always_restarts_service(self):
        text = (c.PIT_DIR / '06_troubleshoot_demo.sh').read_text(encoding='utf-8')
        self.assertRegex(text, r"trap '.*systemctl start defensys.*' EXIT")


class Redaction(unittest.TestCase):
    def test_secrets_are_masked(self):
        sample = '\n'.join([
            'POSTGRES_PASSWORD="hunter2-secret"', 'DJANGO_SECRET_KEY=abc123def456', 'ADMIN_PW=zzzz9999',
            'url=postgres://defensys:s3cr3tpw@localhost/defensys_db',
            'Authorization: Bearer abcdefghijklmnopqrstuvwxyz012345',
            'token eyJhbGciOiJIUzI1NiJ9.eyJ1c2VyIjoiYWRtaW4ifQ.c2lnbmF0dXJl',
            '-----BEGIN OPENSSH PRIVATE KEY-----\nAAAAB3Nza\n-----END OPENSSH PRIVATE KEY-----'])
        cleaned = c.redact(sample)
        for secret in ('hunter2-secret', 'abc123def456', 'zzzz9999', 's3cr3tpw', 'abcdefghijklmnopqrstuvwxyz012345',
                       'eyJhbGci', 'AAAAB3Nza'):
            self.assertNotIn(secret, cleaned)

    def test_foreign_ips_masked_but_server_and_loopback_kept(self):
        cleaned = c.redact('ban 198.51.100.77 server 103.6.169.95 local 127.0.0.1 any 0.0.0.0 nginx 1.24.0',
                           keep_ips=('103.6.169.95',))
        self.assertIn('198.51.x.x', cleaned)
        self.assertNotIn('198.51.100.77', cleaned)
        for kept in ('103.6.169.95', '127.0.0.1', '0.0.0.0', '1.24.0'):
            self.assertIn(kept, cleaned)

    def test_ordinary_text_is_unchanged(self):
        text = 'permitrootlogin no\npasswordauthentication no\nactive=active enabled=enabled'
        self.assertEqual(c.redact(text), text)


class Rendering(unittest.TestCase):
    def test_png_is_created(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / 'shot.png'
            c.render_png(target, 'defensys@host: ~', 'uname -a', 'line one\n' + 'x' * 300, 'footer')
            data = target.read_bytes()
            self.assertTrue(data.startswith(b'\x89PNG'))
            self.assertGreater(len(data), 1000)


class Chunking(unittest.TestCase):
    def test_long_output_is_split_at_blank_lines_without_losing_text(self):
        body = '\n'.join(f'line {i}' if i % 10 else '' for i in range(1, 81))
        chunks = c.chunk_lines(body, 25)
        self.assertGreater(len(chunks), 1)
        for chunk in chunks:
            self.assertLessEqual(len(chunk.split('\n')), 25)
        original = [x for x in body.split('\n') if x.strip()]
        rejoined = [x for chunk in chunks for x in chunk.split('\n') if x.strip()]
        self.assertEqual(original, rejoined)

    def test_short_output_and_zero_limit_are_untouched(self):
        self.assertEqual(c.chunk_lines('a\nb', 25), ['a\nb'])
        self.assertEqual(len(c.chunk_lines('\n'.join('x' * 3 for _ in range(100)), 0)), 1)


class DryRun(unittest.TestCase):
    def test_dry_run_contacts_nothing_and_needs_no_key(self):
        self.assertEqual(c.main(['--dry-run', '--actions']), 0)


if __name__ == '__main__':
    unittest.main()
