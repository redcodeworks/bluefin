#!/usr/bin/env bash
# Behavior tests of the SteamOS session: the wrapper steamos-session (composed
# distrobox/gamescope command, settings files, invalid values, missing box, scheduler on/off
# and restore), the helper steamos-exit (no session, session ended by steam -shutdown, session
# that stays, stale run file) and the recipe script steamos-session.sh.
#
# Everything runs under `env -i` (no D-Bus session) in a temp dir with stubs first on PATH
# that record their calls; notify-send, sudo, pkexec, journalctl, powerprofilesctl, steam and
# gamescope on the host must never be called (a test never touches the desktop, the journal
# or systemd: lesson of PR #41).
set -uo pipefail

# The repository root, the wrapper directory, the recipe script and the documented defaults.
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
lib=${root}/system_files/usr/libexec/dakota-layers
rec=${root}/system_files/usr/share/dakota-layers/lib/steamos-session.sh
defaults=${root}/system_files/usr/share/dakota-layers/steamos-session.conf

# T: scratch directory (removed on exit) with the fake home, sysfs, registry, /proc and stubs.
T=$(mktemp -d)
trap 'rm -rf "${T}"' EXIT
mkdir -p "${T}/bin" "${T}/home" "${T}/xdg" "${T}/sysenv" "${T}/userenv" "${T}/drm" "${T}/reg" "${T}/sys/root" "${T}/enabled" "${T}/run" "${T}/proc"

# Two fake registry entries and a fake sysfs state.
for n in rusty lavd; do printf 'DESCRIPTION=%s test\nMIN_KERNEL=\n' "${n}" > "${T}/reg/${n}.conf"; done
echo enabled > "${T}/sys/state"

# ---- stubs
# distrobox: answers the box pre-check (STUB_BOX=ok or not), records `steam -shutdown` calls and
# the gamescope command line; while it "runs the game" it waits for the scheduler switch.
cat > "${T}/bin/distrobox" <<'S'
#!/bin/bash
case "$*" in
    *"command -v"*|*"test -x /usr/bin/steam"*) echo precheck >> "${T}/box.precheck"; [ "${STUB_BOX:-ok}" = ok ] || exit 1; exit 0 ;;
    *"steam -shutdown"*) echo "$*" >> "${T}/box.shutdown"; [ -z "${STUB_SHUTDOWN_ENDS:-}" ] || : > "${T}/alive"; exit 0 ;;
esac
echo "$*" >> "${T}/box.calls"
# the scheduler switch runs beside the session: wait (bounded) until it shows, then note what was active during the "game"
for _ in $(seq 1 30); do grep -q "${STUB_WANT_OPS:-lavd}" "${T}/sys/root/ops" 2>/dev/null && break; sleep 0.1; done
cat "${T}/sys/root/ops" > "${T}/ops-during" 2>/dev/null
exit "${STUB_GAMESCOPE_RC:-0}"
S

# systemctl: --user calls only log (graphical-session.target answers STUB_GS); system calls
# keep the scheduler state in the fake sysfs.
cat > "${T}/bin/systemctl" <<'S'
#!/bin/bash
if [ "$1" = --user ]; then
    echo "$*" >> "${T}/user.calls"
    case "$2 $3" in "is-active graphical-session.target") echo "${STUB_GS:-inactive}"; [ "${STUB_GS:-inactive}" = active ]; exit $? ;; esac
    exit 0
fi
echo "$*" >> "${T}/systemctl.calls"
[ "$#" -le 2 ] || exit 4
verb=$1; unit=${2:-}; name=${unit#scx@}; name=${name%.service}
case "${verb}" in
    start) echo "${name}_1.0_x86_64" > "${T}/sys/root/ops" ;;
    stop) : > "${T}/sys/root/ops" ;;
    is-enabled) [ -e "${T}/enabled/${name}" ] && echo enabled || { echo disabled; exit 1; } ;;
    is-active) if [ "$(cat "${T}/sys/root/ops" 2>/dev/null)" = "${name}_1.0_x86_64" ]; then echo active; else echo inactive; exit 3; fi ;;
