#!/usr/bin/env bash
set -euo pipefail
debug=0  # 0 logs failures and the final summary; 1 also logs commands and output.
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/common.sh"

if [[ ${1:-} == --help ]]; then
  printf 'Usage: sudo bash bootstrap.sh ADMIN_CIDR ADMIN_USER\n'
  exit 0
fi
[[ $# -eq 2 ]] || die "Usage: sudo bash bootstrap.sh ADMIN_CIDR ADMIN_USER"
require_root
start_bootstrap_log
[[ -r $(dirname -- "${BASH_SOURCE[0]}")/lib/terminal-idle.py &&
   -r $(dirname -- "${BASH_SOURCE[0]}")/lib/log-archive.py ]] \
  || die "Missing a provisioning helper in lib/. Run bootstrap from the complete repository checkout."
require_commands apt-get dpkg-query
require_systemd
[[ -r /etc/os-release ]] || die "Cannot identify the operating system."
source /etc/os-release
case " ${ID:-} ${ID_LIKE:-} " in
  *' debian '*|*' ubuntu '*|*' raspbian '*) ;;
  *) die "Bootstrap requires Debian, Ubuntu, Raspberry Pi OS, or a Debian-family distribution." ;;
esac
admin_cidr=$1
admin_user=$2
[[ $admin_user =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ && $admin_user != root ]] \
  || die "Specify an existing non-root SSH admin user."
admin_home=$(getent passwd "$admin_user" | cut -d: -f6)
[[ -n $admin_home ]] || die "The SSH administrator account $admin_user does not exist."
if [[ ! -s $admin_home/.ssh/authorized_keys ]]; then
  require_commands passwd
  if ! password_status=$(LC_ALL=C passwd -S "$admin_user"); then
    die "Could not verify password status for $admin_user."
  fi
  read -r _ password_state _ <<< "$password_status"
  [[ $password_state == P ]] \
    || die "Set a usable password or install an SSH public key for $admin_user before continuing."
fi

