die() {
  bootstrap_error=$*
  printf '%s\n' "$bootstrap_error" >&2
  exit 1
}

require_root() {
  [[ $EUID -eq 0 ]] || die "Run this script with sudo."
}

start_bootstrap_log() {
  local log=/var/log/Initial_Bootstrap.log
  local bootstrap_path="${BASH_SOURCE[0]%/*}/../bootstrap.sh"
  local debug_mode="${debug:-}"
  if [[ -z $debug_mode ]]; then
    debug_mode=$(sed -nE 's/^debug=([01])([[:space:]]*#.*)?[[:space:]]*$/\1/p' "$bootstrap_path" 2>/dev/null) || debug_mode=0
  fi

  bootstrap_error=''
  bootstrap_log_tee_pid=''
  bootstrap_terminal_fd=1
  trap 'bootstrap_error="Command failed at line $LINENO: $BASH_COMMAND"' ERR
  trap 'finish_bootstrap_log "$?"' EXIT

  bootstrap_started_at=$(date -Is)
  bootstrap_started_uptime=$(bootstrap_uptime_seconds)
  bootstrap_timing_file=''
  if [[ ${BOOTSTRAP_TIMING_ACTIVE:-0} != 1 || ! -w /proc/$$/fd/16 ]]; then
    bootstrap_timing_file=$(mktemp)
    exec 16>>"$bootstrap_timing_file"
    export BOOTSTRAP_TIMING_ACTIVE=1
  fi

  if [[ $debug_mode == 1 ]]; then
    if [[ ! /proc/$$/fd/19 -ef $log ]]; then
      prepare_bootstrap_log "$log" || die "Cannot prepare $log."
      exec 19>>"$log"
      exec 18>&1 17>&2
      exec > >(tee -a -- "$log" >&18) 2>&1
      bootstrap_log_tee_pid=$!
    fi
    bootstrap_terminal_fd=18
    printf '\n[%s] START %s (pid %s)\n' "$(date -Is)" "${0##*/}" "$$" >&19
    BASH_XTRACEFD=19
    PS4='+ [${EPOCHREALTIME:-0}] ${BASH_SOURCE##*/}:${LINENO}: '
    set -x
  fi
}

finish_bootstrap_log() {
  local status=$1 log=/var/log/Initial_Bootstrap.log
  if [[ /proc/$$/fd/19 -ef $log ]]; then
    set +x
    if [[ -n $bootstrap_log_tee_pid ]]; then
      exec 1>&18 2>&17
      wait "$bootstrap_log_tee_pid" || printf 'Warning: could not finish writing bootstrap output.\n' >&2
    fi
    printf '[%s] END %s (pid %s, exit %s)\n' "$(date -Is)" "${0##*/}" "$$" "$status" >&19
  fi
  if (( status != 0 )); then
    append_bootstrap_error "$status" || printf 'Warning: could not write the bootstrap error log.\n' >&2
  fi

  if [[ -n ${bootstrap_started_uptime:-} && -w /proc/$$/fd/16 ]]; then
    local elapsed=$(( $(bootstrap_uptime_seconds) - bootstrap_started_uptime ))
    printf '%-26s %s  %s (exit %s)\n' "${0##*/}" "$bootstrap_started_at" \
      "$(bootstrap_duration "$elapsed")" "$status" >&16
    if [[ -n $bootstrap_timing_file ]]; then
      local summary
      summary=$(bootstrap_summary "$status" "$elapsed")
      printf '\n%s\n' "$summary"
      if ! (prepare_bootstrap_log "$log" && printf '\n%s\n' "$summary" >> "$log"); then
        printf 'Warning: could not append the completion summary to %s.\n' "$log" >&2
      fi
      rm -f -- "$bootstrap_timing_file"
    fi
  fi
}

bootstrap_uptime_seconds() {
  local uptime idle
  read -r uptime idle < /proc/uptime
  printf '%s\n' "${uptime%%.*}"
}

bootstrap_duration() {
  local seconds=$1
  printf '%02d:%02d:%02d' "$((seconds / 3600))" "$((seconds / 60 % 60))" "$((seconds % 60))"
}

