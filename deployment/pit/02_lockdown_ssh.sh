#!/usr/bin/env bash
# IT412 PIT - step 2: SSH hardening. Run as the defensys admin via sudo, ONLY
# after confirming `ssh defensys@host` works with a key (lockout guard).
#
# Lesson learned: the Kamatera Ubuntu image's /etc/ssh/sshd_config has NO
# `Include sshd_config.d/*.conf` line and sets PermitRootLogin/PasswordAuthentication
# itself, so a drop-in file is silently ignored. sshd uses the FIRST value it
# sees, so the hardened block is placed at the very top of the main file
# (before any Match block). Always confirm with `sshd -T`.
set -euo pipefail

CONF=/etc/ssh/sshd_config
BACKUP=/etc/ssh/sshd_config.pre-hardening
MARK="# --- DefenSYS PIT hardening (first value wins) ---"

rm -f /etc/ssh/sshd_config.d/00-defensys-hardening.conf   # ineffective on this image
[ -f "$BACKUP" ] || cp -p "$CONF" "$BACKUP"

if ! grep -qF "$MARK" "$CONF"; then
  {
    echo "$MARK"
    echo "PermitRootLogin no"
    echo "PasswordAuthentication no"
    echo "KbdInteractiveAuthentication no"
    echo "PubkeyAuthentication yes"
    echo "MaxAuthTries 3"
    echo "LoginGraceTime 30"
    echo "X11Forwarding no"
    echo "# --- end DefenSYS hardening ---"
    echo
    cat "$BACKUP"
  } > "$CONF.new"
  chmod 644 "$CONF.new"
  mv "$CONF.new" "$CONF"
fi

sshd -t                      # refuse to reload on a bad config
systemctl reload ssh
sshd -T | grep -E '^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|maxauthtries|pubkeyauthentication|x11forwarding) '
