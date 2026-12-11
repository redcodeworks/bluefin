#!/usr/bin/env bash
# `ujust scheduler` (recipe in /usr/share/ublue-os/just/60-custom.just): choose the sched_ext
# scheduler at boot and while GameMode runs.
#
# Ported from octarine-os; the registry is /usr/share/dakota-layers/schedulers.d (generated at
# image build from schedulers.tsv). Paths can be moved with SCHEDULER_* variables for the
# tests.
set -uo pipefail

# The shared menu helpers; without them menu_one reports "no menu" (status 3) and
# menu_confirm answers no.
menu_lib="${OCTARINE_MENU_LIB:-/usr/share/dakota-layers/lib/menu.sh}"
# shellcheck source=/dev/null
if [ -r "$menu_lib" ]; then . "$menu_lib"; fi
if ! declare -F menu_ready_one >/dev/null; then
    menu_one() { return 3; }
    menu_confirm() { return 1; }
    menu_title() { printf '%s\n' "$1"; }
fi

# Locations (overridable for the tests): the registry, the kernel's sched_ext sysfs directory,
# the state directory with the markers, and the per-user GameMode choice file.
registry="${SCHEDULER_REGISTRY:-/usr/share/dakota-layers/schedulers.d}"
sysfs="${SCHEDULER_SYSFS:-/sys/kernel/sched_ext}"
state_dir="${SCHEDULER_STATE_DIR:-/var/lib/dakota-layers}"
conf="${SCHEDULER_USER_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/dakota-layers/scheduler.conf}"
usage="Usage: ujust scheduler [--boot NAME|none] [--gamemode skip|none|NAME] [--restore] [--status] [--list] [--yes|--no] [-h|--help]"

# boot_want / gm_want: what was asked for with --boot / --gamemode; action: status, restore or
# list (empty: change settings); mode: ask, yes or no (--no only prints the plan).
boot_want=""
gm_want=""
action=""
mode=ask
while [ "$#" -gt 0 ]; do
    case "$1" in
        --boot)
            shift
            if [ "$#" -eq 0 ]; then
                echo "--boot needs NAME or none" >&2
                echo "$usage" >&2
                exit 2
            fi
            boot_want=$1
            ;;
        --boot=*) boot_want=${1#--boot=} ;;
        --gamemode)
            shift
            if [ "$#" -eq 0 ]; then
                echo "--gamemode needs skip, none or NAME" >&2
                echo "$usage" >&2
                exit 2
            fi
            gm_want=$1
            ;;
        --gamemode=*) gm_want=${1#--gamemode=} ;;
        --status) action=status ;;
        --restore) action=restore ;;
        --list) action=list ;;
        --yes) mode=yes ;;
        --no) mode=no ;;
        help | --help | -h)
            printf '%s\n' 'Choose the sched_ext CPU scheduler (BPF schedulers that replace the kernel'\''s default, EEVDF, while loaded). `ujust scheduler [--boot NAME|none] [--gamemode skip|none|NAME] [--restore] [--status] [--list] [--yes|--no]`. Everything ships off: no scheduler runs until you choose one. Step 1, at boot: none or one of the shipped schedulers; it is enabled as the system unit scx@NAME.service and started now and checked: it counts as applied only when it really runs (system setting; sudo is primed once, a security-key touch per command is possible; never retried, the exact command is printed when it fails; the previous scheduler is switched off only after the new one runs, and is restored if it does not). Step 2, while GameMode is active: skip (do not switch), none (the default scheduler during games) or a scheduler; stored in ~/.config/dakota-layers/scheduler.conf as GAMEMODE_SCHED=..., no sudo; the GameMode hooks switch when a game starts and restore the boot choice when the last game ends (the hooks in /etc/gamemode.ini). Without options on a terminal both steps are asked, each option with its description. --status shows the sched_ext state, the active scheduler, the boot unit, the GameMode choice and any scheduler disabled after repeated load failures on this kernel; --list shows every shipped scheduler with its full description; --restore puts the machine back on the boot choice (start the enabled instance and stop any other one, or stop every running scheduler when none is enabled), for the case that gamemoded died during a game and the game-time scheduler stayed active; --no only prints the plan. NAME is the scheduler without the scx_ prefix (rusty, lavd, cake, bpfland, cosmos, flash, p2dq). Switching by hand needs no prompt: systemctl start scx@NAME.service. Undo: ujust scheduler --boot none --gamemode skip. Not applicable on a kernel without sched_ext. Whether a scheduler loads on your kernel and hardware is not verified in the image build: if one fails to load three times in a row it is disabled for that kernel (the marker is in /var/lib/dakota-layers/scx-disabled) and the default scheduler stays.'
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            echo "$usage" >&2
            exit 2
            ;;
    esac
    shift
