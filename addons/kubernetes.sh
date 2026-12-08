#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -ge 2 ]] || die "Usage: kubernetes.sh {worker CONTROL_PLANE_CIDR|control-plane CONTROL_PLANE_CIDR API_CLIENT_CIDR}"
require_root
start_bootstrap_log
require_firewall
require_cidr "$2"
case $1 in
  worker) [[ $# -eq 2 ]] || die "Specify one control-plane CIDR for a worker." ;;
  control-plane)
    [[ $# -eq 3 ]] || die "Specify control-plane and API client CIDRs."
    require_cidr "$3"
    ufw allow in proto tcp from "$3" to any port 6443 comment 'Kubernetes API'
    ;;
  *) die "Specify worker or control-plane." ;;
esac
ufw allow in proto tcp from "$2" to any port 10250 comment 'Kubernetes kubelet'
ufw status verbose