esac
exit 0
S

# kill: logs the call; `kill -0 PID` succeeds only for the pids listed in the "alive" file.
cat > "${T}/bin/kill" <<'S'
#!/bin/sh
echo "$*" >> "${T}/kill.calls"
if [ "$1" = -0 ]; then grep -qx "$2" "${T}/alive" 2>/dev/null; exit $?; fi
exit 0
S

# logger records its arguments; gdbus fails (no GNOME session); the tools below must never be
# called and log to forbidden.calls.
printf '#!/bin/sh\necho "$*" >> "%s/logger.calls"\n' "${T}" > "${T}/bin/logger"
printf '#!/bin/sh\nexit 1\n' > "${T}/bin/gdbus"
for n in notify-send sudo pkexec journalctl powerprofilesctl steam gamescope; do printf '#!/bin/sh\necho "%s $*" >> "%s/forbidden.calls"\nexit 1\n' "${n}" "${T}" > "${T}/bin/${n}"; done
chmod +x "${T}/bin/"*

# The scrubbed environment every script runs in, with the test overrides of the wrapper.
E=(env -i PATH="${T}/bin:/usr/bin:/bin" HOME="${T}/home" XDG_RUNTIME_DIR="${T}/xdg" T="${T}"
    DAKOTA_STEAMOS_DEFAULTS="${defaults}" DAKOTA_STEAMOS_SYSTEM_DIR="${T}/sysenv" DAKOTA_STEAMOS_USER_DIR="${T}/userenv" DAKOTA_STEAMOS_LIBEXEC="${lib}" DAKOTA_STEAMOS_DRM="${T}/drm"
    DAKOTA_STEAMOS_WAIT=1 DAKOTA_STEAMOS_PROC="${T}/proc"
    DAKOTA_SCX_REGISTRY="${T}/reg" DAKOTA_SCX_SYSFS="${T}/sys" DAKOTA_SCX_STATE="${T}/st" DAKOTA_SCX_RUN_DIR="${T}/run" DAKOTA_SCX_ACTIVE_WAIT=2 DAKOTA_SCX_USER_CONF="${T}/none.conf")
# die MESSAGE: report a failed check and stop.
die() {
    echo "FAIL: $*" >&2
    exit 1
}

# reset: remove every recorded call and file of the previous scenario.
reset() { rm -f "${T}/box.calls" "${T}/box.precheck" "${T}/box.shutdown" "${T}/logger.calls" "${T}/systemctl.calls" "${T}/user.calls" "${T}/kill.calls" "${T}/ops-during" "${T}/xdg/"* "${T}/userenv/"* "${T}/enabled/"* "${T}/alive"
    : > "${T}/sys/root/ops"; rm -f "${T}/run/"*; rm -rf "${T}/drm/"* "${T}/home/.local"; }

# session [VAR=value...]: run the wrapper in the scrubbed environment (extra variables first).
session() { "${E[@]}" "$@" "${lib}/steamos-session" 2> "${T}/session.err"; }

# The two fixed parts of the command the wrapper composes: bus is the link of the host system
# bus into the box, prep the box-side preparation (X11 fix helper and hostname).
bus="if [ ! -S /run/dbus/system_bus_socket ] && [ -S /run/host/run/dbus/system_bus_socket ]; then timeout 10 sudo -n sh -c 'mkdir -p /run/dbus && ln -sfn /run/host/run/dbus/system_bus_socket /run/dbus/system_bus_socket' || echo \"dakota-steamos-session: could not link /run/host/run/dbus/system_bus_socket to /run/dbus/system_bus_socket in the box (sudo -n sh -c failed): libseat will not find logind\" >&2; fi; "
prep='{ [ ! -x /usr/local/bin/steambox-x11-fix ] || sudo -n /usr/local/bin/steambox-x11-fix; }; sudo -n hostname "$(cat /run/host/etc/hostname)" 2>/dev/null || true; '