done

# the registry: one file per scheduler (instance name = file name without .conf)
# reg_get FILE KEY: the value of the first KEY=value line (awk: the text after "KEY=").
reg_get() { awk -v k="$2" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$1"; }

# Parallel arrays: instance name, description and minimum kernel of each scheduler.
inst=()
desc=()
mink=()
for f in "$registry"/*.conf; do
    [ -f "$f" ] || continue
    b=${f##*/}
    inst+=("${b%.conf}")
    desc+=("$(reg_get "$f" DESCRIPTION)")
    mink+=("$(reg_get "$f" MIN_KERNEL)")
done
if [ "${#inst[@]}" -eq 0 ]; then
    echo "No schedulers are registered in $registry (this image ships none)." >&2
    exit 1
fi

# is_inst NAME: true when NAME is a registered instance.
is_inst() {
    local x
    for x in "${inst[@]}"; do
        [ "$x" = "$1" ] && return 0
    done
    return 1
}

# desc_of NAME: the description of an instance.
desc_of() {
    local k
    for k in "${!inst[@]}"; do
        [ "${inst[$k]}" = "$1" ] && {
            printf '%s' "${desc[$k]}"
            return
        }
    done
}

# short TEXT [MAX]: TEXT cut to MAX characters (default 76) with an ellipsis.
short() {
    local t=$1 max=${2:-76}
    if [ "${#t}" -gt "$max" ]; then t="${t:0:$((max - 1))}…"; fi
    printf '%s' "$t"
}

# The instance names joined with spaces (IFS in a command substitution subshell).
names_list="$(IFS=' '; echo "${inst[*]}")"

# --list: every shipped scheduler with its description.
if [ "$action" = list ]; then
    echo "Shipped schedulers (use the name on the left; --boot NAME, --gamemode NAME):"
    for k in "${!inst[@]}"; do
        printf '  %-9s scx_%-9s minimum kernel: %-4s %s\n' "${inst[$k]}" "${inst[$k]}" "${mink[$k]:-any}" "${desc[$k]}"
    done
    echo "  none      the kernel's default scheduler (EEVDF)"
    echo "  skip      (--gamemode only) do not switch when a game starts"
    exit 0
fi

# Everything below changes or shows per-user settings: run as the user, sudo is used when needed.
if [ "$(id -u)" = 0 ]; then
    echo "Run this as your user, not as root: it writes your GameMode choice, and the boot step asks for sudo itself." >&2
    exit 1
fi

# validate names before anything else
if [ -n "$boot_want" ] && [ "$boot_want" != none ] && ! is_inst "$boot_want"; then
    echo "Unknown scheduler for --boot: '$boot_want'. Known: none $names_list" >&2
    exit 2
fi
if [ -n "$gm_want" ] && [ "$gm_want" != none ] && [ "$gm_want" != skip ] && ! is_inst "$gm_want"; then
    echo "Unknown choice for --gamemode: '$gm_want'. Known: skip none $names_list" >&2
    exit 2
fi

# Without sched_ext in the kernel there is nothing to configure.
if [ ! -d "$sysfs" ]; then
    echo "Not applicable: this kernel has no sched_ext ($sysfs is missing)."
    exit 0
fi

# sched_state: the sched_ext state reported by the kernel ("unknown" when unreadable).
sched_state() { cat "$sysfs/state" 2>/dev/null || echo unknown; }

# ops_inst OPS: the instance a kernel ops name belongs to (empty when none).
# the kernel's ops name carries a version suffix (rusty_1.1.4_x86_64_unknown_linux_gnu): an instance is `name` or `name_...`, longest wins
# ("${o#"${x}"_}" differs from $o exactly when $o starts with "<x>_").
ops_inst() {
    local o=$1 x best=""
    for x in "${inst[@]}"; do
        if [ "$o" = "$x" ] || [ "${o#"${x}"_}" != "$o" ]; then
            [ "${#x}" -gt "${#best}" ] && best=$x
        fi
    done
    printf '%s' "$best"
}

