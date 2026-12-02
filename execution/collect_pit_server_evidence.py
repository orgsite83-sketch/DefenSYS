#!/usr/bin/env python3
"""Collect IT412 Final PIT evidence from the demo server over SSH.

* READ_ONLY commands are hard-coded below (no user input is ever executed) and are
  unit-tested to contain no state-changing verbs.
* ACTIONS are reviewed scripts in deployment/pit/ (backup/restore, troubleshooting,
  database demo). They change state on the DEMO server only, so they need --actions.
* Every output is redacted (passwords, tokens, keys, foreign IPs), saved as text, and
  rendered as a terminal-style PNG for the report.

Example:
  python execution/collect_pit_server_evidence.py --host 103.6.169.95 --key KEYFILE
  python execution/collect_pit_server_evidence.py --host 103.6.169.95 --key KEYFILE --actions
  python execution/collect_pit_server_evidence.py --dry-run
Outputs: .tmp/pit/evidence/*.txt, .tmp/pit/screens/*.png, .tmp/pit/manifest.json
"""
import argparse
import json
import re
import subprocess
import sys
import textwrap
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PIT_DIR = ROOT / 'deployment' / 'pit'
APP = '/opt/defensys/backend'
DOMAIN = 'defensys.site'

# (task, slug, title, command). Commands run on the server via `bash -s`.
READ_ONLY = [
    ('t1', 'os', 'Operating system and host',
     "lsb_release -ds; uname -srm; hostnamectl | grep -E 'Static hostname|Virtualization|Hardware'; "
     "timedatectl | grep 'Time zone'"),
    ('t1', 'resources', 'Server specifications (CPU, memory, swap, disk)',
     "echo \"vCPU: $(nproc)\"; lscpu | grep 'Model name'; free -h; swapon --show; df -hT / | cut -c1-80; uptime -p"),
    ('t1', 'stack', 'Software stack versions',
     f"nginx -v 2>&1; psql --version; redis-server --version | cut -d' ' -f1-3; {APP}/venv/bin/python --version; "
     f"{APP}/venv/bin/pip list 2>/dev/null | grep -i -E '^(django|djangorestframework|channels|daphne|gunicorn|psycopg2|scikit-learn) '"),
    ('t2', 'services', 'Service status',
     "for s in nginx defensys defensys-ws postgresql redis-server fail2ban; do "
     "printf '%-16s active=%-8s enabled=%s\\n' $s \"$(systemctl is-active $s)\" \"$(systemctl is-enabled $s)\"; done"),
    ('t2', 'ports', 'Listening ports (only 80/443/22 are public)',
     "sudo ss -tlnp | awk 'NR==1 || /:(22|80|443|8000|8001|5432|6379)[ ]/ {print $1, $4, $6}'"),
    ('t2', 'nginx_test', 'nginx configuration test',
     "sudo nginx -t 2>&1"),
    ('t2', 'nginx_config', 'nginx site configuration (routing)',
     "grep -n -E '^\\s*(server_name|listen|root|location|proxy_pass|ssl_certificate |client_max_body_size)' "
     "/etc/nginx/sites-enabled/defensys | cut -c1-110"),
    ('t2', 'https_headers', 'HTTPS response and security headers',
     f"curl -sSI https://{DOMAIN}/ | grep -i -E 'HTTP/|^server:|content-type|x-frame|x-content|referrer|strict-transport|content-security' | cut -c1-110; "
     f"echo '--- API response (Django) ---'; curl -sSI https://{DOMAIN}/api/health/ | grep -i -E 'HTTP/|strict-transport|x-frame|x-content'; "
     f"echo '--- HTTP redirect ---'; curl -sSI http://{DOMAIN}/ | grep -i -E 'HTTP/|location'"),
    ('t2', 'certificate', 'TLS certificate',
     f"echo | openssl s_client -connect {DOMAIN}:443 -servername {DOMAIN} 2>/dev/null | openssl x509 -noout -subject -issuer -dates"),
    ('t3', 'postgres_service', 'PostgreSQL service and network binding',
     "echo \"postgresql: $(systemctl is-active postgresql)\"; sudo -u postgres psql -At -c 'show listen_addresses' -c 'show port'"),
    ('t3', 'databases_roles', 'Databases and roles',
     "sudo -u postgres psql -c '\\l' | cut -c1-95 | head -10; sudo -u postgres psql -c '\\du' | cut -c1-90"),
    ('t3', 'pg_hba', 'Database access rules (pg_hba.conf)',
     "sudo grep -v -E '^\\s*(#|$)' /etc/postgresql/16/main/pg_hba.conf"),
    ('t4', 'firewall', 'Firewall rules (ufw)',
     "sudo ufw status verbose"),
    ('t4', 'ssh_hardening', 'SSH hardening (effective sshd settings)',
     "sudo sshd -T | grep -E '^(permitrootlogin|passwordauthentication|pubkeyauthentication|maxauthtries|x11forwarding) '"),
    ('t4', 'accounts', 'User accounts and administrative privileges',
     "echo \"sudo group: $(getent group sudo | cut -d: -f4)\"; awk -F: '$3 ~ /^1[0-9][0-9][0-9]$/ {print \"login user:\", $1, $7}' /etc/passwd; "
     "echo 'root SSH login:' $(sudo sshd -T | grep '^permitrootlogin')"),
    ('t4', 'fail2ban', 'Intrusion prevention (fail2ban)',
     "sudo fail2ban-client status sshd"),
    ('t4', 'secret_files', 'Protection of sensitive configuration (permissions only)',
     f"stat -c '%A %U:%G %n' {APP}/.env; echo \"(contents intentionally not shown)\"; "
     f"stat -c '%A %U:%G %n' /home/defensys/.pit_credentials /var/backups/defensys"),
    ('t4', 'updates', 'Server updates and patching',
     "echo \"upgradable packages: $(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l)\"; "
     "echo \"unattended-upgrades: enabled=$(systemctl is-enabled unattended-upgrades) active=$(systemctl is-active unattended-upgrades)\"; "
     "ls /var/run/reboot-required 2>/dev/null || echo 'system restart not required'; uname -r"),
    ('t4', 'cert_renewal', 'Certificate renewal',
     "sudo certbot certificates 2>/dev/null | grep -E 'Certificate Name|Domains|Expiry'; "
     "systemctl list-timers --no-pager | grep certbot | cut -c1-110"),
    ('t4', 'django_check', 'Django deployment security check',
     f"cd {APP} && ./venv/bin/python manage.py check --deploy 2>&1 | tail -15 | cut -c1-120"),
    ('t5', 'resources_now', 'Resource utilisation snapshot',
     "top -bn1 | head -12 | cut -c1-95; echo; ps -eo pid,%mem,rss,comm --sort=-rss | head -8"),
    ('t5', 'app_logs', 'Application and web server logs',
     "echo '== defensys (gunicorn) =='; sudo journalctl -u defensys -n 6 --no-pager | cut -c1-140; "
     "echo '== defensys-ws (daphne) =='; sudo journalctl -u defensys-ws -n 4 --no-pager | cut -c1-140; "
     "echo '== nginx access =='; sudo tail -n 4 /var/log/nginx/access.log | cut -c1-140; "
     "echo '== nginx error =='; sudo tail -n 3 /var/log/nginx/error.log | cut -c1-140"),
    ('t5', 'health', 'Application health endpoint',
     f"curl -s -w '\\nHTTP %{{http_code}}  time_total=%{{time_total}}s\\n' https://{DOMAIN}/api/health/"),
    ('t5', 'ssh_attempts', 'Failed SSH login attempts (security monitoring)',
     "echo \"rejected SSH attempts since boot: $(sudo journalctl -u ssh -b --no-pager | grep -c -E 'Failed|Invalid user|authenticating user')\"; "
     "sudo journalctl -u ssh -b --no-pager | grep -E 'Failed|Invalid user|authenticating user' | tail -3 | cut -c1-140"),
]

