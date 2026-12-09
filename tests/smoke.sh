#!/usr/bin/env bash
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

for script in "$repo"/{bootstrap,deploy}.sh "$repo"/lib/*.sh "$repo"/addons/*.sh "$repo"/tests/*.sh; do
  bash -n "$script"
done
printf '%s\n' 'PASS: Bash syntax'

sandbox=$(mktemp -d)
trap 'rm -rf -- "$sandbox"' EXIT
mkdir -p "$sandbox"/{addons,lib}
cp -- "$repo/deploy.sh" "$sandbox/deploy.sh"
cat > "$sandbox/lib/common.sh" <<'STUB'
require_root() { :; }
start_bootstrap_log() { :; }
append_bootstrap_error() { printf 'logged: %s\n' "$bootstrap_error" >&2; }
die() { printf '%s\n' "$*" >&2; exit 1; }
STUB

for script in bootstrap.sh addons/RaspberryPi.sh addons/kubernetes.sh addons/custom-linux-motd-login.sh addons/matrix-lock.sh; do
  cat > "$sandbox/$script" <<'STUB'
printf '%s|%s\n' "${0##*/}" "$*"
case ${0##*/} in
  bootstrap.sh) exit "${STUB_BOOTSTRAP_STATUS:-0}" ;;
  matrix-lock.sh) exit "${STUB_MATRIX_STATUS:-0}" ;;
esac
STUB
done

launch() { bash "$sandbox/deploy.sh" 192.0.2.0/24 myadmin "$@"; }
expect_failure() {
  local output=$1
  shift
  if "$@" > "$output" 2>&1; then
    printf 'Expected failure: %s\n' "$*" >&2
    exit 1
  fi
}

[[ $(launch) == 'bootstrap.sh|192.0.2.0/24 myadmin' ]]
[[ $(launch --matrix-lock) == $'bootstrap.sh|192.0.2.0/24 myadmin\nmatrix-lock.sh|myadmin' ]]
expected=$'bootstrap.sh|192.0.2.0/24 myadmin\nRaspberryPi.sh|--mdns 192.0.2.0/24\nkubernetes.sh|worker 198.51.100.0/24\ncustom-linux-motd-login.sh|'
[[ $(launch --motd --rpi-mdns 192.0.2.0/24 --k8s-worker 198.51.100.0/24) == "$expected" ]]
expected=$'bootstrap.sh|192.0.2.0/24 myadmin\nkubernetes.sh|control-plane 198.51.100.0/24 203.0.113.0/24'
[[ $(launch --k8s-control-plane 198.51.100.0/24 203.0.113.0/24) == "$expected" ]]
expect_failure "$sandbox/result" launch --unknown
grep -Fq 'Unknown option' "$sandbox/result"
! grep -Fq 'bootstrap.sh|' "$sandbox/result" || exit 1
expect_failure "$sandbox/result" launch --k8s-worker
grep -Fq 'Supply a control-plane CIDR' "$sandbox/result"
expect_failure "$sandbox/result" launch --k8s-worker 198.51.100.0/24 --k8s-control-plane 198.51.100.0/24 203.0.113.0/24
grep -Fq 'Specify one Kubernetes role' "$sandbox/result"
STUB_BOOTSTRAP_STATUS=7 expect_failure "$sandbox/result" launch --motd
[[ $(cat "$sandbox/result") == 'bootstrap.sh|192.0.2.0/24 myadmin' ]]
rm -- "$sandbox/addons/RaspberryPi.sh"
expect_failure "$sandbox/result" launch --rpi
grep -Fq 'Missing script: addons/RaspberryPi.sh' "$sandbox/result"
! grep -Fq 'bootstrap.sh|' "$sandbox/result" || exit 1
STUB_MATRIX_STATUS=7 launch --matrix-lock > "$sandbox/result" 2>&1
grep -Fq 'logged: Optional Matrix desktop add-on failed (exit 7)' "$sandbox/result"
rm -- "$sandbox/addons/matrix-lock.sh"
launch --matrix-lock > "$sandbox/result" 2>&1
grep -Fq 'logged: Optional Matrix desktop add-on is missing' "$sandbox/result"
python3 -c 'import pathlib, sys; p = pathlib.Path(sys.argv[1]); compile(p.read_bytes(), str(p), "exec")' \
  "$repo/lib/terminal-idle.py"
printf '%s\n' 'PASS: launcher order, arguments, and failure handling'

# Exercise real logging with a temporary destination and no privileged chown.
log="$sandbox/Initial_Bootstrap.log"
sed "s|/var/log/Initial_Bootstrap.log|$log|g" "$repo/lib/common.sh" > "$sandbox/lib/common.sh"
cat > "$sandbox/log-test.sh" <<'FIXTURE'
set -euo pipefail
source "${BASH_SOURCE[0]%/*}/lib/common.sh"
chown() { :; }
start_bootstrap_log
printf '%s\n' 'fixture command output'
if [[ ${1:-} == fail ]]; then die 'fixture critical failure'; fi
FIXTURE
printf '%s\n' 'debug=0 # errors only' > "$sandbox/bootstrap.sh"
timeout 15s bash "$sandbox/log-test.sh" >/dev/null
grep -Fq 'SERVER PROVISIONING COMPLETE' "$log"
grep -Fq 'Total elapsed:' "$log"
grep -Fq "Congrats! $(hostname) is ready for work." "$log"
grep -Fq 'Local administrators' "$log"
grep -Fq 'With great power comes great responsibility,' "$log"
grep -Fq 'log-test.sh' "$log"
! grep -Fq 'fixture command output' "$log" || exit 1
expect_failure "$sandbox/result" timeout 15s bash "$sandbox/log-test.sh" fail
grep -Fq 'ERROR log-test.sh (exit 1): fixture critical failure' "$log"
grep -Fq 'SERVER PROVISIONING STOPPED' "$log"
! grep -Fq 'fixture command output' "$log" || exit 1
printf '%s\n' 'debug=1 # verbose' > "$sandbox/bootstrap.sh"
timeout 15s bash "$sandbox/log-test.sh" >/dev/null
grep -Fq 'START log-test.sh' "$log"
grep -Eq '^fixture command output$' "$log"
grep -Eq '^\+ .*log-test.sh:[0-9]+: printf ' "$log"
grep -Eq 'END log-test.sh .*exit 0' "$log"
[[ $(stat -c '%a' "$log") == 660 ]]
printf '%s\n' 'PASS: error-only and verbose logging'

# Check package detection without invoking dpkg or APT on the test host.
(
  source "$repo/lib/common.sh"
  dpkg-query() {
    case ${@: -1} in
      installed-example) printf '%s' installed ;;
      partial-example) printf '%s' unpacked ;;
      *) return 1 ;;
    esac
  }
  apt-get() { printf '%s\n' "$*"; }
  [[ -z $(install_missing_packages installed-example) ]]
  [[ $(install_missing_packages installed-example missing-example partial-example) == \
    '-o DPkg::Lock::Timeout=60 --no-remove --assume-yes install missing-example partial-example' ]]
)
printf '%s\n' 'PASS: only missing or incomplete packages are sent to APT'

python3 "$repo/tests/log-archive-test.py"