# 1. default case: the exact composed command, FSR upscaler, no scheduler step, run file gone afterwards
reset
session || die "the session wrapper failed in the default case"
want="enter -n steambox -- sh -c ${prep}${bus}exec env LIBSEAT_BACKEND=logind gamescope --backend drm -F fsr -e -- env PROTON_ENABLE_WAYLAND=0 /usr/bin/steam -steamos3 -gamepadui"
[ "$(cat "${T}/box.calls")" = "${want}" ] || die "default command differs:
$(cat "${T}/box.calls")
want:
${want}"
[ ! -e "${T}/systemctl.calls" ] || die "the default (skip) must not touch the scheduler: $(cat "${T}/systemctl.calls")"
grep -q " /usr/bin/steam -steamos3 -gamepadui" "${T}/box.calls" && ! grep -Eq "(^|[ =])steam -steamos3" "${T}/box.calls" || die "steam is not called by absolute path"
grep -q 'starting: distrobox enter' "${T}/logger.calls" || die "the start was not logged with logger"
[ ! -e "${T}/xdg/dakota-steamos-session.run" ] || die "the run file was not removed on exit"
echo "ok session: default command, no scheduler step, run file removed"

# 2. a settings file, an AMD GPU and extest
reset
printf 'SCREEN_WIDTH=5120\nexport SCREEN_HEIGHT="2160"\nREFRESH_RATE=120\nADAPTIVE_SYNC=1\nOUTPUT_CONNECTOR=DP-1\nUNKNOWN=1\n' > "${T}/userenv/10-steamos-session.conf"
mkdir -p "${T}/drm/card0/device" "${T}/home/.local/lib/extest/lib64"; echo 0x1002 > "${T}/drm/card0/device/vendor"; : > "${T}/home/.local/lib/extest/lib64/libextest.so"
session || die "the wrapper failed with a settings file"
want="enter -n steambox -- sh -c ${prep}${bus}exec env LIBSEAT_BACKEND=logind gamescope --backend drm --prefer-output DP-1 -W 5120 -H 2160 -r 120 -F fsr --adaptive-sync -e -- env PROTON_ENABLE_WAYLAND=0 PROTON_FSR4_UPGRADE=1 LD_PRELOAD=${T}/home/.local/lib/extest/lib64/libextest.so /usr/bin/steam -steamos3 -gamepadui"
[ "$(cat "${T}/box.calls")" = "${want}" ] || die "settings-file command differs:
$(cat "${T}/box.calls")
want:
${want}"
echo "ok session: settings file, AMD FSR4 and extest preload (Steam only)"

# 3. an invalid value is ignored and logged, the session still starts
reset
printf 'SCREEN_WIDTH=abc\nREFRESH_RATE=120\nOUTPUT_CONNECTOR=DP 1;rm\n' > "${T}/userenv/10-steamos-session.conf"
session || die "the wrapper failed with an invalid value"
grep -q "ignoring SCREEN_WIDTH='abc'" "${T}/logger.calls" || die "the invalid width was not logged"
grep -q "ignoring OUTPUT_CONNECTOR" "${T}/logger.calls" || die "the invalid connector was not logged"
grep -q -- '-r 120' "${T}/box.calls" && ! grep -q -- '-W' "${T}/box.calls" && ! grep -q 'prefer-output' "${T}/box.calls" || die "invalid values reached the command: $(cat "${T}/box.calls")"
echo "ok session: invalid values ignored and logged"