# State-changing demos on the TEMPORARY demo server (reviewed scripts in deployment/pit/).
ACTIONS = [
    ('t3', 'db_integration', 'Database connection and database-dependent operations', '07_db_integration_demo.sh'),
    ('t5', 'troubleshooting', 'Troubleshooting: 502 Bad Gateway diagnosis and fix', '06_troubleshoot_demo.sh'),
    ('t6', 'backup_restore', 'Backup, safe restore to scratch DB, and scheduling', '05_backup_restore_demo.sh'),
]

# ---------------------------------------------------------------- redaction
IP_RE = re.compile(r'\b(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\b')
SECRET_RES = [
    (re.compile(r'-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----', re.S), '<private-key-redacted>'),
    (re.compile(r'(?i)\b([A-Z0-9_]*(?:PASSWORD|PASSWD|SECRET|TOKEN|API_KEY|_PW)[A-Z0-9_]*\s*=\s*)("[^"]*"|\'[^\']*\'|\S+)'), r'\1********'),
    (re.compile(r'(?i)(postgres(?:ql)?://[^:/\s]+:)[^@\s]+@'), r'\1********@'),
    (re.compile(r'eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{4,}'), '<jwt-redacted>'),
    (re.compile(r'(?i)(bearer\s+)[A-Za-z0-9._~+/-]{16,}'), r'\1<redacted>'),
]


