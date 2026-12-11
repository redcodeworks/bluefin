#!/usr/bin/env bash
# Behavior tests of the recipe script cockpit.sh (ujust cockpit): status, enable, disable,
# --no, unknown argument, help, no argument without a terminal.
#
# Everything runs under `env -i` in a temp dir with stubs first on PATH: systemctl and sudo
# are stubs that record their calls, so nothing touches the host's systemd.
set -uo pipefail

# The repository root and the script under test.
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
rec=${root}/system_files/usr/share/dakota-layers/lib/cockpit.sh

# T: scratch directory (removed on exit) holding the stubs and the log of their calls.
T=$(mktemp -d)
trap 'rm -rf "${T}"' EXIT
mkdir -p "${T}/bin"

# Stub systemctl: logs the call and answers is-enabled and is-active from STUB_ENABLED and
# STUB_ACTIVE; any other call exits with STUB_RC (default 0).
cat > "${T}/bin/systemctl" <<'S'
#!/bin/bash
echo "systemctl $*" >> "${T}/calls"
case "$1 $2" in
    "is-enabled cockpit.service") echo "${STUB_ENABLED:-disabled}"; [ "${STUB_ENABLED:-disabled}" = enabled ]; exit $? ;;
    "is-active cockpit-ws.service") echo "${STUB_ACTIVE:-inactive}"; [ "${STUB_ACTIVE:-inactive}" = active ]; exit $? ;;
esac
exit "${STUB_RC:-0}"
S

# Stub sudo: logs the call and runs the command (which is the stub systemctl).
cat > "${T}/bin/sudo" <<'S'
#!/bin/bash
echo "sudo $*" >> "${T}/calls"
exec "$@"
S
chmod +x "${T}/bin/"*

# Helpers: ok/bad report one check; run executes the script in a scrubbed environment (extra
# VAR=value words from EXTRA come first); runit sets out, rc and calls for one invocation.
fails=0
ok() { echo "ok cockpit: $1"; }
bad() {
    echo "FAIL cockpit: $1" >&2
    fails=$((fails + 1))
}
run() { env -i PATH="${T}/bin:/usr/bin:/bin" HOME="${T}" T="${T}" OCTARINE_MENU_LIB=/nonexistent "$@" bash "${rec}" "${ARGS[@]}" 2>&1; }
runit() { : > "${T}/calls"; ARGS=("$@"); out=$(run "${EXTRA[@]}"); rc=$?; calls=$(cat "${T}/calls"); }
EXTRA=()

# status: no sudo, reports the unit as disabled.
runit status
{ [ "${rc}" = 0 ] && grep -q "is disabled" <<<"${out}" && ! grep -q sudo <<<"${calls}"; } && ok "status needs no sudo" || bad "status: ${out}"

# status while the service is active: names the URL.
EXTRA=(STUB_ENABLED=enabled STUB_ACTIVE=active)
runit status
grep -q "https://localhost:9090" <<<"${out}" && ok "status names the URL when active" || bad "status active: ${out}"

# enable --yes: exactly one sudo call, with the security warning.
EXTRA=()
runit enable --yes
{ [ "${rc}" = 0 ] && [ "$(grep -c '^sudo ' <<<"${calls}")" = 1 ] && grep -qx "sudo systemctl enable --now cockpit.service" <<<"${calls}"; } && ok "enable: exactly one sudo call" || bad "enable: rc=${rc} ${calls}"
grep -q "root-equivalent" <<<"${out}" && ok "enable warns about root-equivalent access" || bad "enable warning missing"

# disable --yes: exactly one sudo call.
runit disable --yes
{ [ "${rc}" = 0 ] && [ "$(grep -c '^sudo ' <<<"${calls}")" = 1 ] && grep -qx "sudo systemctl disable --now cockpit.service" <<<"${calls}"; } && ok "disable: exactly one sudo call" || bad "disable: rc=${rc} ${calls}"

# --no, and enable without --yes or a menu: nothing is run.
runit enable --no
{ [ "${rc}" = 0 ] && ! grep -q '^sudo ' <<<"${calls}"; } && ok "--no runs nothing" || bad "--no: ${calls}"
runit enable
{ [ "${rc}" = 0 ] && ! grep -q '^sudo ' <<<"${calls}"; } && ok "enable without --yes and without a menu runs nothing" || bad "enable ask: ${calls}"

# A failing enable is not retried and prints the command to run by hand.
EXTRA=(STUB_RC=1)
runit enable --yes
{ [ "${rc}" = 1 ] && [ "$(grep -c '^sudo ' <<<"${calls}")" = 1 ] && grep -q "Run it yourself" <<<"${out}"; } && ok "a failing enable is not retried and prints the command" || bad "failed enable: rc=${rc} ${calls}"

# Unknown argument, --help, and no argument without a terminal.
EXTRA=()
runit bogus
[ "${rc}" = 1 ] && ok "unknown argument fails" || bad "unknown argument rc=${rc}"
runit --help
{ [ "${rc}" = 0 ] && grep -q "root-equivalent" <<<"${out}" && ! grep -q 'sudo \|systemctl' <<<"${calls}"; } && ok "--help" || bad "--help"
runit
{ [ "${rc}" = 0 ] && grep -q "^Usage:" <<<"${out}" && ! grep -q '^sudo ' <<<"${calls}"; } && ok "no argument without a terminal shows status and usage" || bad "no args: ${out}"
exit $((fails > 0))