bootstrap_account_roster() {
  local user password uid gid gecos home shell groups name
  local -a users=() admins=()
  while IFS=: read -r user password uid gid gecos home shell; do
    shell=${shell:-/bin/sh}
    case ${shell##*/} in nologin|false|sync|halt|shutdown) continue ;; esac
    [[ -x $shell ]] || continue
    groups=$(id -nG -- "$user" 2>/dev/null) || groups=''
    name=$(printf '%s' "${gecos%%,*}" | tr -d '[:cntrl:]')
    name=${name:-"-"}
    if [[ $uid == 0 ]]; then
      admins+=("$(printf '%-24.24s %-15.15s %10s  %.23s' "$user" root "$uid" "$name")")
    elif [[ " $groups " =~ [[:space:]](sudo|wheel|admin|sudoers)[[:space:]] ]]; then
      admins+=("$(printf '%-24.24s %-15.15s %10s  %.23s' "$user" "${BASH_REMATCH[1]}" "$uid" "$name")")
    else
      users+=("$(printf '%-24.24s %-15.15s %10s  %.23s' "$user" user "$uid" "$name")")
    fi
  done < /etc/passwd

  printf '| %-76.76s |\n' 'Local shell accounts (SSH access depends on keys and policy).' \
    'USERNAME                 ROLE / GROUP           UID  NAME'
  if (( ${#users[@]} )); then
    printf '| %-76.76s |\n' "${users[@]}"
  else
    printf '| %-76.76s |\n' 'No regular local shell accounts found.'
  fi

  printf '| %-76.76s |\n' '' '' 'Local administrators (root and administrator group membership)'
  if (( ${#admins[@]} )); then
    printf '| %-76.76s |\n' "${admins[@]}"
  else
    printf '| %-76.76s |\n' 'No local administrator accounts found.'
  fi
  printf '| %-76.76s |\n' 'With great power comes great responsibility,'
}

bootstrap_summary() {
  local status=$1 elapsed=$2 line operator title farewell
  operator=${SUDO_USER:-}
  if [[ -z $operator ]]; then
    operator=$(logname 2>/dev/null) || operator=$(id -un)
  fi
  if (( status == 0 )); then
    title='SERVER PROVISIONING COMPLETE'
    farewell="Thank you, $operator. Have a great day!"
  else
    title='SERVER PROVISIONING STOPPED'
    farewell="Exit status $status. See the error above or in the log."
  fi
  local border='+------------------------------------------------------------------------------+'
  printf '%s\n| %-76.76s |\n%s\n' "$border" "$title" "$border"
  if (( status == 0 )); then
    printf '| %-76.76s |\n' "Congrats! $(hostname) is ready for work."
  fi
  printf '| %-76.76s |\n' "Run started: $bootstrap_started_at" \
    "Total elapsed: $(bootstrap_duration "$elapsed") (HH:MM:SS)" \
    'Scripts                     Started                    Elapsed / Exit'
  while IFS= read -r line; do
    printf '| %-76.76s |\n' "$line"
  done < "$bootstrap_timing_file"
  if (( status == 0 )); then
    printf '| %-76.76s |\n' ''
    bootstrap_account_roster
  fi
  printf '| %-76.76s |\n%s\n' "$farewell" "$border"
}


prepare_bootstrap_log() {
  local log=$1 owner group candidate
  owner=${SUDO_USER:-}
  if [[ -z $owner ]]; then
    owner=$(logname 2>/dev/null) || owner=root
  fi
  owner=$(id -u -- "$owner") || return 1
  group=root
  for candidate in sudo admin wheel; do
    if getent group "$candidate" >/dev/null; then
      group=$candidate
      break
    fi
  done
  [[ ! -L $log && ( ! -e $log || -f $log ) ]] || return 1
  (umask 077; : >> "$log") || return 1
  chown -- "+$owner:$group" "$log" && chmod 0660 "$log"
}

append_bootstrap_error() {
  local status=$1 log=/var/log/Initial_Bootstrap.log
  prepare_bootstrap_log "$log" || return 1
  printf '[%s] ERROR %s (exit %s): %s\n' \
    "$(date -Is)" "${0##*/}" "$status" "${bootstrap_error:-Provisioning stopped.}" >> "$log"
}

require_commands() {
  local command
  for command in "$@"; do
    command -v "$command" >/dev/null || die "Required command is missing: $command."
  done
}

require_systemd() {
  require_commands systemctl
  [[ -d /run/systemd/system ]] || die "This step needs a booted systemd host."
}

install_missing_packages() {
  local package
  local -a missing=()
  for package in "$@"; do
    if [[ $(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) != installed ]]; then
      missing+=("$package")
    fi
  done
  if (( ${#missing[@]} )); then
    apt-get -o DPkg::Lock::Timeout=60 --no-remove --assume-yes install "${missing[@]}"
  fi
}

require_cidr() {
  command -v python3 >/dev/null || die 'CIDR validation requires Python 3. Run bootstrap.sh first.'
  python3 -c 'import ipaddress, sys; ipaddress.ip_network(sys.argv[1], strict=True)' "$1" \
    2>/dev/null || die "Expected a valid IP address or network: $1"
  [[ $1 != */0 ]] || die "Use a restricted source network."
}

require_firewall() {
  command -v ufw >/dev/null && LC_ALL=C ufw status | grep -qx 'Status: active' \
    || die "Run bootstrap.sh successfully before applying firewall add-ons."
}

write_config() (
  set -e
  local target=$1 mode=$2 staged
  staged=$(mktemp "${target}.XXXXXX") || exit 1
  trap 'rm -f -- "$staged"' EXIT
  cat > "$staged" || exit 1
  chmod "$mode" "$staged" || exit 1
  mv -fT -- "$staged" "$target"
)