def redact(text, keep_ips=()):
    """Mask secrets and any IPv4 address that is not the server's own, loopback or wildcard."""
    for pattern, repl in SECRET_RES:
        text = pattern.sub(repl, text)
    keep = set(keep_ips)

    def mask(match):
        ip = match.group(0)
        if ip in keep or match.group(1) in ('127', '0'):
            return ip
        return f'{match.group(1)}.{match.group(2)}.x.x'

    return IP_RE.sub(mask, text)


# ---------------------------------------------------------------- rendering
def _font(size):
    from PIL import ImageFont
    for path in (r'C:\Windows\Fonts\consola.ttf', '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
                 '/System/Library/Fonts/Menlo.ttc'):
        if Path(path).is_file():
            return ImageFont.truetype(path, size)
    return ImageFont.load_default()


def render_png(path, prompt, command_line, body, footer, max_cols=118, max_lines=64):
    """Draw a terminal-style screenshot of a command and its (already redacted) output."""
    from PIL import Image, ImageDraw
    lines = []
    for raw in body.rstrip('\n').split('\n'):
        lines.extend(textwrap.wrap(raw, max_cols, replace_whitespace=False, drop_whitespace=False,
                                   break_long_words=True) or [''])
    truncated = len(lines) - max_lines
    if truncated > 0:
        lines = lines[:max_lines] + [f'... ({truncated} more lines in the saved evidence file)']
    font, small = _font(15), _font(13)
    cw = font.getlength('M')
    lh, pad, bar = 21, 18, 34
    width = int(max_cols * cw + 2 * pad)
    height = bar + pad + lh * (len(lines) + 2) + pad + 24
    img = Image.new('RGB', (width, height), '#0c0c0c')
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, width, bar], fill='#262626')
    for i, color in enumerate(('#ff5f56', '#ffbd2e', '#27c93f')):
        d.ellipse([14 + i * 22, 11, 26 + i * 22, 23], fill=color)
    d.text((100, 9), prompt, font=small, fill='#bbbbbb')
    y = bar + pad
    if len(command_line) > max_cols - 4:  # never let the command run off the edge of the image
        command_line = command_line[:max_cols - 7] + '...'
    d.text((pad, y), '$ ' + command_line, font=font, fill='#4ec9b0')
    y += lh + 4
    for line in lines:
        d.text((pad, y), line, font=font, fill='#d4d4d4')
        y += lh
    fits = int((width - 2 * pad) / small.getlength('M'))
    d.text((pad, height - 24), footer if len(footer) <= fits else footer[:fits - 3] + '...', font=small, fill='#777777')
    path.parent.mkdir(parents=True, exist_ok=True)
    img.save(path)