hostname_warning='' hostname_success='' hostname_reset='' check_failure=''
if [[ -t ${bootstrap_terminal_fd:-1} && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
  hostname_warning=$'\033[1;33m'
  hostname_success=$'\033[1;32m'
  check_failure=$'\033[1;31m'
  hostname_reset=$'\033[0m'
fi

check_passed() {
  printf '%s[PASS] %s%s\n' "$hostname_success" "$1" "$hostname_reset"
}

check_failed() {
  bootstrap_error=$1
  printf '%s[FAIL] %s%s\n' "$check_failure" "$1" "$hostname_reset" >&2
  printf '%sBootstrap stopped. This machine requires working internet access and all preflight checks must pass. Remaining checks and provisioning steps were skipped.%s\n' \
    "$check_failure" "$hostname_reset" >&2
  exit 1
}

export DEBIAN_FRONTEND=noninteractive
printf '\n%s%s%s\n' "$hostname_warning" 'Welcome! Let’s check this server’s network before setup.' "$hostname_reset"
printf '%s\n\n' 'We’ll check APT repositories and available updates, ping google.com, and confirm time synchronization.'
printf '%s\n' '[1/3] Checking APT repositories and available updates...'
apt-get -o APT::Update::Error-Mode=any update \
  || check_failed 'APT could not refresh all configured repositories.'
if apt_plan=$(LC_ALL=C apt-get --simulate upgrade 2>&1); then
  check_passed 'APT repository access and available-update check.'
  printf '%s\n' "$apt_plan" | awk '/^[0-9]+ upgraded,/ { print }'
else
  printf '%s\n' "$apt_plan" >&2
  check_failed 'APT could not check for available package updates.'
fi

printf '\n%s\n' '[2/3] Pinging google.com...'
if ! command -v ping >/dev/null; then
  install_missing_packages iputils-ping \
    || check_failed 'Google ping could not be tested because iputils-ping could not be installed.'
fi
timeout 8s ping -c 1 -W 3 google.com \
  || check_failed 'google.com did not answer ICMP. Verify DNS and that outbound ping is permitted.'
check_passed 'Google ping (google.com).'

printf '\n%s\n' '[3/3] Configuring the time service and checking NTP...'
if command -v chronyc >/dev/null &&
   [[ $(systemctl show --property=LoadState --value chrony.service) == loaded ]]; then
  printf '%s\n' 'Chrony is installed. Checking synchronization with its configured time sources.'
  systemctl enable chrony.service && systemctl restart chrony.service \
    || check_failed 'The existing Chrony service could not be enabled or restarted.'
  printf '%s\n' 'Waiting up to 60 seconds for Chrony time synchronization...'
  timeout 60s chronyc waitsync 12 0 0 5 \
    || check_failed 'Chrony did not synchronize within 60 seconds. Check its configured sources and network access.'
else
  # A newly touched marker proves that timesyncd synchronized after restarting.
  install_missing_packages systemd-timesyncd \
    || check_failed 'NTP prerequisite systemd-timesyncd could not be installed.'
  install -d -m 0755 /etc/systemd/timesyncd.conf.d \
    || check_failed 'The NTP configuration directory could not be created.'
  ntp_config=/etc/systemd/timesyncd.conf.d/60-deploy-server.conf
  ntp_settings=$'[Time]\nNTP=\nNTP=time.nist.gov 0.debian.pool.ntp.org'
  if ! cmp -s -- "$ntp_config" <(printf '%s\n' "$ntp_settings"); then
    write_config "$ntp_config" 0644 <<< "$ntp_settings" \
      || check_failed 'The NTP configuration could not be written.'
  fi
  ntp_marker=/run/systemd/timesync/synchronized
  previous_sync=$(stat -c '%y' "$ntp_marker" 2>/dev/null || true)
  systemctl enable systemd-timesyncd.service && systemctl restart systemd-timesyncd.service \
    || check_failed 'systemd-timesyncd could not be enabled or restarted.'
  ntp_timeout=60
  bar_width=24
  bar_fill='########################'
  bar_empty='------------------------'
  show_countdown=false
  if [[ -t ${bootstrap_terminal_fd:-1} && ${TERM:-dumb} != dumb ]]; then
    show_countdown=true
  else
    printf 'Waiting up to %d seconds for a fresh NTP sync.\n' "$ntp_timeout"
  fi

  current_sync=''
  SECONDS=0
  while :; do
    current_sync=$(stat -c '%y' "$ntp_marker" 2>/dev/null || true)
    elapsed=$SECONDS
    if $show_countdown; then
      remaining=$(( ntp_timeout - (elapsed < ntp_timeout ? elapsed : ntp_timeout) ))
      filled=$(( (ntp_timeout - remaining) * bar_width / ntp_timeout ))
      printf '\r%sNTP sync [%s%s] %2ds left%s' "$hostname_warning" \
        "${bar_fill:0:filled}" "${bar_empty:filled}" "$remaining" "$hostname_reset"
    fi
    if [[ -n $current_sync && $current_sync != "$previous_sync" ]] || (( elapsed >= ntp_timeout )); then
      break
    fi
    sleep 1
  done
  if $show_countdown; then printf '\n'; fi
  [[ -n $current_sync && $current_sync != "$previous_sync" ]] \
    || check_failed 'NTP did not synchronize within 60 seconds. Verify DNS and outbound UDP port 123.'
fi
check_passed 'NTP synchronized after the time service restarted.'
printf '%s%s%s\n\n' "$hostname_success" 'All network preflight checks passed. Continuing bootstrap.' "$hostname_reset"

install_missing_packages openssh-server ufw iproute2 bind9-dnsutils python3 python3-pip ca-certificates procps hostname sudo vim git tmux htop ripgrep jq ncdu \
  fail2ban python3-systemd rsyslog logrotate
require_commands sshd ufw python3
require_cidr "$admin_cidr"

# Enable only a security repository that is present in the machine's APT metadata.
security_origin=''
security_label=''
case ${ID:-} in
  debian|raspbian) security_origin=Debian; security_label=Debian-Security ;;
  ubuntu) security_origin=Ubuntu ;;