# 3b. the seat variables of this GDM session are passed (only the set and valid ones), a malformed one is logged and left out
reset
session XDG_SESSION_ID=c2 XDG_SEAT=seat0 XDG_VTNR=1 XDG_SESSION_TYPE=wayland || die "the wrapper failed with seat variables"
grep -q 'exec env LIBSEAT_BACKEND=logind XDG_SESSION_ID=c2 XDG_SEAT=seat0 XDG_VTNR=1 XDG_SESSION_TYPE=wayland gamescope' "${T}/box.calls" || die "the seat variables are not in the command: $(cat "${T}/box.calls")"
reset
session XDG_SESSION_ID=c2 XDG_SEAT='seat0;rm' XDG_VTNR=x || die "the wrapper failed with malformed seat variables"
grep -q "ignoring XDG_SEAT='seat0;rm'" "${T}/logger.calls" && grep -q "ignoring XDG_VTNR='x'" "${T}/logger.calls" || die "malformed seat variables were not logged"
grep -q 'XDG_SESSION_ID=c2 gamescope' "${T}/box.calls" && ! grep -q 'XDG_SEAT\|XDG_VTNR' "${T}/box.calls" || die "a malformed or unset seat variable reached the command: $(cat "${T}/box.calls")"
echo "ok session: seat variables passed, unset ones omitted, malformed ones logged and left out"

# 3c. what the box command really does: run the composed string with stub gamescope/sudo and a fake box root. The host system bus is linked into the box (one sudo -n sh -c call)
# only when the box has no system bus of its own and the host socket exists; the capability-bearing gamescope ignores DBUS_SYSTEM_BUS_ADDRESS, so it is never set
reset
mkdir -p "${T}/bin2" "${T}/fakeroot"
printf '#!/bin/bash\nfor v in DBUS_SYSTEM_BUS_ADDRESS LIBSEAT_BACKEND XDG_SEAT XDG_SESSION_ID; do [ -z "${!v+x}" ] || echo "$v=${!v}"; done > "%s/gs-env"\n' "${T}" > "${T}/bin2/gamescope"
printf '#!/bin/bash\necho "$*" >> "%s/sudo.calls"\n[ "$2" = sh ] || exit 1\nshift\nexec "$@"\n' "${T}" > "${T}/bin2/sudo"; chmod +x "${T}/bin2/"*
python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "${T}/fakeroot/host-bus"
sed -i 's|^echo "\$\*" >> "\${T}/box.calls"|[ -z "${STUB_RUN_INNER:-}" ] \|\| { rm -f "${T}/gs-env"; PATH="${T}/bin2:${PATH}" sh -c "${@: -1}"; exit $?; }\necho "$*" >> "${T}/box.calls"|' "${T}/bin/distrobox"
rm -f "${T}/sudo.calls"
"${E[@]}" STUB_RUN_INNER=1 XDG_SESSION_ID=c2 XDG_SEAT=seat0 DAKOTA_STEAMOS_HOST_BUS="${T}/fakeroot/host-bus" DAKOTA_STEAMOS_BOX_BUS="${T}/fakeroot/run/dbus/system_bus_socket" "${lib}/steamos-session" 2> "${T}/session.err"
grep -qx 'LIBSEAT_BACKEND=logind' "${T}/gs-env" && grep -qx 'XDG_SESSION_ID=c2' "${T}/gs-env" || die "gamescope did not get the seat environment: $(cat "${T}/gs-env" 2>/dev/null)"
! grep -q DBUS_SYSTEM_BUS_ADDRESS "${T}/gs-env" || die "DBUS_SYSTEM_BUS_ADDRESS must not be set (gamescope's file capability makes it ignored)"
[ "$(readlink "${T}/fakeroot/run/dbus/system_bus_socket")" = "${T}/fakeroot/host-bus" ] || die "the host bus was not linked into the box"
[ "$(grep -c 'sh -c mkdir' "${T}/sudo.calls")" -eq 1 ] || die "expected exactly one sudo -n sh -c link call: $(cat "${T}/sudo.calls")"
rm -rf "${T}/fakeroot/run"; rm -f "${T}/sudo.calls"
python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "${T}/fakeroot/box-bus"
"${E[@]}" STUB_RUN_INNER=1 DAKOTA_STEAMOS_HOST_BUS="${T}/fakeroot/host-bus" DAKOTA_STEAMOS_BOX_BUS="${T}/fakeroot/box-bus" "${lib}/steamos-session" 2> "${T}/session.err"
! grep -q 'sh -c mkdir' "${T}/sudo.calls" 2>/dev/null || die "no link call when the box has its own system bus"
"${E[@]}" STUB_RUN_INNER=1 DAKOTA_STEAMOS_HOST_BUS="${T}/fakeroot/absent" DAKOTA_STEAMOS_BOX_BUS="${T}/fakeroot/run/dbus/system_bus_socket" "${lib}/steamos-session" 2> "${T}/session.err"
! grep -q 'sh -c mkdir' "${T}/sudo.calls" 2>/dev/null || die "no link call when the host socket does not exist"
# a failing sudo is reported on stderr and gamescope is still started
printf '#!/bin/bash\nexit 1\n' > "${T}/bin2/sudo"
"${E[@]}" STUB_RUN_INNER=1 DAKOTA_STEAMOS_HOST_BUS="${T}/fakeroot/host-bus" DAKOTA_STEAMOS_BOX_BUS="${T}/fakeroot/run/dbus/system_bus_socket" "${lib}/steamos-session" 2> "${T}/session.err"
grep -q "could not link .* in the box (sudo -n sh -c failed)" "${T}/session.err" || die "a failing sudo link was not reported: $(cat "${T}/session.err")"
echo "ok session: the host system bus is linked into the box (sudo -n sh -c) only when needed, no DBUS_SYSTEM_BUS_ADDRESS, a failing sudo is reported"