# ---------------------------------------------------------------- execution
def ssh_run(args, script):
    cmd = ['ssh', '-i', str(args.key), '-o', 'IdentitiesOnly=yes', '-o', 'BatchMode=yes',
           '-o', 'ConnectTimeout=15', f'{args.user}@{args.host}', 'bash', '-s']
    # bytes in/out: text mode on Windows would turn \n into \r\n and break the remote script
    done = subprocess.run(cmd, input=script.encode(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600)
    return done.stdout.decode('utf-8', 'replace').replace('\r\n', '\n'), done.returncode


def chunk_lines(body, limit):
    """Split a long output into pieces of at most `limit` lines, cutting at blank lines where possible."""
    lines = body.strip('\n').split('\n')
    if not limit or len(lines) <= limit:
        return ['\n'.join(lines)]
    chunks, start = [], 0
    while len(lines) - start > limit:
        cut = start + limit
        while cut > start + limit // 2 and lines[cut].strip():
            cut -= 1
        if lines[cut].strip():           # no blank line in range: hard cut
            cut = start + limit
        chunks.append('\n'.join(lines[start:cut]).strip('\n'))
        start = cut
    chunks.append('\n'.join(lines[start:]).strip('\n'))
    return chunks


def first_line(command, limit=112):
    line = command.strip().split('\n')[0]
    return line if len(line) <= limit else line[:limit - 3] + '...'


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--host', default='103.6.169.95')
    p.add_argument('--user', default='defensys')
    p.add_argument('--key', type=Path)
    p.add_argument('--out', type=Path, default=ROOT / '.tmp' / 'pit')
    p.add_argument('--only', help='Only tasks starting with this prefix (e.g. t4)')
    p.add_argument('--actions', action='store_true', help='Also run the state-changing demos (DEMO server only).')
    p.add_argument('--actions-only', action='store_true')
    p.add_argument('--dry-run', action='store_true', help='Print what would run; contact nothing.')
    p.add_argument('--rerender', action='store_true',
                   help='Rebuild the PNGs from the saved evidence text (no server contact); use with --cols.')
    p.add_argument('--cols', type=int, default=118, help='Terminal width in characters for the PNGs.')
    p.add_argument('--hostname', default='defensys-server', help='Prompt host name used by --rerender.')
    p.add_argument('--split-lines', type=int, default=0,
                   help='With --rerender: split outputs longer than this many lines into several PNGs.')
    args = p.parse_args(argv)

    if args.rerender:
        manifest = json.loads((args.out / 'manifest.json').read_text(encoding='utf-8'))
        for item in manifest:
            header, _, body = (args.out / item['text']).read_text(encoding='utf-8').partition('\n\n')
            # first captures stored a long Windows zone name here; normalise it to a numeric offset
            stamp = re.sub(r'(\d\d:\d\d:\d\d) [A-Za-z][A-Za-z ]+$', r'\1 +0800', header.split('\n')[2][2:])
            shown = (f"bash deployment/pit/{[a[3] for a in ACTIONS if a[1] == item['slug']][0]}"
                     if item['kind'] == 'script' else header.split('\n')[1][2:])
            parts = chunk_lines(body, args.split_lines)
            item.pop('extra_pngs', None)
            for number, part in enumerate(parts, start=1):
                target = args.out / item['png']
                if number > 1:
                    target = target.with_name(f'{target.stem}_part{number}.png')
                    item.setdefault('extra_pngs', []).append(str(target.relative_to(args.out)))
                suffix = f' (part {number} of {len(parts)})' if len(parts) > 1 else ''
                render_png(target, f'{args.user}@{args.hostname}: ~', shown if number == 1 else f'{shown}   # continued',
                           part, f"{item['title']}{suffix}  |  {args.host}  |  {stamp}", max_cols=args.cols)
        (args.out / 'manifest.json').write_text(json.dumps(manifest, indent=2), encoding='utf-8')
        print(f'Re-rendered {len(manifest)} screenshots at {args.cols} columns.')
        return 0

    jobs = []
    if not args.actions_only:
        jobs += [('cmd', t, s, title, c) for t, s, title, c in READ_ONLY]
    if args.actions or args.actions_only:
        jobs += [('script', t, s, title, (PIT_DIR / f).read_text(encoding='utf-8')) for t, s, title, f in ACTIONS]
    if args.only:
        jobs = [j for j in jobs if j[1].startswith(args.only)]

    if args.dry_run:
        for kind, task, slug, title, body in jobs:
            print(f'[{kind}] {task}/{slug}: {title}\n    {first_line(body)}')
        print(f'\n{len(jobs)} job(s). Nothing was executed.')
        return 0
    if not args.key or not args.key.is_file():
        p.error('--key must point to the private key file')

    host_out, _ = ssh_run(args, 'hostname')
    hostname = host_out.strip().splitlines()[-1] if host_out.strip() else 'server'
    manifest, failures = [], 0
    for kind, task, slug, title, body in jobs:
        stamp = datetime.now().astimezone()
        output, code = ssh_run(args, body)
        clean = redact(output, keep_ips=(args.host,))
        name = f'{task}_{slug}'
        evidence = args.out / 'evidence' / f'{name}.txt'
        evidence.parent.mkdir(parents=True, exist_ok=True)
        evidence.write_text(f'# {title}\n# {first_line(body)}\n# {stamp:%Y-%m-%d %H:%M:%S %z}\n\n{clean}', encoding='utf-8')
        shown = f'bash deployment/pit/{[a[3] for a in ACTIONS if a[1] == slug][0]}' if kind == 'script' else first_line(body)
        png = args.out / 'screens' / f'{name}.png'
        render_png(png, f'{args.user}@{hostname}: ~', shown, clean,
                   f'{title}  |  {args.host}  |  {stamp:%Y-%m-%d %H:%M:%S %z}')
        status = 'ok' if code == 0 else f'exit {code}'
        failures += code != 0
        manifest.append({'task': task, 'slug': slug, 'title': title, 'kind': kind, 'status': status,
                         'png': str(png.relative_to(args.out)), 'text': str(evidence.relative_to(args.out)),
                         'captured': stamp.isoformat()})
        print(f'{status:8} {name}')
    (args.out / 'manifest.json').write_text(json.dumps(manifest, indent=2), encoding='utf-8')
    print(f'\n{len(manifest)} captured, {failures} with non-zero exit. Output: {args.out}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
