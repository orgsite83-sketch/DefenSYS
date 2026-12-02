#!/usr/bin/env bash
# IT412 PIT - Task 6: backup + SAFE restore demo. Run as defensys on the server.
# Restores ONLY into the scratch database `defensys_pit_restore`; the live
# database `defensys_db` is only read (pg_dump, row counts).
set -uo pipefail
APP=/opt/defensys
BK=/var/backups/defensys
SCRATCH=defensys_pit_restore          # hard-coded scratch name, never the live DB

echo "### 1. What needs backing up"
printf '%-34s %s\n' "PostgreSQL database (defensys_db)" "$(sudo -u postgres psql -Atc "select pg_size_pretty(pg_database_size('defensys_db'))")"
printf '%-34s %s\n' "Uploaded files (backend/media)" "$(du -sh $APP/backend/media 2>/dev/null | cut -f1)"
printf '%-34s %s\n' "App config (.env, nginx, systemd)" "secrets file + 3 config files"

echo; echo "### 2. Run the project's existing backup script"
$APP/backend/venv/bin/python $APP/deployment/backup/backup_db.py 2>&1 | grep -v '^$' | sed -E 's#(/var/backups/defensys/)#\1#'

echo; echo "### 3. Configuration backup (secrets file .env deliberately excluded)"
CFG="$BK/config_$(date +%F_%H%M).tgz"
sudo tar czf "$CFG" /etc/nginx/sites-available/defensys /etc/systemd/system/defensys.service /etc/systemd/system/defensys-ws.service 2>/dev/null
sudo chown defensys:defensys "$CFG"; chmod 600 "$CFG"

echo; echo "### 4. Backup files on disk"
ls -lh --time-style=long-iso "$BK" | sed 1d | awk '{print $5, $6, $7, $8}'
LATEST=$(ls -1t $BK/defensys_db_*.dump | head -1)

echo; echo "### 5. Verify the archive is readable (table of contents)"
pg_restore --list "$LATEST" | sed -n 1,6p
echo "... $(pg_restore --list "$LATEST" | grep -c 'TABLE DATA') table-data entries"

echo; echo "### 6. Restore into a NON-PRODUCTION scratch database ($SCRATCH)"
sudo -u postgres psql -q -c "DROP DATABASE IF EXISTS $SCRATCH"
sudo -u postgres createdb -O defensys "$SCRATCH"
sudo -u postgres pg_restore --no-owner --role=defensys -d "$SCRATCH" < "$LATEST" 2>&1 | tail -3
echo "pg_restore exit status: ${PIPESTATUS[0]}"

echo; echo "### 7. Compare row counts: live vs restored"
for t in authentication_access_control_user academic_period_management_schoolyear \
         academic_period_management_semester student_teams_studentteam \
         repository_sectionprojectteam notifications_notification; do
  a=$(sudo -u postgres psql -d defensys_db -Atc "select count(*) from $t")
  b=$(sudo -u postgres psql -d "$SCRATCH" -Atc "select count(*) from $t")
  s=DIFF; [ "$a" = "$b" ] && s=MATCH
  printf '%-44s live=%-4s restored=%-4s %s\n' "$t" "$a" "$b" "$s"
done

echo; echo "### 8. Remove the scratch database; production untouched"
sudo -u postgres psql -q -c "DROP DATABASE $SCRATCH"
echo "databases now: $(sudo -u postgres psql -Atc "select string_agg(datname, ', ' order by datname) from pg_database where datname like 'defensys%'")"

echo; echo "### 9. Schedule nightly backups (cron, 02:00) - existing procedure from deployment/backup/README.md"
sudo touch /var/log/defensys_backup.log && sudo chown defensys:defensys /var/log/defensys_backup.log
( crontab -l 2>/dev/null | grep -v 'backup_db.py'; \
  echo "0 2 * * * $APP/backend/venv/bin/python $APP/deployment/backup/backup_db.py >> /var/log/defensys_backup.log 2>&1" ) | crontab -
crontab -l