# 3d. STEAMOS_DEBUG adds libseat's debug level and logs the environment; off by default
reset; printf 'STEAMOS_DEBUG=1\n' > "${T}/userenv/10-steamos-session.conf"
session XDG_SESSION_ID=c2 || die "the wrapper failed with debug on"
grep -q 'LIBSEAT_LOGLEVEL=debug' "${T}/box.calls" && grep -q 'debug: environment passed to gamescope: .*XDG_SESSION_ID=c2' "${T}/logger.calls" || die "debug did not add the loglevel and the log line"
reset; session || die "wrapper failed"; ! grep -q LIBSEAT_LOGLEVEL "${T}/box.calls" || die "the debug level is on by default"
echo "ok session: STEAMOS_DEBUG adds LIBSEAT_LOGLEVEL=debug and logs the environment, off by default"

# 3e. gamescope dying within seconds: one clear line
reset; session STUB_GAMESCOPE_RC=1 && die "a failing gamescope must make the wrapper exit non-zero"
grep -q "exited with 1 within 5 seconds" "${T}/logger.calls" && grep -q "journalctl -b -t dakota-steamos-session" "${T}/logger.calls" || die "no quick-exit line"
echo "ok session: a quick gamescope failure is logged with where to look"

# 4. a missing box (or no steam/gamescope in it): a clear log line, exit non-zero, nothing started, no run file
reset
reset
"${E[@]}" STUB_BOX=missing "${lib}/steamos-session" 2> "${T}/session.err"
[ $? -ne 0 ] || die "a missing box must exit non-zero"
grep -q "missing or has no /usr/bin/steam or no gamescope" "${T}/logger.calls" || die "the missing box was not logged clearly"
[ ! -e "${T}/box.calls" ] || die "gamescope was started although the box check failed"
[ ! -e "${T}/xdg/dakota-steamos-session.run" ] || die "a run file exists for a session that never started"
echo "ok session: missing box logged, exit non-zero, nothing started"

