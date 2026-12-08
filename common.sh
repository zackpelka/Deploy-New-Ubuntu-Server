die() { printf '%s\n' "$*" >&2; exit 1; }

require_root() {
  [[ $EUID -eq 0 ]] || die "Run this script with sudo."
}

require_cidr() {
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
  staged=$(mktemp "${target}.XXXXXX")
  trap 'rm -f -- "$staged"' EXIT
  cat > "$staged"
  chmod "$mode" "$staged"
  mv -fT -- "$staged" "$target"
)