esac
security_codename=${VERSION_CODENAME:-}
if [[ -n $security_origin && $security_codename =~ ^[a-z][a-z0-9-]*$ ]] &&
   LC_ALL=C apt-cache policy | awk -v origin="$security_origin" -v label="$security_label" -v release="$security_codename" '
     /^[[:space:]]+release / {
       sub(/^[[:space:]]+release /, "")
       n = split($0, entries, ",")
       for (key in fields) delete fields[key]
       for (i = 1; i <= n; i++) {
         equals = index(entries[i], "=")
         if (equals) fields[substr(entries[i], 1, equals - 1)] = substr(entries[i], equals + 1)
       }
       if (fields["o"] == origin &&
           (label == "" || fields["l"] == label) &&
           (fields["n"] == release "-security" || (label != "" && fields["n"] == release))) {
         found = 1
       }
     }
     END { exit !found }
   '; then
  install_missing_packages unattended-upgrades
  if [[ $security_origin == Debian ]]; then
    security_patterns=$(printf '    "origin=Debian,label=Debian-Security,codename=%s";\n' \
      "$security_codename-security" "$security_codename")
  else
    security_patterns=$(printf '    "origin=Ubuntu,codename=%s-security";\n' "$security_codename")
  fi
  write_config /etc/apt/apt.conf.d/99zz-deploy-security-updates 0644 <<APT_SECURITY
#clear Unattended-Upgrade::Allowed-Origins;
#clear Unattended-Upgrade::Origins-Pattern;
Unattended-Upgrade::Origins-Pattern {
$security_patterns
};
Unattended-Upgrade::Automatic-Reboot "false";
APT_SECURITY
  if ! security_plan=$(unattended-upgrade --dry-run --debug 2>&1); then
    printf '%s\n' "$security_plan" >&2
    die "Automatic security updates did not pass the dry run."
  fi
  write_config /etc/apt/apt.conf.d/99zz-deploy-periodic-updates 0644 <<'APT_PERIODIC'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT_PERIODIC
  systemctl enable --now apt-daily.timer apt-daily-upgrade.timer
  printf '%s\n' "Automatic security updates enabled for $security_origin $security_codename. Automatic reboots are disabled."
else
  printf '%s\n' 'Warning: no supported security repository was found in APT. Bootstrap skipped enabling automatic security updates.' >&2
fi