# 5. the scheduler on: lavd during the session, the boot choice back afterwards (boot none, then boot rusty); off by default
reset; printf 'GAMESCOPE_SESSION_SCHED=lavd\n' > "${T}/userenv/10-steamos-session.conf"
session || die "the wrapper failed with the scheduler on"
[ "$(sed 's/_1.0_x86_64//' "${T}/ops-during")" = lavd ] || die "lavd was not active during the session (saw: $(cat "${T}/ops-during" 2>/dev/null))"
[ ! -s "${T}/sys/root/ops" ] || die "the kernel default scheduler was not restored after the session"
reset; printf 'GAMESCOPE_SESSION_SCHED=lavd\n' > "${T}/userenv/10-steamos-session.conf"; touch "${T}/enabled/rusty"; echo rusty_1.0_x86_64 > "${T}/sys/root/ops"
session || die "the wrapper failed with the scheduler on and a boot scheduler"
[ "$(sed 's/_1.0_x86_64//' "${T}/ops-during")" = lavd ] || die "lavd was not active during the session (boot rusty)"
[ "$(sed 's/_1.0_x86_64//' "${T}/sys/root/ops")" = rusty ] || die "the boot scheduler rusty was not restored"
reset; printf 'GAMESCOPE_SESSION_SCHED=bogus\n' > "${T}/userenv/10-steamos-session.conf"
session || die "the wrapper failed with an unknown scheduler"
grep -q "ignoring GAMESCOPE_SESSION_SCHED='bogus'" "${T}/logger.calls" || die "an unknown scheduler was not logged"
[ ! -e "${T}/systemctl.calls" ] || die "an unknown scheduler must not reach systemctl"
echo "ok session: scheduler on and restored (boot none and boot rusty), unknown name ignored"

# 5b. the graphical session target: stopped once (both targets, --no-block) when still active at the end, untouched when inactive
reset
session STUB_GS=active || die "the wrapper failed with an active graphical-session.target"
[ "$(grep -c ' stop ' "${T}/user.calls")" -eq 1 ] && grep -qx -- '--user --no-block stop graphical-session.target graphical-session-pre.target' "${T}/user.calls" || die "expected exactly one stop of both targets with --no-block: $(cat "${T}/user.calls")"
grep -q "graphical-session.target is still active" "${T}/logger.calls" || die "the stop was not logged"
reset
session || die "the wrapper failed with an inactive graphical-session.target"
if grep -q ' stop ' "${T}/user.calls" 2>/dev/null; then die "an inactive graphical-session.target must not be stopped: $(cat "${T}/user.calls")"; fi
echo "ok session: graphical-session.target stopped once when active, not touched when inactive"

# 6. steamos-exit
# The run file the wrapper writes (its pid and its child's); fake_proc PID fakes /proc/PID/cmdline
# of the wrapper; exitrun runs steamos-exit, which must always exit 0.
runfile=${T}/xdg/dakota-steamos-session.run
fake_proc() { mkdir -p "${T}/proc/$1"; printf 'bash\0/usr/libexec/dakota-layers/steamos-session\0' > "${T}/proc/$1/cmdline"; }
exitrun() { "${E[@]}" "$@" "${lib}/steamos-exit" > "${T}/exit.out" 2>&1; local rc=$?; [ "${rc}" -eq 0 ] || die "steamos-exit exited ${rc}, it must always exit 0"; }
reset; exitrun
grep -q "no SteamOS session is running" "${T}/exit.out" || die "no clear message without a session"
[ ! -e "${T}/box.shutdown" ] || die "steam -shutdown ran without a session"
echo "ok exit: no session running"

reset; fake_proc 4242; printf 'wrapper=4242\nchild=4243\n' > "${runfile}"; echo 4242 > "${T}/alive"
exitrun STUB_SHUTDOWN_ENDS=1
grep -q 'enter -n steambox -- steam -shutdown' "${T}/box.shutdown" || die "steam -shutdown was not run in the box"
if grep -q TERM "${T}/kill.calls" 2>/dev/null; then die "SIGTERM was sent although the session ended: $(cat "${T}/kill.calls")"; fi
echo "ok exit: steam -shutdown ends the session, no SIGTERM"

