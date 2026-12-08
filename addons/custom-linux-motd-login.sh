#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

require_root
start_bootstrap_log
command -v sshd >/dev/null || die 'OpenSSH server is missing. Run bootstrap.sh first.'
banner=/etc/ssh/deploy-server-banner
[[ $(sshd -T | grep '^banner ') == "banner $banner" ]] || die "Run bootstrap.sh first."
write_config "$banner" 0644 <<'NOTICE'
AUTHORIZED USE ONLY

Access is limited to authorized users. Login attempts are logged.
System activity may be monitored, recorded, and audited. By continuing,
you consent to such monitoring and recording. Unauthorized use is
prohibited and may result in administrative action or legal proceedings.
NOTICE

write_config /etc/profile.d/99-deploy-server-motd.sh 0644 <<'MOTD'
# Keep the login notice in sync with the SSH pre-authentication banner.
case $- in
  *i*)
    if [ -t 1 ]; then
      (
        ID=linux
        PRETTY_NAME=Linux
        if [ -r /etc/os-release ]; then
          . /etc/os-release
        fi
        distro=$ID
        if [ "$distro" = debian ] && [ -r /etc/rpi-issue ]; then
          distro=raspbian
        fi

        printf '\n'
        case "$distro" in
          debian)
            cat <<'LOGO'
        .---.
      .'     '.
     /   .-.   \
    |   (   )   |
     \   '-'   /
      '.___.-'
          /
         '
LOGO
            ;;
          ubuntu)
            cat <<'LOGO'
          (o)
        /     \
       |       |
      (o)----- (o)
LOGO
            ;;
          raspbian|raspberrypi)
            cat <<'LOGO'
        \ / \ /
         V   V
       (o) (o)
     (o) (o) (o)
       (o) (o)
         (o)
LOGO
            ;;
          *)
            cat <<'LOGO'
         .--.
        |o_o |
        |:_/ |
       //   \\
      (|     |)
     /'\_   _/`\
     \___)=(___/
LOGO
            ;;
        esac
        printf '\nOperating system  %s\n' "$PRETTY_NAME"
        printf 'Hostname          %s\n' "$(hostname)"
        if command -v uptime >/dev/null && up_since=$(LC_ALL=C uptime --pretty); then
          printf 'Uptime            %s\n' "${up_since#up }"
        fi
        if command -v free >/dev/null && memory=$(LC_ALL=C free --human --wide | awk '$1 == "Mem:" {
          printf "%s used / %s total (%s available)", $3, $2, $8
        }') && [ -n "$memory" ]; then
          printf 'Memory            %s\n' "$memory"
        fi
        if disk=$(LC_ALL=C df -h --output=size,avail / | awk 'NR == 2 {
          printf "%s total (%s available)", $1, $2
        }') && [ -n "$disk" ]; then
          printf 'Disk (/)          %s\n' "$disk"
        fi
        printf '\n'
        if [ -r /etc/ssh/deploy-server-banner ]; then
          cat /etc/ssh/deploy-server-banner
          printf '\n'
        fi
      )
    fi
    ;;
esac
MOTD
