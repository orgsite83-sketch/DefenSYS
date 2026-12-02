#!/usr/bin/env bash
# IT412 PIT - Task 3: database connection + database-dependent operations.
# Secrets are read server-side from ~/.pit_credentials and never printed.
# The login performs a real DB write (Django updates the user's last_login).
set -uo pipefail
APP=/opt/defensys/backend
# shellcheck disable=SC1090
source "$HOME/.pit_credentials"
psqlq() { sudo -u postgres psql -d defensys_db -Atc "$1"; }

echo "### A. Connection configuration (.env, secrets masked)"
grep -E '^(POSTGRES_DB|POSTGRES_USER|POSTGRES_HOST|POSTGRES_PORT)=' $APP/.env
echo "POSTGRES_PASSWORD=********  (file mode $(stat -c %a $APP/.env), owner $(stat -c %U $APP/.env))"

echo; echo "### B. Django -> PostgreSQL connectivity (through the ORM)"
cd $APP && ./venv/bin/python manage.py shell -c "
from django.db import connection as c
cur = c.cursor(); cur.execute('select current_user, current_database(), inet_server_addr()')
u, d, a = cur.fetchone()
print('engine  :', c.settings_dict['ENGINE'])
print('host    :', c.settings_dict['HOST'], ' port:', c.settings_dict['PORT'])
print('session : user=%s database=%s server_addr=%s' % (u, d, a))
cur.execute('show server_version'); print('version : PostgreSQL', cur.fetchone()[0])
" 2>&1 | tail -6

echo; echo "### C. Role privileges (least privilege: not a superuser)"
sudo -u postgres psql -Atc "select rolname, 'superuser='||rolsuper, 'createdb='||rolcreatedb, 'createrole='||rolcreaterole from pg_roles where rolname='defensys'"

echo; echo "### D. Database-dependent operations through the application API"
echo "Before: admin last_login = $(psqlq "select coalesce(last_login::text,'never') from authentication_access_control_user where username='admin'")"
cd $APP && PIT_PW="$ADMIN_PW" ./venv/bin/python - <<'PY'
import os, requests
base = "https://defensys.site/api"
r = requests.post(f"{base}/login/", json={"username": "admin", "password": os.environ["PIT_PW"]}, timeout=30)
print(f"WRITE  POST /api/login/  -> HTTP {r.status_code}  (token issued: {'access' in r.json() if r.ok else False})")
if r.ok:
    h = {"Authorization": "Bearer " + r.json()["access"]}
    # Each endpoint wraps its list under a named key.
    for path, key in (("/users/", "users"), ("/academic-periods/", "school_years"), ("/teams/", "teams")):
        q = requests.get(base + path, headers=h, timeout=30)
        n = len(q.json()[key]) if q.ok else "?"
        print(f"READ   GET  /api{path:<20} -> HTTP {q.status_code}  {key}: {n}")
PY
echo "After : admin last_login = $(psqlq "select coalesce(last_login::text,'never') from authentication_access_control_user where username='admin'")"

echo; echo "### E. Same data, read directly from PostgreSQL"
psqlq "select 'users='||(select count(*) from authentication_access_control_user)||'  school_years='||(select count(*) from academic_period_management_schoolyear)||'  semesters='||(select count(*) from academic_period_management_semester)||'  teams(all semesters)='||(select count(*) from student_teams_studentteam)"
echo "(the API lists teams of the ACTIVE semester only, so its team count is lower by design)"