reset; fake_proc 4242; printf 'wrapper=4242\nchild=4243\n' > "${runfile}"; echo 4242 > "${T}/alive"
exitrun
grep -q -- '-TERM 4243' "${T}/kill.calls" && grep -q -- '-TERM 4242' "${T}/kill.calls" || die "the session processes did not get SIGTERM: $(cat "${T}/kill.calls")"
[ "$(grep -c -- '-TERM' "${T}/kill.calls")" -eq 2 ] || die "SIGTERM went to other pids than the run file's: $(cat "${T}/kill.calls")"
echo "ok exit: a session that stays gets SIGTERM, only the pids of the run file"

reset; printf 'wrapper=9999\nchild=9998\n' > "${runfile}"
exitrun
[ ! -e "${runfile}" ] || die "a stale run file was not removed"
[ ! -e "${T}/box.shutdown" ] || die "steam -shutdown ran for a stale run file"
if grep -q TERM "${T}/kill.calls" 2>/dev/null; then die "SIGTERM for a dead pid"; fi
reset; fake_proc 4242; printf 'wrapper=4242\nchild=4243\n' > "${runfile}"; echo 4242 > "${T}/alive"; printf 'bash\0some-other-program\0' > "${T}/proc/4242/cmdline"
exitrun
if grep -q TERM "${T}/kill.calls" 2>/dev/null; then die "SIGTERM for a recycled pid that is not the session wrapper"; fi
echo "ok exit: stale run file (dead or recycled pid) ignored and removed, nothing signalled"

# 7. the recipe script: write, keep other lines, idempotence, replace with backup, show, reset, dry run, no mode without a session
# The recipe script runs in its own scrubbed environment with the config file in a temp dir.
rc_env=(env -i PATH="${T}/bin:/usr/bin:/bin" HOME="${T}/home" STEAMOS_SESSION_CONF="${T}/rec/10-steamos-session.conf" TMPDIR="${T}")
r() { "${rc_env[@]}" bash "${rec}" "$@"; }
rm -rf "${T}/rec"
r --help > /dev/null || die "--help failed"
r > /dev/null 2>&1; [ $? -eq 1 ] || die "without a session and without a mode it must fail with exit 1"
r 5120x2160@120 --dry-run > "${T}/o"; [ ! -e "${T}/rec" ] || die "--dry-run wrote"
r 5120x2160@120 > /dev/null || die "writing failed"
grep -qx 'SCREEN_WIDTH=5120' "${T}/rec/10-steamos-session.conf" && grep -qx 'SCREEN_HEIGHT=2160' "${T}/rec/10-steamos-session.conf" && grep -qx 'REFRESH_RATE=120' "${T}/rec/10-steamos-session.conf" || die "the block is wrong"
echo 'ADAPTIVE_SYNC=1' >> "${T}/rec/10-steamos-session.conf"
r 5120x2160@120 | grep -q 'already has' || die "a second identical run must say already"
r 3840x2160@60 > /dev/null || die "replacing failed"
grep -qx 'REFRESH_RATE=60' "${T}/rec/10-steamos-session.conf" && grep -qx 'ADAPTIVE_SYNC=1' "${T}/rec/10-steamos-session.conf" || die "replace lost the user's line or kept the old block"
[ "$(ls "${T}/rec" | grep -c bak)" -ge 1 ] || die "no backup of a changed file"
r --show | grep -q 'REFRESH_RATE=60' || die "--show does not print the block"
r --reset > /dev/null; grep -qx 'ADAPTIVE_SYNC=1' "${T}/rec/10-steamos-session.conf" && ! grep -q SCREEN_WIDTH "${T}/rec/10-steamos-session.conf" || die "--reset removed the wrong lines"
rm -f "${T}/rec/"*; r 1920x1080@60 > /dev/null; r --reset > /dev/null; [ ! -e "${T}/rec/10-steamos-session.conf" ] || die "--reset must delete a file that holds only the block"
echo "ok recipe script: help, no-mode failure, write, idempotence, replace with backup, show, reset, dry run"

[ ! -e "${T}/forbidden.calls" ] || die "a forbidden tool was called: $(cat "${T}/forbidden.calls")"
echo "ok no forbidden tool called"
