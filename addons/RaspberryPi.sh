#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

usage() {
  printf 'Usage: sudo bash %s [--allow-package-removals] [--mdns LAN_CIDR]\n' "$0"
}

allow_removals=false
mdns_cidr=''
while (( $# )); do
  case $1 in
    --allow-package-removals) allow_removals=true; shift ;;
    --mdns)
      [[ $# -ge 2 && -n $2 ]] || die "Supply a LAN CIDR after --mdns."
      mdns_cidr=$2
      shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "Unknown option: $1" ;;
  esac
done

require_root
start_bootstrap_log
require_commands apt-get dpkg-query
model=/proc/device-tree/model
[[ -r $model ]] && grep -aq '^Raspberry Pi' "$model" || die "Raspberry Pi hardware was not detected."
[[ -r /etc/os-release ]] || die "Cannot identify the operating system."
source /etc/os-release
case ${ID:-} in
  debian|raspbian) ;;
  *) die "This add-on requires Raspberry Pi OS or Debian running on Raspberry Pi hardware." ;;
esac

packages=(ca-certificates)
if [[ -n $mdns_cidr ]]; then
  require_systemd
  require_firewall
  require_cidr "$mdns_cidr"
  packages+=(avahi-daemon)
fi
if $allow_removals && [[ ! -t 0 ]]; then
  die "Run --allow-package-removals in a terminal so you can review APT's plan."
fi

printf 'Updating packages for %s.\n' "${PRETTY_NAME:-$ID}"
apt-get -o APT::Update::Error-Mode=any update
if $allow_removals; then
  apt-get dist-upgrade
else
  if ! apt-get --no-remove --assume-yes dist-upgrade; then
    die "The upgrade failed. If APT lists required removals, review them with: sudo apt-get --simulate dist-upgrade"
  fi
fi
install_missing_packages "${packages[@]}"

if [[ -n $mdns_cidr ]]; then
  systemctl enable --now avahi-daemon
  ufw allow in proto udp from "$mdns_cidr" to any port 5353 comment 'Pi mDNS'
fi

if [[ -f /run/reboot-required ]]; then
  printf '%s\n' 'A reboot is required. Schedule it when convenient.'
else
  printf '%s\n' 'Update complete. If APT updated the kernel or firmware, reboot when convenient.'
fi
