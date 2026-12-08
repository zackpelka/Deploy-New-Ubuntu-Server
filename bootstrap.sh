#!/usr/bin/env bash
# ==============================================================================
# Bootstrap Entrypoint for zackpelka/Deploy-New-Ubuntu-Server
# Usage:
#   Standard Ubuntu:  curl -fsSL https://githubusercontent.com | sudo bash
#   Raspberry Pi:     curl -fsSL https://githubusercontent.com | sudo bash -s -- --rpi
#   K8s Worker/Node:  curl -fsSL https://githubusercontent.com | sudo bash -s -- --k8s
#   RPi + K8s Node:   curl -fsSL https://githubusercontent.com | sudo bash -s -- --rpi --k8s
# ==============================================================================

set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "❌ Please run as root (e.g., sudo bash)"
  exit 1
fi

REPO_BASE="https://githubusercontent.com"
IS_RPI=false
IS_K8S=false

for arg in "$@"; do
  case "${arg}" in
    --rpi) IS_RPI=true ;;
    --k8s) IS_K8S=true ;;
    *)
      echo "❌ Unknown flag: ${arg}"
      echo "Valid flags: --rpi, --k8s"
      exit 1
      ;;
  esac
done

run_module() {
  local module_path="$1"
  echo "================================================================"
  echo "▶️  Running module: ${module_path}"
  echo "================================================================"
  curl -fsSL "${REPO_BASE}/${module_path}" | bash
}

run_module "base/system-setup.sh"

if [[ "${IS_RPI}" == true ]]; then
  run_module "roles/raspberry-pi.sh"
fi

if [[ "${IS_K8S}" == true ]]; then
  run_module "roles/kubernetes-node.sh"
fi

echo "✅ All requested modules completed successfully!"