# active_sched: the loaded scheduler's instance; "<ops> (not one of ours)" for a foreign one;
# nothing for the kernel default.
active_sched() {
    local o i
    o=$(cat "$sysfs/root/ops" 2>/dev/null)
    [ -n "$o" ] || return 0
    i=$(ops_inst "$o")
    if [ -n "$i" ]; then echo "$i"; else echo "$o (not one of ours)"; fi
}

# enabled_insts: the instances whose scx@NAME.service is enabled, one per line.
enabled_insts() {
    local i
    for i in "${inst[@]}"; do
        [ "$(systemctl is-enabled "scx@$i.service" 2>/dev/null)" = enabled ] && echo "$i"
    done
}

# gm_current: the stored GameMode choice (skip when absent or not a registered name).
gm_current() {
    local v=""
    if [ -r "$conf" ]; then
        # The last GAMEMODE_SCHED= line wins; blanks and quote characters are removed.
        v=$(awk -F= '$1 == "GAMEMODE_SCHED" { v = $2 } END { print v }' "$conf" | tr -d '[:space:]"'"'")
    fi
    case "$v" in
        "" | skip) echo skip ;;
        none) echo none ;;
        *) if is_inst "$v"; then echo "$v"; else echo "skip"; fi ;;
    esac
}

# ---- --status: show the state, read only

if [ "$action" = status ]; then
    kern=$(uname -r)
    a=$(active_sched)
    e=$(enabled_insts | tr '\n' ' ')
    echo "sched_ext state:   $(sched_state)"
    a_txt=$a
    [ -n "$a_txt" ] || a_txt="none (the kernel default, EEVDF)"
    raw_ops=$(cat "$sysfs/root/ops" 2>/dev/null)
    [ -z "$raw_ops" ] || [ "$raw_ops" = "$a" ] || a_txt="$a_txt [kernel ops name: $raw_ops]"
    echo "active scheduler:  $a_txt"
    echo "boot choice:       ${e:-none} (the enabled scx@NAME.service)"
    echo "GameMode choice:   $(gm_current) ($conf)"
    dis=""
    # A marker file holds the kernel release it was written for.
    for i in "${inst[@]}"; do
        m="$state_dir/scx-disabled/$i"
        if [ -f "$m" ]; then
            if [ "$(head -c 200 "$m")" = "$kern" ]; then
                dis="$dis $i (disabled for this kernel $kern after repeated load failures)"
            else
                dis="$dis $i (marker for another kernel)"
            fi
        fi
    done
    echo "disabled markers: ${dis:- none}"
    cnt=""
    for i in "${inst[@]}"; do
        if [ -f "$state_dir/scx-failures/$i" ]; then cnt="$cnt $i=$(head -c 20 "$state_dir/scx-failures/$i")"; fi
    done
    echo "failure counters: ${cnt:- none} (a verified load failure counts one; the third writes the marker)"
    for i in "${inst[@]}"; do
        if [ -f "$state_dir/scx-disabled/$i" ] && [ "$(head -c 200 "$state_dir/scx-disabled/$i")" = "$kern" ]; then
            echo "  to try $i again: sudo rm -- $state_dir/scx-disabled/$i $state_dir/scx-failures/$i   (or: ujust scheduler --boot $i, which asks), then see: journalctl -u scx@$i"
        fi
    done
    # A running scheduler that is not the boot choice usually means a game-time switch (or a crashed one).
    boot_first=$(enabled_insts | head -n1)
    a_inst=$(active_sched)
    if [ -n "$a_inst" ] && [ "$a_inst" != "$boot_first" ]; then
        echo "note: the running scheduler ($a_inst) differs from the boot choice (${boot_first:-none})."
        if command -v gamemoded >/dev/null 2>&1; then
            gms=$(timeout 2 gamemoded -s 2>&1 | head -n1)
            case "$gms" in
                *"is active"* | *"are active"*) echo "      GameMode reports an active session: $gms" ;;
                "") echo "      GameMode did not answer (gamemoded -s): the hint is skipped; run ujust scheduler --restore if no game is running." ;;
                *) echo "      a game-time scheduler is active but no GameMode session is registered: run ujust scheduler --restore" ;;
            esac
        else
            echo "      GameMode state unknown (gamemoded -s is not available): if no game is running, run ujust scheduler --restore"
        fi
    fi
    exit 0
