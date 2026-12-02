#!/usr/bin/env bash
# IT412 PIT - Task 5: controlled troubleshooting demo on the TEMPORARY demo server.
# Simulates "502 Bad Gateway" by stopping Gunicorn for a few seconds, then diagnoses
# and fixes it using the documented procedure. The trap guarantees recovery.
set -uo pipefail
trap 'sudo systemctl start defensys' EXIT
URL=https://defensys.site/api/health/
code() { curl -s -o /dev/null -w '%{http_code}' "$URL"; }

echo "### 1. Baseline"
echo "GET $URL -> HTTP $(code)"
echo "defensys.service: $(systemctl is-active defensys)"

echo; echo "### 2. Simulated failure: sudo systemctl stop defensys"
sudo systemctl stop defensys; sleep 2
echo "GET $URL -> HTTP $(code)   <- users now see 502 Bad Gateway"

echo; echo "### 3. Diagnose (symptom -> service -> port -> logs)"
echo "\$ systemctl is-active defensys"; systemctl is-active defensys
echo "\$ sudo ss -tlnp | grep ':8000'  (is Gunicorn listening?)"
sudo ss -tlnp | grep ':8000' || echo "(nothing listening on 127.0.0.1:8000)"
echo "\$ sudo tail -n 2 /var/log/nginx/error.log  (what nginx saw)"
sudo tail -n 2 /var/log/nginx/error.log | cut -c1-200
echo "\$ journalctl -u defensys -n 3 --no-pager  (why the service stopped)"
sudo journalctl -u defensys -n 3 --no-pager | cut -c1-160

echo; echo "### 4. Fix: sudo systemctl start defensys"
sudo systemctl start defensys; sleep 4

echo; echo "### 5. Verify"
echo "defensys.service: $(systemctl is-active defensys)"
echo "GET $URL -> HTTP $(code)"
curl -s "$URL"; echo
