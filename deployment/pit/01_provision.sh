#!/usr/bin/env bash
# IT412 PIT - step 1: provision and harden a fresh Ubuntu 24.04 VPS.
# Run once as root. Idempotent where practical. Does NOT touch sshd settings:
# lock-down happens in 02_lockdown_ssh.sh after the defensys login is verified.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo "== timezone =="
timedatectl set-timezone Asia/Manila

echo "== packages =="
apt-get update -y
apt-get -y -o Dpkg::Options::=--force-confold upgrade
apt-get install -y nginx postgresql postgresql-contrib redis-server \
  python3-venv python3-dev python3-pip build-essential libpq-dev \
  certbot python3-certbot-nginx ufw fail2ban unattended-upgrades \
  git curl unzip rsync htop

echo "== swap (2G) =="
if ! swapon --show | grep -q '^/swapfile'; then
  fallocate -l 2G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
sysctl -w vm.swappiness=10 >/dev/null
echo 'vm.swappiness=10' > /etc/sysctl.d/99-defensys.conf

echo "== defensys admin/service user =="
if ! id defensys >/dev/null 2>&1; then
  adduser --disabled-password --gecos "" defensys
fi
usermod -aG sudo defensys
install -d -m 700 -o defensys -g defensys /home/defensys/.ssh
cp /root/.ssh/authorized_keys /home/defensys/.ssh/authorized_keys
chown defensys:defensys /home/defensys/.ssh/authorized_keys
chmod 600 /home/defensys/.ssh/authorized_keys
# Key-only admin; passwordless sudo is a deliberate trade-off for this
# temporary deployment (documented as an improvement in the report).
echo 'defensys ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-defensys
chmod 440 /etc/sudoers.d/90-defensys
visudo -cf /etc/sudoers.d/90-defensys

install -d -o defensys -g defensys /opt/defensys /var/backups/defensys

echo "== firewall =="
ufw --force reset >/dev/null
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

echo "== redis: loopback only =="
sed -i 's/^#\? *bind .*/bind 127.0.0.1 -::1/' /etc/redis/redis.conf
systemctl enable --now redis-server
systemctl restart redis-server

echo "== postgresql: loopback only (default), enable =="
systemctl enable --now postgresql

echo "== fail2ban (sshd jail) =="
cat > /etc/fail2ban/jail.d/defensys.local <<'EOF'
[sshd]
enabled = true
maxretry = 5
findtime = 10m
bantime = 1h
EOF
systemctl enable --now fail2ban
systemctl restart fail2ban

echo "== unattended security updates =="
dpkg-reconfigure -f noninteractive unattended-upgrades

echo "== done =="
systemctl is-active nginx postgresql redis-server fail2ban
ufw status verbose
[ -f /var/run/reboot-required ] && echo "REBOOT REQUIRED" || echo "no reboot required"