fi

# ---- --restore: back to the boot choice
if [ "$action" = restore ]; then
    boot_first=$(enabled_insts | head -n1)
    # cmds: what has to be done. With a boot choice: start it when it is not the running one and
    # stop every other active instance. Without one: stop every active instance.
    cmds=()
    if [ -n "$boot_first" ]; then
        if [ "$(active_sched)" != "$boot_first" ]; then cmds+=("systemctl start scx@$boot_first.service"); fi
        for i in "${inst[@]}"; do
            if [ "$i" != "$boot_first" ] && [ "$(systemctl is-active "scx@$i.service" 2>/dev/null)" = active ]; then
                cmds+=("systemctl stop scx@$i.service")
            fi
        done
    else
        for i in "${inst[@]}"; do
            if [ "$(systemctl is-active "scx@$i.service" 2>/dev/null)" = active ]; then
                cmds+=("systemctl stop scx@$i.service")
            fi
        done
        a=$(active_sched)
        if [ "${#cmds[@]}" -eq 0 ] && [ -n "$a" ] && is_inst "$a"; then cmds+=("systemctl stop scx@$a.service"); fi
    fi
    echo "== restore the boot choice (${boot_first:-none: the kernel default scheduler, EEVDF})"
    if [ "${#cmds[@]}" -eq 0 ]; then
        echo "Already consistent: nothing to do."
        exit 0
    fi
    printf '  %s\n' "${cmds[@]}"
    echo "Needs no prompt for the active wheel user (polkit rule); if that is refused the same command runs once through sudo (a security-key touch), never retried. Undo: ujust scheduler --gamemode NAME and start a game, or systemctl start scx@NAME.service"
    if [ "$mode" = no ]; then
        echo "Plan only."
        exit 0
    fi
    # Each command first without privileges (the polkit rule), then once through sudo. $c is
    # deliberately unquoted: it is a command line that splits into words.
    rc=0
    for c in "${cmds[@]}"; do
        if $c 2>/dev/null; then
            echo "Done: $c"
            continue
        fi
        echo "Refused without privileges; trying once through sudo: sudo $c"
        if ! sudo $c; then
            echo "Failed: sudo $c" >&2
            echo "Run it yourself when ready." >&2
            rc=1
            break
        fi
        echo "Done: sudo $c"
    done
    exit "$rc"
fi

# ---- changing settings: the current state, then the two steps
boot_cur=$(enabled_insts | head -n1)
gm_cur=$(gm_current)

# The summary at the end: step names, results and undo hints (parallel arrays); failed becomes 1
# when a step fails (the exit status).
names=()
results=()
undos=()
failed=0
# record NAME RESULT [UNDO]: add one line to the summary ("-" means no undo hint).
record() {
    names+=("$1")
    results+=("$2")
    undos+=("${3:--}")
}

