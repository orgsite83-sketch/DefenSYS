#!/usr/bin/env bash
# IT412 PIT - step 3: deploy the Django backend. Run as the defensys user.
# Usage: 03_deploy_backend.sh <hostname> <public-ip>
# Expects /tmp/defensys_src.tar.gz (git archive of backend/ and deployment/).
# All secrets are generated HERE and stored only in ~/.pit_credentials (mode 600)
# and /opt/defensys/backend/.env (mode 600). Nothing secret is printed.
set -euo pipefail
HOST="${1:?hostname}"; IP="${2:?public ip}"
APP=/opt/defensys
CRED="$HOME/.pit_credentials"

echo "== extract source =="
tar -xzf /tmp/defensys_src.tar.gz -C "$APP"

echo "== generate secrets (once) =="
if [ ! -f "$CRED" ]; then
  umask 077
  gen() { python3 -c "import secrets;print(secrets.token_urlsafe($1))"; }
  {
    echo "DB_PW=$(gen 24)"
    echo "SECRET_KEY=$(gen 64)"
    echo "ADMIN_PW=$(gen 14)"
    echo "SEED_PW=$(gen 14)"
  } > "$CRED"
fi
chmod 600 "$CRED"
# shellcheck disable=SC1090
source "$CRED"

echo "== postgres role + database (least privilege, owns only defensys_db) =="
sudo -u postgres psql -v ON_ERROR_STOP=1 -q <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'defensys') THEN
    CREATE ROLE defensys LOGIN PASSWORD '${DB_PW}' NOSUPERUSER NOCREATEDB NOCREATEROLE;
  ELSE
    ALTER ROLE defensys WITH PASSWORD '${DB_PW}';
  END IF;
END \$\$;
SELECT 'CREATE DATABASE defensys_db OWNER defensys'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'defensys_db')\gexec
SQL

echo "== backend .env =="
umask 077
cat > "$APP/backend/.env" <<EOF
DJANGO_SECRET_KEY="${SECRET_KEY}"
DJANGO_DEBUG=False
DJANGO_ALLOWED_HOSTS=${HOST},${IP}
DJANGO_CSRF_TRUSTED_ORIGINS=https://${HOST}
POSTGRES_DB=defensys_db
POSTGRES_USER=defensys
POSTGRES_PASSWORD="${DB_PW}"
POSTGRES_HOST=localhost
POSTGRES_PORT=5432
DJANGO_TEST_USE_POSTGRES=False
REDIS_URL=redis://127.0.0.1:6379/0
DJANGO_TRUSTED_PROXY_COUNT=1
FRONTEND_URL=https://${HOST}
DEFENSYS_BACKUP_DIR=/var/backups/defensys
DEFENSYS_BACKUP_RETENTION_DAYS=7
EOF
chmod 600 "$APP/backend/.env"

echo "== virtualenv + dependencies =="
cd "$APP/backend"
[ -d venv ] || python3 -m venv venv
./venv/bin/pip install --quiet --upgrade pip
./venv/bin/pip install --quiet -r requirements.txt

echo "== django checks / migrate / static =="
./venv/bin/python manage.py check --deploy || true   # warnings are recorded as evidence
./venv/bin/python manage.py migrate --noinput
./venv/bin/python manage.py collectstatic --noinput | tail -1
echo "== backend deployed =="
