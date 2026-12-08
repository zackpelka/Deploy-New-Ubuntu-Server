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
[[ -n $admin_home && -s $admin_home/.ssh/authorized_keys ]] \
  || die "Install and test a public key for $admin_user before running this script."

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
check_passed 'NTP synchronized after the time service restarted.'
printf '%s%s%s\n\n' "$hostname_success" 'All network preflight checks passed. Continuing bootstrap.' "$hostname_reset"

install_missing_packages openssh-server ufw python3 ca-certificates procps hostname sudo vim git tmux htop ripgrep jq ncdu
require_commands sshd ufw python3
require_cidr "$admin_cidr"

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
if [[ ! -e $banner ]]; then
  write_config "$banner" 0644 </dev/null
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
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AuthenticationMethods publickey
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
  systemctl reload ssh
); then
  if $had_config; then
    write_config "$config" 0644 < "$backup"
  else
    rm -f -- "$config"
  fi
  die "SSH configuration validation or reload failed. The previous file was restored."
fi

ufw insert 1 allow in proto tcp from "$admin_cidr" to any port 22 comment 'Managed SSH'
ufw default deny incoming
ufw default deny routed
ufw default allow outgoing
ufw logging low
ufw --force enable
ufw status verbose
printf '%s\n' "Keep this session open until a second SSH login succeeds."
