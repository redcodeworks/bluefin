#!/usr/bin/env bash
# Behavior tests of `ujust datastore` (lib/datastore.sh): install, status, remove, dry-run, ownership rules. Everything runs under `env -i` (no D-Bus session) in a
# temp dir with stubs first on PATH; the stubs record their calls. systemctl may only be called with daemon-reload, is-active or is-enabled; podman, sudo,
# notify-send, logger and pkexec must never be called (a test never touches the desktop, the journal or systemd: lesson of PR #41).
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script=${root}/system_files/usr/share/dakota-layers/lib/datastore.sh
T=$(mktemp -d)
trap 'rm -rf "${T}"' EXIT
mkdir -p "${T}/bin" "${T}/home" "${T}/src"
cp "${root}"/quadlets/* "${T}/src/"
printf '#!/bin/sh\necho "$*" >> "%s/systemctl.calls"\ncase "$1 $2" in "--user is-active") echo inactive; exit 3;; esac\nexit 0\n' "${T}" > "${T}/bin/systemctl"
for n in podman sudo notify-send logger pkexec; do printf '#!/bin/sh\necho "%s $*" >> "%s/forbidden.calls"\nexit 1\n' "${n}" "${T}" > "${T}/bin/${n}"; done
chmod +x "${T}/bin/"*
E=(env -i PATH="${T}/bin:/usr/bin:/bin" HOME="${T}/home" XDG_CONFIG_HOME="${T}/home/.config" XDG_STATE_HOME="${T}/home/.state" DATASTORE_SRC="${T}/src")
dest=${T}/home/.config/containers/systemd
die() { echo "FAIL: $*" >&2; exit 1; }
run() { "${E[@]}" bash "${script}" "$@"; }
n_src=$(ls "${T}/src" | wc -l)

run --help > /dev/null || die "--help failed"
run install --dry-run > "${T}/out" || die "dry run failed"
[ ! -e "${dest}" ] || die "dry run wrote files"
[ ! -e "${T}/systemctl.calls" ] || die "dry run called systemctl"
grep -q 'Dry run' "${T}/out" || die "dry run says nothing"
echo "ok datastore: --help and install --dry-run write nothing"

# a foreign file with the same name is left alone and reported (exit 1), the others are installed
mkdir -p "${dest}"; echo "mine" > "${dest}/kafka.pod"
run install > "${T}/out" 2> "${T}/err"; [ $? -eq 1 ] || die "a foreign file must make install exit 1"
grep -q "SKIPPED   kafka.pod" "${T}/err" || die "the foreign file was not reported"
[ "$(cat "${dest}/kafka.pod")" = mine ] || die "a foreign file was overwritten"
[ "$(ls "${dest}" | wc -l)" -eq "${n_src}" ] || die "the other files were not installed"
grep -q '^--user daemon-reload$' "${T}/systemctl.calls" || die "no daemon-reload after install"
grep -q 'systemctl --user start datastore-pod.service' "${T}/out" || die "the start commands are not printed"
echo "ok datastore: install copies, skips a foreign file and says so, reloads, prints the start commands"

# a second install changes nothing; an updated source file replaces an unmodified installed one but not a modified one
run install > "${T}/out" 2> /dev/null; grep -q 'unchanged valkey.container' "${T}/out" || die "second install should report unchanged"
echo "# newer" >> "${T}/src/valkey.container"; echo "# newer" >> "${T}/src/kafka-data.volume"; echo "# local" >> "${dest}/kafka-data.volume"
run install > "${T}/out" 2> "${T}/err"
grep -q 'update    valkey.container' "${T}/out" || die "an unmodified installed file must be updated"
grep -q "SKIPPED   kafka-data.volume" "${T}/err" || die "a modified file must be left alone"
grep -q 'newer' "${dest}/valkey.container" || die "valkey.container not updated"
grep -q 'local' "${dest}/kafka-data.volume" || die "a modified file was overwritten"
echo "ok datastore: second install, update of an unmodified file, a modified file is kept"

run status > "${T}/out" || die "status failed"
grep -q 'valkey.container *installed, current' "${T}/out" || die "status: valkey not current"
grep -q 'kafka-data.volume *present, differs' "${T}/out" || die "status: modified file not shown"
grep -q 'datastore-pod.service *inactive' "${T}/out" || die "status: unit state missing"
echo "ok datastore: status"

# remove: only the recorded, unmodified files go; the foreign and the modified file stay
echo "keep" > "${dest}/lakehouse-own.container"
run remove --dry-run > /dev/null; [ -e "${dest}/valkey.container" ] || die "remove --dry-run removed a file"
run remove > "${T}/out" 2> "${T}/err" || die "remove failed"
[ ! -e "${dest}/valkey.container" ] || die "an installed file was not removed"
[ "$(cat "${dest}/kafka.pod")" = mine ] && [ -e "${dest}/kafka-data.volume" ] && [ -e "${dest}/lakehouse-own.container" ] || die "remove touched a file that is not this recipe's or was modified"
grep -q "KEPT      kafka-data.volume" "${T}/err" || die "the kept modified file was not reported"
echo "ok datastore: remove only the unmodified installed files"

# nothing forbidden happened: systemctl only daemon-reload / is-active / is-enabled, no start or enable
[ ! -e "${T}/forbidden.calls" ] || die "a forbidden tool was called: $(cat "${T}/forbidden.calls")"
if grep -Ev '^--user (daemon-reload|is-active [a-z.-]+|is-enabled [a-z.-]+)$' "${T}/systemctl.calls"; then die "an unexpected systemctl call (start, enable, stop ...)"; fi
echo "ok datastore: no start, enable, podman, sudo or notification calls"