# interactive: ask both steps when nothing was named and this is a terminal
if [ -z "$boot_want" ] && [ -z "$gm_want" ] && [ "$mode" = ask ]; then
    specs=()
    specs+=("none^$(short "None - the kernel's default scheduler (EEVDF)")")
    for k in "${!inst[@]}"; do specs+=("${inst[$k]}^$(short "${inst[$k]}: ${desc[$k]}")"); done
    # the current choice first (menu_one preselects the first item)
    ordered=()
    cur_id=${boot_cur:-none}
    # "${s%%^*}" is the id of a menu item "id^text".
    for s in "${specs[@]}"; do [ "${s%%^*}" = "$cur_id" ] && ordered+=("$s"); done
    for s in "${specs[@]}"; do [ "${s%%^*}" = "$cur_id" ] || ordered+=("$s"); done
    menu_title "Scheduler"
    menu_one "Scheduler at boot (now: $cur_id; first entry = keep)" "${ordered[@]}"
    rc=$?
    if [ "$rc" -eq 3 ]; then
        echo "No terminal menu available: nothing changed. Name what you want:"
        echo "$usage"
        echo "Shipped: none $names_list (ujust scheduler --list shows the descriptions)"
        exit 0
    fi
    if [ "$rc" -eq 0 ]; then boot_want=$MENU_ONE; fi

    # Second question: the scheduler while GameMode is active.
    gspecs=()
    gspecs+=("skip^$(short "Skip - do not switch when a game starts")")
    gspecs+=("none^$(short "None - the kernel's default scheduler (EEVDF) during games")")
    for k in "${!inst[@]}"; do gspecs+=("${inst[$k]}^$(short "${inst[$k]}: ${desc[$k]}")"); done
    gordered=()
    for s in "${gspecs[@]}"; do [ "${s%%^*}" = "$gm_cur" ] && gordered+=("$s"); done
    for s in "${gspecs[@]}"; do [ "${s%%^*}" = "$gm_cur" ] || gordered+=("$s"); done
    menu_one "Scheduler while GameMode is active (now: $gm_cur; first entry = keep)" "${gordered[@]}"
    if [ $? -eq 0 ]; then gm_want=$MENU_ONE; fi
    if [ -z "$boot_want" ] && [ -z "$gm_want" ]; then
        echo "Nothing chosen; nothing changed."
        exit 0
    fi
    echo "Plan: boot ${boot_want:-unchanged}, GameMode ${gm_want:-unchanged}"
    if ! menu_confirm "Apply?" y; then
        echo "Nothing changed."
        exit 0
    fi
elif [ -z "$boot_want" ] && [ -z "$gm_want" ]; then
    echo "Nothing to change. Now: boot ${boot_cur:-none}, GameMode $gm_cur. Name what you want:"
    echo "$usage"
    echo "Shipped: none $names_list (ujust scheduler --list shows the descriptions)"
    exit 0
fi

# step 1: the boot choice (system unit; sudo is primed once with sudo -v, then one command per call, never retried)
if [ -n "$boot_want" ]; then
    echo
    echo "== scheduler at boot"
    already=0
    # "already set" means enabled AND really running: the kernel reports that scheduler, and systemd says the unit is active
    # sched_active_ok NAME: true when the unit is active and the kernel reports NAME as the loaded scheduler.
    sched_active_ok() {
        [ "$(systemctl is-active "scx@$1.service" 2>/dev/null)" = active ] || return 1
        [ "$(sched_state)" = enabled ] && [ "$(active_sched)" = "$1" ]
    }
    # wait_active NAME: poll once a second, up to SCHEDULER_WAIT (default 5) seconds, until sched_active_ok.
    wait_active() {
        local t=${SCHEDULER_WAIT:-5} n=0
        while ! sched_active_ok "$1"; do
            n=$((n + 1))
            [ "$n" -gt "$t" ] && return 1
            sleep 1
        done
        return 0
    }
    # why_inactive NAME: sets why_kind (btf, marker or other) and prints the reason
    why_inactive() {
        local m="$state_dir/scx-disabled/$1" kern=${SCHEDULER_KERNEL:-$(uname -r)}
        why_kind=other
        if [ ! -e "${SCHEDULER_BTF:-/sys/kernel/btf/vmlinux}" ]; then
            why_kind=btf
            echo "  Why: this kernel exposes no BTF (${SCHEDULER_BTF:-/sys/kernel/btf/vmlinux} is missing), so scx@$1 skips itself quietly."
        elif [ -f "$m" ] && [ "$(head -c 200 "$m")" = "$kern" ]; then
            why_kind=marker
            echo "  Why: scx@$1 is disabled for this kernel ($kern) after repeated load failures (marker $m)."
        else
            echo "  Why: the unit did not become active; the last journal lines of scx@$1.service:"
            journalctl -u "scx@$1.service" -n 5 --no-pager 2>&1 | sed 's/^/    /'
        fi
    }

    # Already set: "none" with nothing enabled, or the one enabled scheduler that really runs.
    if [ "$boot_want" = none ] && [ -z "$boot_cur" ]; then already=1; fi
    if [ "$boot_want" != none ] && [ "$boot_cur" = "$boot_want" ] && [ "$(enabled_insts | wc -l)" -eq 1 ] && sched_active_ok "$boot_want"; then already=1; fi
    if [ "$already" = 1 ]; then
        echo "Already set: ${boot_want}."
        record "boot" "already done"
    else
        # others: the other enabled instances; was_enabled: whether the wanted one is already enabled.
        others=()
        for i in $(enabled_insts); do [ "$i" = "$boot_want" ] || others+=("$i"); done
        was_enabled=0
        for i in $(enabled_insts); do [ "$i" = "$boot_want" ] && was_enabled=1; done

        # The commands that will run (shown first, run below).
        cmds=()
        if [ "$boot_want" = none ]; then
            for i in "${others[@]}"; do cmds+=("sudo systemctl disable --now scx@$i.service"); done
        else
            cmds+=("sudo systemctl enable --now scx@$boot_want.service")
            for i in "${others[@]}"; do cmds+=("sudo systemctl disable --now scx@$i.service  (only after scx@$boot_want is verified running)"); done
        fi
        echo "Sets $( [ "$boot_want" = none ] && echo 'the kernel default scheduler (EEVDF)' || echo "scx_$boot_want ($(short "$(desc_of "$boot_want")" 90))") at boot. System setting: uses sudo (a security-key touch is likely for each command: one shared touch is not guaranteed, it depends on the sudo configuration); never retried."
        if [ "$was_enabled" = 1 ] && [ "$boot_want" != none ]; then
            echo "scx@$boot_want is enabled but not running: it is started now and the reason is reported if it does not run."
        fi
        for c in "${cmds[@]}"; do echo "  $c"; done
        if [ "$mode" = no ]; then
            record "boot" "plan only"
        else
            # okc: 1 while every step worked; note: the hint printed in the summary on failure.
            okc=1
            note=""
            if [ "$boot_want" = none ]; then
                sudo -v || { okc=0; echo "Failed: sudo -v (no administrator rights)" >&2; }
                for i in "${others[@]}"; do
                    [ "$okc" = 1 ] || break
                    if ! sudo systemctl disable --now "scx@$i.service"; then
                        okc=0
                        echo "Failed: sudo systemctl disable --now scx@$i.service" >&2
                        echo "Run the commands above yourself when ready." >&2
                    fi
                done
                note="run: ${cmds[*]}"
            else
                # old_running: the other instances that run now (to be started again on a rollback).
                old_running=()
                for i in "${others[@]}"; do [ "$(systemctl is-active "scx@$i.service" 2>/dev/null)" = active ] && old_running+=("$i"); done
                enable_ok=0
                if ! sudo -v; then
                    okc=0
                    echo "Failed: sudo -v (no administrator rights)" >&2
                else
                    # the new instance is enabled and started FIRST; its Conflicts= stops the running one, the old one stays enabled until the new one is verified
                    if sudo systemctl enable --now "scx@$boot_want.service"; then
                        enable_ok=1
                    else
                        okc=0
                        echo "Failed: sudo systemctl enable --now scx@$boot_want.service" >&2
                    fi
                    if [ "$enable_ok" = 1 ] && ! wait_active "$boot_want"; then
                        okc=0
                        echo "scx@$boot_want is NOT running: sched_ext reports '$(sched_state)', scheduler '$(active_sched)'." >&2
                        why_inactive "$boot_want" >&2
                        # A "disabled for this kernel" marker: offer to remove it and try again (only when asking).
                        if [ "$why_kind" = marker ]; then
                            m="$state_dir/scx-disabled/$boot_want"
                            if [ "$mode" = ask ] && menu_confirm "Remove the marker ($m) and start scx@$boot_want again?" n; then
                                if sudo rm -- "$m" && { [ ! -e "$state_dir/scx-failures/$boot_want" ] || sudo rm -- "$state_dir/scx-failures/$boot_want"; } && sudo systemctl start "scx@$boot_want.service" && wait_active "$boot_want"; then
                                    okc=1
                                    echo "Marker removed; scx@$boot_want is running."
                                fi
                            else
                                echo "  To try again anyway: sudo rm -- $m   (then: ujust scheduler --boot $boot_want). Nothing was removed." >&2
                            fi
                        fi
                    fi
                    # Success: only now are the old instances switched off.
                    if [ "$okc" = 1 ]; then
                        for i in "${others[@]}"; do
                            if ! sudo systemctl disable --now "scx@$i.service"; then
                                okc=0
                                note="scx@$boot_want runs, but scx@$i is still enabled: run sudo systemctl disable --now scx@$i.service"
                                echo "Failed: sudo systemctl disable --now scx@$i.service" >&2
                            fi
                        done
                    else
                        # roll back: the boot choice stays as it was (undo what this run enabled, start the old instance again)
                        if [ "$was_enabled" = 0 ] && [ "$(systemctl is-enabled "scx@$boot_want.service" 2>/dev/null)" = enabled ]; then
                            sudo systemctl disable --now "scx@$boot_want.service" || echo "Failed: sudo systemctl disable --now scx@$boot_want.service (run it yourself)" >&2
                        fi
                        rest=""
                        for i in "${old_running[@]}"; do
                            if [ "$(systemctl is-active "scx@$i.service" 2>/dev/null)" != active ]; then
                                if sudo systemctl start "scx@$i.service"; then
                                    rest="$rest $i"
                                else
                                    echo "Failed: sudo systemctl start scx@$i.service (run it yourself)" >&2
                                fi
                            fi
                        done
                        [ -n "$rest" ] && echo "Restored the previous scheduler:$rest (scx@$boot_want is not kept at boot)." >&2
                        [ "$was_enabled" = 0 ] && [ "$(systemctl is-enabled "scx@$boot_want.service" 2>/dev/null)" != enabled ] && echo "scx@$boot_want was disabled again; the boot choice is as before." >&2
                    fi
                fi
                [ -n "$note" ] || note="run: ${cmds[0]#sudo }"
            fi

            # Record the outcome for the summary.
            if [ "$okc" = 1 ]; then
                record "boot" "applied" "ujust scheduler --boot ${boot_cur:-none}"
            else
                failed=1
                record "boot" FAILED "$note"
            fi
        fi
    fi
fi

# step 2: the GameMode choice (a user file, no sudo)
if [ -n "$gm_want" ]; then
    echo
    echo "== scheduler while GameMode is active"
    if [ "$gm_want" = "$gm_cur" ] && [ -f "$conf" ]; then
        echo "Already set: ${gm_want}."
        record "gamemode" "already done"
    else
        echo "Writes GAMEMODE_SCHED=$gm_want to $conf (no sudo). The GameMode hooks read it when a game starts."
        if [ "$mode" = no ]; then
            record "gamemode" "plan only"
        else
            mkdir -p "$(dirname "$conf")" || true
            # Write into a temporary file next to the target, then move it into place.
            tmp=$(mktemp "$conf.XXXXXX" 2>/dev/null)
            # no temp file left behind on Ctrl-C or termination (removed again after the move: the file is gone then)
            trap 'rm -f -- "${tmp:-}"' EXIT
            trap 'exit 130' INT
            trap 'exit 143' TERM
            if [ -n "$tmp" ]; then
                # Keep the other lines of an existing file, or start with a comment line.
                if [ -f "$conf" ]; then grep -v '^GAMEMODE_SCHED=' "$conf" >"$tmp" || true; else
                    printf '%s\n' "# Written by ujust scheduler. GAMEMODE_SCHED=skip|none|<scheduler name> (see ujust scheduler --list); absent means skip." >"$tmp"
                fi
                printf 'GAMEMODE_SCHED=%s\n' "$gm_want" >>"$tmp"
            fi
            if [ -n "$tmp" ] && mv -f -- "$tmp" "$conf"; then
                record "gamemode" applied "ujust scheduler --gamemode $gm_cur"
            else
                rm -f -- "$tmp" 2>/dev/null
                echo "Failed: could not write $conf" >&2
                failed=1
                record "gamemode" FAILED
            fi
        fi
    fi
fi

echo
echo "== Summary"
# One line per step with its result, then the undo hints.
for k in "${!names[@]}"; do printf '  %-10s %s\n' "${names[$k]}" "${results[$k]}"; done
echo "To undo:"
for k in "${!names[@]}"; do [ "${undos[$k]}" != - ] && echo "  ${names[$k]}: ${undos[$k]}"; done
exit "$failed"
