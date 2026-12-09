#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 1 ]] || die "Usage: sudo bash addons/matrix-lock.sh DESKTOP_USER"
require_root
start_bootstrap_log
desktop_user=$1
entry=$(getent -s files passwd "$desktop_user") || die "Specify an existing local desktop user."
IFS=: read -r _ _ uid _ _ home _ <<< "$entry"
[[ $uid != 0 && $home == /* && -d $home ]] || die "Specify a non-root user with an existing home."
compgen -G '/usr/share/xsessions/*.desktop' >/dev/null \
  || die "No X11 desktop session is installed. This add-on requires an X11 desktop."

install_missing_packages xscreensaver xscreensaver-data-extra xprintidle
xmatrix_path=$(dpkg-query -L xscreensaver-data-extra | awk '/\/xmatrix$/ { print }')
[[ -x $xmatrix_path ]] || die "The XScreenSaver Matrix module is unavailable."

# The launcher ignores Wayland even when an XWayland DISPLAY exists.
install -d -m 0755 /usr/local/bin
write_config /usr/local/bin/deploy-matrix-lock 0755 <<'LAUNCHER'
#!/bin/sh
[ "${XDG_SESSION_TYPE:-}" = x11 ] && [ -n "${DISPLAY:-}" ] || exit 0
# X11 reports keyboard and pointer idle time in milliseconds.
if [ -n "${XDG_SESSION_ID:-}" ]; then
    (
        while idle_ms=$(/usr/bin/xprintidle 2>/dev/null); do
            case $idle_ms in ''|*[!0-9]*) exit 0 ;; esac
            if [ "$idle_ms" -ge 86400000 ]; then
                if /usr/bin/loginctl terminate-session "$XDG_SESSION_ID"; then
                    exit 0
                fi
                /usr/bin/logger -t deploy-matrix-lock 'Could not terminate the idle X11 session.'
                exit 1
            fi
            sleep 60
        done
    ) &
fi
exec /usr/bin/xscreensaver -no-splash
LAUNCHER

# Write user-controlled files with the desktop user's privileges.
runuser -u "$desktop_user" -- /bin/bash -s -- "$home" "$xmatrix_path" <<'PREFERENCES'
set -euo pipefail
home=$1
xmatrix_path=$2
umask 077
if [[ -e $home/.xscreensaver && ! -e $home/.xscreensaver.before-deploy-matrix ]]; then
  cp -p -- "$home/.xscreensaver" "$home/.xscreensaver.before-deploy-matrix"
fi
mkdir -p -- "$home/.config/autostart"
preferences=$(mktemp -- "$home/.xscreensaver.XXXXXX")
autostart=$(mktemp -- "$home/.config/autostart/.deploy-matrix-lock.XXXXXX")
trap 'rm -f -- "$preferences" "$autostart"' EXIT
printf '%s\n' 'timeout: 1:00:00' 'lock: True' 'lockTimeout: 0:00:00' \
  'mode: one' 'selected: 0' "programs: $xmatrix_path -root" > "$preferences"
cat > "$autostart" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Matrix Screen Lock
Exec=/usr/local/bin/deploy-matrix-lock
Terminal=false
DESKTOP
mv -fT -- "$preferences" "$home/.xscreensaver"
mv -fT -- "$autostart" "$home/.config/autostart/deploy-matrix-lock.desktop"
PREFERENCES

printf '%s\n' "Matrix screen lock configured for $desktop_user. It starts at the next X11 desktop login."