current_hostname=$(hostname)
printf 'Current hostname  %s\n' "$current_hostname"
if [[ -t 0 ]]; then
  printf '%sIMPORTANT: A hostname change takes effect immediately and persists after reboot.%s\n' \
    "$hostname_warning" "$hostname_reset"
  printf '%sChange the hostname? [y/N]%s ' "$hostname_warning" "$hostname_reset"
  if read -r change_hostname &&
     [[ ${change_hostname,,} == y || ${change_hostname,,} == yes ]]; then
    read -r -p 'New hostname (one label, e.g. debian-server): ' new_hostname \
      || die "No hostname entered."
    [[ $new_hostname =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] \
      || die "Use 1–63 letters, digits, or hyphens, with no leading or trailing hyphen."
    new_hostname=${new_hostname,,}
    if [[ $new_hostname != "$current_hostname" ]]; then
      hostnamectl set-hostname "$new_hostname"
      [[ $(hostname) == "$new_hostname" ]] || die "The running hostname did not update."
      printf '%sHostname changed from %s to %s.%s\n' \
        "$hostname_success" "$current_hostname" "$new_hostname" "$hostname_reset"
    fi
  fi
fi

if [[ -t 0 ]]; then
  printf '%s\n' 'Optional local administrator: snowdene (root, wheel, sudo).'
  printf '%s\n' 'Selecting yes sets a temporary password, including for an existing local snowdene account.'
  if read -r -p 'Configure snowdene now? [y/N] ' configure_snowdene &&
     [[ ${configure_snowdene,,} == y || ${configure_snowdene,,} == yes ]]; then
    require_commands getent useradd groupadd usermod passwd chage
    snowdene_entry=$(getent -s files passwd snowdene || true)
    if [[ -n $snowdene_entry ]]; then
      IFS=: read -r _ _ snowdene_uid _ <<< "$snowdene_entry"
      [[ $snowdene_uid != 0 ]] || die "Refusing to change credentials for a UID 0 account."
    elif getent passwd snowdene >/dev/null; then
      die "The name snowdene already belongs to a non-local account."
    else
      useradd --create-home --shell /bin/bash snowdene
    fi
    getent group wheel >/dev/null || groupadd --system wheel
    printf '%s\n' 'Set the temporary password. snowdene must replace it at first login.'
    passwd snowdene || die "Could not set the temporary password for snowdene."
    chage --lastday 0 --maxdays -1 snowdene
    usermod --append --groups root,wheel,sudo snowdene
    id snowdene
    printf '%s\n' 'Local administrator snowdene is configured. Use the console for the first password change.'
  fi
fi

# Validate the current configuration and restrict this baseline to standard SSH.
install -d -m 0755 /run/sshd /etc/ssh/sshd_config.d
sshd -t
[[ $(sshd -T | grep '^port ') == 'port 22' ]] \
  || die "This baseline requires SSH on TCP port 22."
if [[ -n ${SSH_CONNECTION:-} ]]; then
  read -r peer _ _ port <<< "$SSH_CONNECTION"
  [[ $port == 22 ]] || die "The current SSH session is on a different port."
  python3 -c 'import ipaddress as i, sys; sys.exit(not (i.ip_address(sys.argv[1]) in i.ip_network(sys.argv[2])))' \
    "$peer" "$admin_cidr" || die "ADMIN_CIDR must include the current SSH client."
fi

banner=/etc/ssh/deploy-server-banner
if [[ ! -s $banner ]]; then
  write_config "$banner" 0644 <<'NOTICE'
AUTHORIZED USE ONLY

All login attempts are logged. Unauthorized access is prohibited.
Repeated failed attempts may result in a temporary block.
NOTICE
fi

config=/etc/ssh/sshd_config.d/00-deploy-server.conf
backup=$(mktemp)
had_config=false
if [[ -e $config ]]; then
  cp -p -- "$config" "$backup"
  had_config=true
fi
trap 'status=$?; rm -f -- "$backup" || true; finish_bootstrap_log "$status"' EXIT
write_config "$config" 0644 <<'SSH'
PermitRootLogin no
LoginGraceTime 300
PasswordAuthentication yes
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AuthenticationMethods any
PermitEmptyPasswords no
X11Forwarding no
DisableForwarding yes
LogLevel VERBOSE
Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes128-ctr
KexAlgorithms sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group16-sha512
MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com
HostKeyAlgorithms ssh-ed25519,rsa-sha2-512,rsa-sha2-256
PubkeyAcceptedAlgorithms ssh-ed25519,rsa-sha2-512,rsa-sha2-256
Banner /etc/ssh/deploy-server-banner
SSH
if ! (
  set -e
  sshd -t || exit 1
  effective=$(sshd -T) || exit 1
  while read -r key value; do
    grep -Fqx -- "${key,,} $value" <<< "$effective" || exit 1
  done < "$config"
  systemctl enable --now ssh.service || exit 1
  systemctl reload ssh.service || exit 1
  systemctl is-active --quiet ssh.service || exit 1
  systemctl is-enabled --quiet ssh.service
); then
  if $had_config; then
    write_config "$config" 0644 < "$backup"
  else
    rm -f -- "$config"
  fi
  die "SSH configuration validation or service activation failed. The previous file was restored."
fi

# Apply the same authentication timeout to system console logins.
login_defs=/etc/login.defs
login_defs_updated=$(awk '
  $1 == "LOGIN_TIMEOUT" {
    if (!seen++) print "LOGIN_TIMEOUT 300"
    next
  }
  { print }
  END { if (!seen) print "LOGIN_TIMEOUT 300" }
' "$login_defs")
if ! cmp -s -- "$login_defs" <(printf '%s\n' "$login_defs_updated"); then
  write_config "$login_defs" "$(stat -c '%a' -- "$login_defs")" <<< "$login_defs_updated"
fi

ufw insert 1 allow in proto tcp from "$admin_cidr" to any port 22 comment 'Managed SSH'
ufw default deny incoming
ufw default deny routed
ufw default allow outgoing
ufw logging low
ufw --force enable
ufw status verbose

# Start the idle guard only for interactive Bash logins on a text terminal.
install -d -m 0755 /usr/local/lib/deploy-server
install -m 0644 -- "$(dirname -- "${BASH_SOURCE[0]}")/lib/terminal-idle.py" \
  /usr/local/lib/deploy-server/terminal-idle.py
write_config /etc/profile.d/10-deploy-terminal-idle.sh 0644 <<'IDLE_PROFILE'
if [ -n "${BASH_VERSION:-}" ] && [ -z "${DEPLOY_TERMINAL_IDLE_ACTIVE:-}" ]; then
    case $- in
        *i*)
            if [ -t 0 ] && [ -t 1 ] && shopt -q login_shell &&
               { [ -n "${SSH_TTY:-}" ] || { [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; }; }; then
                exec /usr/bin/python3 /usr/local/lib/deploy-server/terminal-idle.py
            fi
            ;;
    esac
fi
IDLE_PROFILE

# Keep machine-readable timestamps in a dedicated SSH log for local SIEM collectors.
write_config /etc/rsyslog.d/35-deploy-ssh-audit.conf 0644 <<'RSYSLOG'
if ($programname startswith 'sshd') then {
    action(type="omfile" file="/var/log/deploy-ssh-auth.log"
           fileCreateMode="0640" fileOwner="root" fileGroup="adm"
           template="RSYSLOG_FileFormat")
}
RSYSLOG

install -d -m 0755 /etc/fail2ban/fail2ban.d /etc/fail2ban/jail.d
write_config /etc/fail2ban/fail2ban.d/90-deploy-logging.local 0644 <<'FAIL2BAN'
[Definition]
loglevel = INFO
logtarget = /var/log/deploy-fail2ban.log
FAIL2BAN
write_config /etc/fail2ban/jail.d/90-deploy-sshd.local 0644 <<'JAIL'
[sshd]
enabled = true
backend = systemd
port = ssh
banaction = ufw[add="insert 1"]
maxretry = 5
findtime = 10m
bantime = 1h
JAIL

# Pre-create the files with collector-friendly permissions, without truncating them.
for audit_log in /var/log/deploy-ssh-auth.log /var/log/deploy-fail2ban.log; do
  [[ ! -L $audit_log && ( ! -e $audit_log || -f $audit_log ) ]] \
    || die "Expected a regular audit log file at $audit_log."
  if [[ ! -e $audit_log ]]; then
    install -o root -g adm -m 0640 /dev/null "$audit_log"
  fi
done

write_config /etc/logrotate.d/deploy-ssh-audit 0644 <<'ROTATE'
/var/log/deploy-ssh-auth.log {
    daily
    rotate -1
    dateext
    dateformat -%Y%m%d
    dateyesterday
    missingok
    notifempty
    nocompress
    create 0640 root adm
    postrotate
        /usr/bin/systemctl kill --signal=HUP rsyslog.service
    endscript
}

/var/log/deploy-fail2ban.log {
    daily
    rotate -1
    dateext
    dateformat -%Y%m%d
    dateyesterday
    missingok
    notifempty
    nocompress
    create 0640 root adm
    postrotate
        /usr/bin/fail2ban-client flushlogs >/dev/null
    endscript
}
/var/log/Initial_Bootstrap.log {
    daily
    rotate -1
    dateext
    dateformat -%Y%m%d
    dateyesterday
    missingok
    notifempty
    nocompress
    create
}
ROTATE

# Add the requested boot-time rootkit scan alongside the package schedule.
if [[ ! -x /usr/sbin/chkrootkit || ! -x /usr/sbin/cron ]]; then
  apt-get --no-remove --no-install-recommends --assume-yes install chkrootkit cron
fi
write_config /etc/cron.d/deploy-chkrootkit-boot 0644 <<'ROOTKIT_CRON'
@reboot root /usr/bin/systemd-cat -t chkrootkit-boot /usr/sbin/chkrootkit
ROOTKIT_CRON
install -d -m 0700 /var/log/deploy-archive
install -m 0644 -- "$(dirname -- "${BASH_SOURCE[0]}")/lib/log-archive.py" \
  /usr/local/lib/deploy-server/log-archive.py
write_config /etc/cron.d/deploy-log-archive 0644 <<'ARCHIVE_CRON'
17 4 * * * root /usr/bin/flock -n /run/deploy-log-archive.lock /usr/bin/systemd-cat -t deploy-log-archive /usr/bin/python3 /usr/local/lib/deploy-server/log-archive.py
ARCHIVE_CRON
systemctl enable --now cron.service

rsyslogd -N1
fail2ban-client -t
if ! rotation_plan=$(logrotate --debug /etc/logrotate.conf 2>&1); then
  printf '%s\n' "$rotation_plan" >&2
  die "The logrotate configuration did not pass validation."
fi
systemctl enable rsyslog.service fail2ban.service
systemctl restart rsyslog.service fail2ban.service
systemctl enable --now logrotate.timer
fail2ban-client status sshd

# Verify that events actually reach the local collection file.
audit_probe="bootstrap SSH audit pipeline check ($$, $(date -Is))"
logger -p authpriv.notice -t sshd-bootstrap -- "$audit_probe"
for (( audit_attempt = 1; audit_attempt <= 5; audit_attempt++ )); do
  if grep -Fq -- "$audit_probe" /var/log/deploy-ssh-auth.log; then break; fi
  sleep 1
done
grep -Fq -- "$audit_probe" /var/log/deploy-ssh-auth.log \
  || die 'rsyslog did not write the SSH audit test event. Check journald forwarding and rsyslog.'
printf '%s\n' 'SSH audit log: /var/log/deploy-ssh-auth.log' \
  'Fail2ban audit log: /var/log/deploy-fail2ban.log'
# Apply the shared interactive settings after any per-user Bash defaults.
write_config /etc/profile.d/90-deploy-bash-defaults.sh 0644 <<'BASH_DEFAULTS'
if [ -n "${BASH_VERSION:-}" ]; then
    case $- in
        *i*)
            alias ls='ls -l'
            if [ "${TERM:-dumb}" = dumb ] || [ "${NO_COLOR+x}" = x ]; then
                PS1='(\u@\h)-[\w]\n\$ '
            else
                PS1='\[\e[1;36m\]┌──(\[\e[1;34m\]\u㉿\h\[\e[1;36m\])-\[\e[1;37m\][\w]\n\[\e[1;36m\]└─\[\e[1;34m\]\$\[\e[0m\] '
            fi
            ;;
    esac
fi
BASH_DEFAULTS

bash_defaults='. /etc/profile.d/90-deploy-bash-defaults.sh # deploy-server Bash defaults'
if ! grep -Fqx -- "$bash_defaults" /etc/skel/.bashrc 2>/dev/null; then
  printf '\n%s\n' "$bash_defaults" >> /etc/skel/.bashrc
fi

while IFS=: read -r profile_user _ _ _ _ profile_home profile_shell; do
  [[ $profile_shell == */bash && $profile_home == /* && -d $profile_home ]] || continue
  if ! runuser -u "$profile_user" -- /bin/bash -s -- "$profile_home" "$bash_defaults" <<'USER_ALIAS'
set -e
bashrc=$1/.bashrc
line=$2
if [[ -L $bashrc ]]; then
  exit 1
fi
if ! grep -Fqx -- "$line" "$bashrc" 2>/dev/null; then
  printf '\n%s\n' "$line" >> "$bashrc"
fi
USER_ALIAS
  then
    printf 'Warning: could not update .bashrc for %s. The system login defaults are still available.\n' "$profile_user" >&2
  fi
done < /etc/passwd

printf '%s\n' "Keep this session open until a second SSH login succeeds."
