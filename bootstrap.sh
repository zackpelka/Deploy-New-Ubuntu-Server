#!/usr/bin/env bash
# ==============================================================================
# Ubuntu Server Bootstrap & Hardening Script
# Tested on: Ubuntu 22.04 / 24.04 / 26.04 LTS
# Usage: sudo bash harden-ubuntu.sh
# ==============================================================================

set -euo pipefail

# --- Configuration Variables ---
ADMIN_USER="snowdene"
ADMIN_FULL_NAME="Edward Snowden"
SSH_PORT="22"

# --- Pre-flight Checks ---
if [[ "${EUID}" -ne 0 ]]; then
  echo "❌ Please run this script as root (e.g., sudo bash $0)"
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

echo "🚀 Starting Ubuntu Server setup and hardening..."

# 1. Update System & Install Core Packages
echo "📦 Updating package lists and installing base tools..."
apt-get update -y
apt-get upgrade -y
apt-get install -y \
  ufw \
  fail2ban \
  vim \
  git \
  python3 \
  python3-pip \
  python3-venv \
  curl \
  wget \
  htop \
  tmux \
  ca-certificates \
  gnupg \
  lsb-release

# Install rkhunter without pulling in Postfix/mail daemons
apt-get install -y --no-install-recommends rkhunter

# 2. Create Admin User & Add to Sudoers
echo "👤 Configuring admin user: ${ADMIN_FULL_NAME} (${ADMIN_USER})..."
if ! id "${ADMIN_USER}" &>/dev/null; then
  adduser --disabled-password --gecos "${ADMIN_FULL_NAME},,," "${ADMIN_USER}"
  echo "⚠️  User '${ADMIN_USER}' created without a password."
  echo "👉 Run 'sudo passwd ${ADMIN_USER}' after this script finishes to set a password."
else
  usermod -c "${ADMIN_FULL_NAME}" "${ADMIN_USER}"
  echo "ℹ️  User '${ADMIN_USER}' already exists; updated GECOS name."
fi

usermod -aG sudo "${ADMIN_USER}"

# Prepare SSH directory for the new admin user
mkdir -p "/home/${ADMIN_USER}/.ssh"
chmod 700 "/home/${ADMIN_USER}/.ssh"
touch "/home/${ADMIN_USER}/.ssh/authorized_keys"
chmod 600 "/home/${ADMIN_USER}/.ssh/authorized_keys"
chown -R "${ADMIN_USER}:${ADMIN_USER}" "/home/${ADMIN_USER}/.ssh"

# 3. Configure UFW (Uncomplicated Firewall)
echo "🔥 Configuring UFW firewall..."
ufw default deny incoming
ufw default allow outgoing
ufw allow "${SSH_PORT}/tcp" comment 'Allow SSH'
ufw --force enable

# 4. Configure Fail2Ban (systemd backend for modern Ubuntu)
echo "🛡️ Configuring Fail2Ban..."
cat <<EOF > /etc/fail2ban/jail.local
[DEFAULT]
bantime  = 1h
findtime = 10m
maxretry = 3
backend  = systemd

[sshd]
enabled  = true
port     = ${SSH_PORT}
mode     = aggressive
EOF

systemctl enable fail2ban
systemctl restart fail2ban

# 5. Harden SSH (Enforces SSHv2 natively & restricts weak settings)
echo "🔐 Hardening SSH configuration..."
# Note: Modern OpenSSH only supports SSHv2; legacy 'Protocol 2' keyword is deprecated.
cat <<EOF > /etc/ssh/sshd_config.d/99-hardening.conf
Port ${SSH_PORT}
PermitRootLogin no
PermitEmptyPasswords no
MaxAuthTries 3
MaxSessions 5
ClientAliveInterval 300
ClientAliveCountMax 2
X11Forwarding no
AllowAgentForwarding no
AllowTcpForwarding no
PubkeyAuthentication yes
# IMPORTANT: Set PasswordAuthentication to 'no' AFTER adding your SSH key to ~/.ssh/authorized_keys
PasswordAuthentication yes
EOF

# Validate SSH config before reloading
sshd -t
systemctl reload ssh || systemctl reload sshd

# 6. Configure rkhunter & @reboot Warning-Only Cron Job
echo "🔍 Configuring rkhunter..."
# Update mirror/webcmd settings in /etc/rkhunter.conf so --update works on Ubuntu
sed -i 's|^UPDATE_MIRRORS=0|UPDATE_MIRRORS=1|' /etc/rkhunter.conf
sed -i 's|^MIRRORS_MODE=1|MIRRORS_MODE=0|' /etc/rkhunter.conf
sed -i 's|^WEB_CMD="/bin/false"|WEB_CMD=""|' /etc/rkhunter.conf

# Automatically refresh rkhunter file properties after apt upgrades
if [[ -f /etc/default/rkhunter ]]; then
  sed -i 's|^APT_AUTOGEN=.*|APT_AUTOGEN="true"|' /etc/default/rkhunter
fi

rkhunter --update || true
rkhunter --propupd

# Add @reboot cron job for rkhunter (reports warnings/major issues only)
cat <<'EOF' > /etc/cron.d/rkhunter-reboot
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
@reboot root sleep 60 && /usr/bin/rkhunter --update --cronjob --report-warnings-only > /var/log/rkhunter-reboot.log 2>&1
EOF
chmod 644 /etc/cron.d/rkhunter-reboot

# 7. Weekly System Update Cron Job (Every Sunday at 3:00 AM)
echo "⏰ Scheduling weekly automated system updates..."
cat <<'EOF' > /etc/cron.d/weekly-system-update
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 3 * * 0 root apt-get update -y && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y && apt-get autoremove -y >> /var/log/weekly-upgrade.log 2>&1
EOF
chmod 644 /etc/cron.d/weekly-system-update

# 8. Kernel & Network Hardening (sysctl)
echo "🧠 Applying kernel network hardening..."
cat <<EOF > /etc/sysctl.d/99-security-hardening.conf
# Prevent IP spoofing
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1

# Ignore ICMP broadcast requests & bogus errors
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.icmp_ignore_bogus_error_responses = 1

# Disable ICMP redirects
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0

# Disable source packet routing
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv6.conf.default.accept_source_route = 0

# Enable TCP SYN Cookies (SYN flood protection)
net.ipv4.tcp_syncookies = 1

# Restrict kernel pointer & dmesg exposure
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
EOF

sysctl --system > /dev/null

echo "✅ Server setup and hardening complete!"
echo "----------------------------------------------------------------"
echo "Next steps:"
echo "  1. Set a password for ${ADMIN_USER}:  sudo passwd ${ADMIN_USER}"
echo "  2. Copy your SSH public key to:       /home/${ADMIN_USER}/.ssh/authorized_keys"
echo "  3. Disable SSH password login in:     /etc/ssh/sshd_config.d/99-hardening.conf"
echo "  4. Check reboot rootkit warnings in:  /var/log/rkhunter-reboot.log"
echo "----------------------------------------------------------------"
