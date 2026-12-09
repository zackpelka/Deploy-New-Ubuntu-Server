#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$repo_dir/lib/common.sh"

usage() {
  cat <<'HELP'
Usage: sudo bash deploy.sh ADMIN_CIDR ADMIN_USER [options]

  --motd                                  Install the custom login display
  --matrix-lock                           Set up Matrix locking for the admin X11 desktop
  --rpi                                   Update Raspberry Pi packages
  --rpi-mdns LAN_CIDR                      Enable Pi mDNS (implies --rpi)
  --k8s-worker CONTROL_PLANE_CIDR          Add worker firewall rules
  --k8s-control-plane CONTROL_CIDR API_CIDR Add control-plane firewall rules
  -h, --help                               Show this help
HELP
}

case ${1:-} in
  -h|--help) usage; exit 0 ;;
esac
if (( $# < 2 )); then
  usage >&2
  exit 2
fi
require_root
start_bootstrap_log
admin_cidr=$1
admin_user=$2
shift 2

motd=false
matrix_lock=false
pi=false
pi_args=()
k8s_args=()
while (( $# )); do
  case $1 in
    --motd) motd=true; shift ;;
    --matrix-lock) matrix_lock=true; shift ;;
    --rpi) pi=true; shift ;;
    --rpi-mdns)
      [[ $# -ge 2 && $2 != -* ]] || die "Supply a LAN CIDR after --rpi-mdns."
      pi=true
      pi_args=(--mdns "$2")
      shift 2
      ;;
    --k8s-worker)
      [[ $# -ge 2 && $2 != -* ]] || die "Supply a control-plane CIDR after --k8s-worker."
      (( ${#k8s_args[@]} == 0 )) || die "Specify one Kubernetes role."
      k8s_args=(worker "$2")
      shift 2
      ;;
    --k8s-control-plane)
      [[ $# -ge 3 && $2 != -* && $3 != -* ]] || die "Supply control-plane and API client CIDRs."
      (( ${#k8s_args[@]} == 0 )) || die "Specify one Kubernetes role."
      k8s_args=(control-plane "$2" "$3")
      shift 3
      ;;
    *) die "Unknown option: $1. Run deploy.sh --help for usage." ;;
  esac
done

# Check selected files before making any system changes.
scripts=(bootstrap.sh)
if $pi; then scripts+=(addons/RaspberryPi.sh); fi
if (( ${#k8s_args[@]} )); then scripts+=(addons/kubernetes.sh); fi
if $motd; then scripts+=(addons/custom-linux-motd-login.sh); fi
for script in "${scripts[@]}"; do
  [[ -r $repo_dir/$script ]] || die "Missing script: $script"
done

bash "$repo_dir/bootstrap.sh" "$admin_cidr" "$admin_user"
if $pi; then
  bash "$repo_dir/addons/RaspberryPi.sh" "${pi_args[@]}"
fi
if (( ${#k8s_args[@]} )); then
  bash "$repo_dir/addons/kubernetes.sh" "${k8s_args[@]}"
fi
if $motd; then
  bash "$repo_dir/addons/custom-linux-motd-login.sh"
fi
if $matrix_lock; then
  if [[ ! -r $repo_dir/addons/matrix-lock.sh ]]; then
    bootstrap_error='Optional Matrix desktop add-on is missing; provisioning continued.'
    append_bootstrap_error 1 || true
    printf 'Warning: %s\n' "$bootstrap_error" >&2
  elif bash "$repo_dir/addons/matrix-lock.sh" "$admin_user"; then
    :
  else
    matrix_status=$?
    bootstrap_error="Optional Matrix desktop add-on failed (exit $matrix_status); provisioning continued."
    append_bootstrap_error "$matrix_status" || true
    printf 'Warning: %s\n' "$bootstrap_error" >&2
  fi
fi
