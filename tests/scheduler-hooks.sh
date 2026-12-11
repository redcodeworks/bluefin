#!/usr/bin/env bash
# Behavior tests of the GameMode scheduler hook (gamemode-hook, gamemode-lib.sh) and of
# `ujust scheduler`'s script (scheduler.sh), with a stub systemctl and a fake
# sysfs/registry/config: no root, no real sched_ext. Run from tests/check.py; prints "ok ..."
# lines and exits non-zero on the first failure.
#
# Nothing here may touch the desktop, the journal or the system: every script runs under
# `env -i` (no D-Bus session, no user variables) with stubs for systemctl, notify-send,
# logger, gamemoded, journalctl, sudo, pkexec and powerprofilesctl first on PATH; the stubs
# record their arguments, and any stub that must never be called (sudo, pkexec,
# powerprofilesctl, journalctl, gamemoded) is asserted to be uncalled at the end.
set -uo pipefail

# The repository root, the hook directory and the recipe script under test.
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
lib=${root}/system_files/usr/libexec/dakota-layers
sched=${root}/system_files/usr/share/dakota-layers/lib/scheduler.sh

# T: scratch directory (removed on exit) with the fake sysfs, registry, state and stubs.
T=$(mktemp -d)
trap 'rm -rf "${T}"' EXIT
mkdir -p "${T}/reg" "${T}/sys/root" "${T}/bin" "${T}/enabled" "${T}/run" "${T}/cfg/dakota-layers"

# Three fake registry entries and a fake sysfs state.
for n in rusty lavd cake; do printf 'DESCRIPTION=%s test\nMIN_KERNEL=\n' "${n}" > "${T}/reg/${n}.conf"; done
echo enabled > "${T}/sys/state"
# stub systemctl: single unit per call (a multi-unit call fails like polkit would deny it), state kept in the fake sysfs, every call logged
cat > "${T}/bin/systemctl" <<'S'
#!/bin/bash
echo "$*" >> "${T}/calls"
[ -z "${STUB_FAIL:-}" ] || { case "$1" in start | stop) exit 1 ;; esac; }
verb=$1; unit=${2:-}
[ "$#" -le 2 ] || exit 4
name=${unit#scx@}; name=${name%.service}
case "${verb}" in
    start) echo "${name}_1.0_x86_64" > "${T}/sys/root/ops" ;;
    stop) : > "${T}/sys/root/ops" ;;
    is-enabled) [ -e "${T}/enabled/${name}" ] && echo enabled || { echo disabled; exit 1; } ;;
    is-active) if [ "$(cat "${T}/sys/root/ops" 2>/dev/null)" = "${name}_1.0_x86_64" ]; then echo active; else echo inactive; exit 3; fi ;;
esac
exit 0
S

# Stub for the power-profile step of the hook: only records the argument (start or end).
cat > "${T}/profile" <<'S'
#!/bin/sh
echo "$1" >> "${T}/profile-calls"
S

# Recording stubs for notify-send and logger.
for n in notify-send logger; do
    printf '#!/bin/sh\necho "$*" >> "%s/%s.calls"\n' "${T}" "${n}" > "${T}/bin/${n}"
done

# Stubs that must never be called: they log to forbidden.calls and fail.
for n in sudo pkexec powerprofilesctl journalctl gamemoded; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/forbidden.calls"\nexit 1\n' "${n}" "${T}" > "${T}/bin/${n}"
done
chmod +x "${T}/bin/"* "${T}/profile"
mkdir -p "${T}/home" "${T}/xdg"

# the scrubbed environment every script runs in: no DBUS_SESSION_BUS_ADDRESS, no DISPLAY, no user HOME
E=(env -i PATH="${T}/bin:/usr/bin:/bin" HOME="${T}/home" XDG_RUNTIME_DIR="${T}/xdg" T="${T}"
    DAKOTA_SCX_REGISTRY="${T}/reg" DAKOTA_SCX_SYSFS="${T}/sys" DAKOTA_SCX_STATE="${T}/st" DAKOTA_SCX_USER_CONF="${T}/cfg/dakota-layers/scheduler.conf"
    DAKOTA_SCX_RUN_DIR="${T}/run" DAKOTA_SCX_ACTIVE_WAIT=1 DAKOTA_GAMEMODE_PROFILE="${T}/profile"
    SCHEDULER_REGISTRY="${T}/reg" SCHEDULER_SYSFS="${T}/sys" SCHEDULER_STATE_DIR="${T}/st" SCHEDULER_USER_CONF="${T}/cfg/dakota-layers/scheduler.conf")
DAKOTA_SCX_USER_CONF="${T}/cfg/dakota-layers/scheduler.conf"

# die MESSAGE: report a failed check and stop.
die() {
    echo "FAIL: $*" >&2
    exit 1
}

# active: the loaded scheduler's instance name (the stub's version suffix removed).
active() { cat "${T}/sys/root/ops" 2>/dev/null | sed 's/_1.0_x86_64//'; }

# reset: back to no scheduler, nothing enabled, no recorded calls, no user choice.
reset() { : > "${T}/sys/root/ops"; rm -f "${T}/enabled/"* "${T}/calls" "${T}/notify-send.calls" "${T}/logger.calls" "${T}/profile-calls" "${T}/run/switched" "${DAKOTA_SCX_USER_CONF}"; }

# hook start|end: run the hook in the scrubbed environment; it must always exit 0.
hook() { "${E[@]}" "${lib}/gamemode-hook" "$1" 2>/dev/null; local rc=$?; [ "${rc}" -eq 0 ] || die "gamemode-hook $1 exited ${rc}, it must always exit 0"; }

