#!/usr/bin/env bash
# IT412 PIT - step 4: demo data, systemd services, nginx (HTTP). Run as defensys.
# Usage: 04_services_seed_nginx.sh <hostname>
set -euo pipefail
HOST="${1:?hostname}"
APP=/opt/defensys
CRED="$HOME/.pit_credentials"
# shellcheck disable=SC1090
source "$CRED"
cd "$APP/backend"
PY=./venv/bin/python

echo "== bootstrap admin + synthetic demo data =="
DJANGO_SUPERUSER_USERNAME=admin DJANGO_SUPERUSER_EMAIL=admin@defensys.local \
  DJANGO_SUPERUSER_PASSWORD="$ADMIN_PW" $PY manage.py create_admin
# NOTE: `seed_defense_stages` is test-only now ("Stage fixtures are test-only") and
# directives/deploy.md section 6 is out of date on this; stages are configured in the app UI.
# Seeder default password is 'student123' -> override with a random one (public server).
DEFENSYS_DEV_STUDENT_PASSWORD="$SEED_PW" $PY manage.py seed_student_progression 2>&1 | tail -5

echo "== systemd units =="
sudo cp "$APP/deployment/systemd/defensys.service" /etc/systemd/system/defensys.service
sudo cp "$APP/deployment/systemd/defensys-ws.service" /etc/systemd/system/defensys-ws.service
sudo systemctl daemon-reload
sudo systemctl enable --now defensys defensys-ws

echo "== web root + nginx =="
sudo install -d -o defensys -g defensys -m 755 /var/www/defensys /var/www/defensys-releases
[ -f /var/www/defensys/index.html ] || echo '<h1>DefenSYS - frontend not yet deployed</h1>' > /var/www/defensys/index.html
sudo sed "s/server_name .*/server_name ${HOST};/" "$APP/deployment/nginx/defensys.conf" \
  | sudo tee /etc/nginx/sites-available/defensys >/dev/null
sudo ln -sf /etc/nginx/sites-available/defensys /etc/nginx/sites-enabled/defensys
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t
sudo systemctl reload nginx

echo "== quick checks =="
systemctl is-active defensys defensys-ws nginx
sleep 3
curl -s -o /dev/null -w "gunicorn health (X-Forwarded-Proto https): %{http_code}\n" \
  -H "Host: ${HOST}" -H "X-Forwarded-Proto: https" http://127.0.0.1:8000/api/health/
