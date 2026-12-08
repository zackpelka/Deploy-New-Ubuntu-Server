#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/common.sh"

if [[ ${1:-} == --help ]]; then
  printf 'Usage: sudo bash bootstrap.sh ADMIN_CIDR ADMIN_USER\n'
  exit 0
fi
[[ $# -eq 2 ]] || die "Usage: sudo bash bootstrap.sh ADMIN_CIDR ADMIN_USER"
require_root
current_hostname=$(hostname)
hostname_warning='' hostname_success='' hostname_reset=''
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
  hostname_warning=$'\033[1;33m'
  hostname_success=$'\033[1;32m'
  hostname_reset=$'\033[0m'
fi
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
admin_cidr=$1
admin_user=$2
[[ $admin_user =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ && $admin_user != root ]] \
  || die "Specify an existing non-root SSH admin user."
admin_home=$(getent passwd "$admin_user" | cut -d: -f6)
[[ -n $admin_home && -s $admin_home/.ssh/authorized_keys ]] \
  || die "Install and test a public key for $admin_user before running this script."

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y openssh-server ufw python3 vim git tmux htop ripgrep jq ncdu
require_cidr "$admin_cidr"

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
trap 'rm -f -- "$backup"' EXIT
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