# conf NAME: write the user's GameMode choice file.
conf() { printf 'GAMEMODE_SCHED=%s\n' "$1" > "${DAKOTA_SCX_USER_CONF}"; }

# 1. no choice (absent file): no scheduler call at all, the profile step still runs
reset; echo rusty_1.0_x86_64 > "${T}/sys/root/ops"; touch "${T}/enabled/rusty"
hook start; hook end
if grep -Eq '^(start|stop) ' "${T}/calls" 2>/dev/null; then die "skip must not start or stop anything: $(cat "${T}/calls")"; fi
[ "$(tr '\n' ' ' < "${T}/profile-calls")" = "start end " ] || die "profile step did not run for start and end"
[ "$(active)" = rusty ] || die "skip changed the scheduler"
echo "ok hook: no choice means no switch, profile step runs"

# 2. game scheduler lavd, boot choice none: lavd for the game, back to the default afterwards
reset; conf lavd
hook start; [ "$(active)" = lavd ] || die "start did not switch to lavd (active: $(active))"
hook end; [ -z "$(active)" ] || die "end did not return to the kernel default (active: $(active))"
[ ! -e "${T}/notify-send.calls" ] || die "a successful switch must not notify: $(cat "${T}/notify-send.calls")"
grep -q 'switched to lavd' "${T}/logger.calls" || die "the switch was not logged through logger"
echo "ok hook: lavd during the game, kernel default after (no notification, logged)"

# 3. boot choice rusty, game scheduler lavd: lavd then rusty back; every systemctl call has ONE unit
reset; conf lavd; touch "${T}/enabled/rusty"; echo rusty_1.0_x86_64 > "${T}/sys/root/ops"
hook start; [ "$(active)" = lavd ] || die "no switch to lavd (active: $(active))"
hook end; [ "$(active)" = rusty ] || die "boot scheduler rusty not restored (active: $(active))"
[ ! -e "${T}/notify-send.calls" ] || die "a successful switch and restore must not notify: $(cat "${T}/notify-send.calls")"
echo "ok hook: switch to lavd and restore the boot scheduler rusty"

# 4. game choice none: the running scheduler is stopped, the boot choice returns
reset; conf none; touch "${T}/enabled/rusty"; echo rusty_1.0_x86_64 > "${T}/sys/root/ops"
hook start; [ -z "$(active)" ] || die "none did not stop rusty"
hook end; [ "$(active)" = rusty ] || die "rusty not restored after none"
echo "ok hook: none stops the scheduler for the game, boot choice restored"

# 5. invalid name in the file is ignored (treated as skip)
reset; conf '../evil'; echo rusty_1.0_x86_64 > "${T}/sys/root/ops"
if hook start; grep -Eq '^(start|stop) ' "${T}/calls" 2>/dev/null; then die "an unregistered name must not reach systemctl"; fi
grep -q "ignoring GAMEMODE_SCHED" "${T}/logger.calls" || die "an ignored name must be logged"
[ ! -e "${T}/notify-send.calls" ] || die "an ignored name must not notify"
echo "ok hook: unregistered name ignored (logged, no notification)"

# 6. systemctl refuses everything: the hook still exits 0 and the profile step still ran
reset; conf lavd; E+=(STUB_FAIL=1); hook start; hook end; unset 'E[-1]'
grep -q start "${T}/profile-calls" || die "profile step did not run while the scheduler step failed"
[ "$(wc -l < "${T}/notify-send.calls")" -eq 1 ] || die "a failing switch must notify exactly once, got: $(cat "${T}/notify-send.calls" 2>/dev/null)"
grep -q "scheduler lavd did not start" "${T}/notify-send.calls" || die "the notification lacks the failure text: $(cat "${T}/notify-send.calls")"
echo "ok hook: failing systemctl does not stop the profile step, exit 0, exactly one notification"

# 7. ujust scheduler script: conf writer and parser, validation, --list and --help without root
reset
"${E[@]}" bash "${sched}" --list > "${T}/list.out" || die "--list failed"
for n in rusty lavd cake none skip; do grep -qw "${n}" "${T}/list.out" || die "--list lacks ${n}"; done
"${E[@]}" bash "${sched}" --help > /dev/null || die "--help failed"
if [ "$(id -u)" != 0 ]; then
    "${E[@]}" bash "${sched}" --gamemode lavd --yes > /dev/null || die "--gamemode lavd failed"
    grep -qx 'GAMEMODE_SCHED=lavd' "${DAKOTA_SCX_USER_CONF}" || die "--gamemode did not write the file"
    "${E[@]}" bash "${sched}" --status > "${T}/status.out"; cat "${T}/status.out" >&2; grep -q "GameMode choice:   lavd" "${T}/status.out" || die "--status does not show the stored choice"
    "${E[@]}" bash "${sched}" --gamemode bogus > /dev/null 2>&1; [ $? -eq 2 ] || die "an unknown scheduler must exit 2"
    "${E[@]}" bash "${sched}" --boot bogus > /dev/null 2>&1; [ $? -eq 2 ] || die "an unknown boot scheduler must exit 2"
    conf lavd; echo enabled > "${T}/sys/state"
    hook start; [ "$(active)" = lavd ] || die "the hook does not read the file the recipe writes"
fi
echo "ok scheduler.sh: list, help, writer, validation, hook reads the written file"

# nothing that must stay untouched was called (no sudo, pkexec, powerprofilesctl, journalctl, gamemoded)
[ ! -e "${T}/forbidden.calls" ] || die "a forbidden tool was called: $(cat "${T}/forbidden.calls")"
echo "ok no forbidden tool called"
