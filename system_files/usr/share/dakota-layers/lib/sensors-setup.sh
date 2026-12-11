#!/bin/bash
# Ported from octarine-os (60-custom.just, recipe sensors-setup) for Dakota; see /usr/share/ublue-os/just/60-custom.just.
set -uo pipefail

# The shared menu helpers; optional. Without them menu_confirm answers "no" (the default).
menu_lib="${OCTARINE_MENU_LIB:-/usr/share/dakota-layers/lib/menu.sh}"
# shellcheck source=/dev/null
if [ -r "$menu_lib" ]; then . "$menu_lib"; fi
if ! declare -F menu_confirm >/dev/null; then menu_confirm() { return 1; }; fi

# mode: ask, yes or no (--no only shows the plan); redetect: 1 probes again although the module list exists.
mode=ask
redetect=0
for a in "$@"; do
    case "$a" in
        help | --help | -h)
            printf '%s\n' 'Make the fan, pump and temperature chip of this board visible to Linux. `ujust sensors-setup [--redetect] [--yes|--no]`. When the module list of an earlier run exists it says so and does nothing (no sudo, no probe); --redetect probes again. --yes never moves an older hand-made nct6775.conf aside: only the question (without --yes) does. Some boards (many ASUS and other desktop boards) hide their fan headers until the kernel module of the Super I/O chip is loaded; the module depends on the chip (nct6775, it87, ...), so the image does not load any by default. This recipe runs `sensors-detect --auto` from lm_sensors (uses sudo once, YubiKey touch; sensors-detect also writes /etc/sysconfig/lm_sensors and /etc/modprobe.d/lm_sensors.conf and enables lm_sensors.service, which is how Fedora packages it), reads the modules it found, writes them to /etc/modules-load.d/octarine-sensors.conf, loads them now and shows the `sensors` fan and temperature lines. --yes asks nothing (a different existing file is replaced after a timestamped backup, and the older hand-made nct6775.conf is replaced too); --no only shows the plan and the current state and changes nothing. The setting lives in /etc and the driver ships with the kernel, so it survives image updates: do NOT re-run it after an update, only after a hardware change (new board or chip). Some boards also need the kernel argument acpi_enforce_resources=lax; this recipe does not set it.'
            exit 0
            ;;
        --redetect) redetect=1 ;;
        --yes) mode=yes ;;
        --no) mode=no ;;
        *)
            echo "Unknown argument: $a (use --redetect, --yes, --no or --help)" >&2
            exit 1
            ;;
    esac
done

# Files (overridable for tests): what sensors-detect writes, the modules-load.d drop-in this
# recipe writes (target) and the older hand-made name (legacy).
sysconfig=${OCTARINE_SENSORS_SYSCONFIG:-/etc/sysconfig/lm_sensors}
dir=${OCTARINE_MODULES_LOAD_DIR:-/etc/modules-load.d}
target="$dir/octarine-sensors.conf"
legacy="$dir/nct6775.conf"

if ! command -v sensors-detect >/dev/null 2>&1; then
    echo "sensors-detect is not installed (package lm_sensors, part of the image's optional packages); nothing changed." >&2
    exit 1
fi

[ -e "$target" ] && echo "Existing: $target"
[ -e "$legacy" ] && echo "Existing (older hand-made name): $legacy"

# An earlier run left its module list: do nothing unless --redetect was given.
if [ -e "$target" ] && [ "$redetect" = 0 ]; then
    echo "Already done: $target exists (written by an earlier run); nothing was probed. Run 'ujust sensors-setup --redetect' to probe the hardware again."
    exit 0
fi

echo "Plan: run 'sudo sensors-detect --auto', write the modules it finds to $target, load them with modprobe, show the sensors."
if [ "$mode" = no ]; then
    echo "(--no: nothing was run or changed)"
    exit 0
fi
if [ "$mode" = ask ]; then
    menu_confirm "Probe the hardware with sensors-detect --auto and write the module list?" n || {
        echo "Left as it is."
        exit 0
    }
fi

# Step 1 (sudo): probe the hardware; sensors-detect --auto answers its own questions.
echo "== Step with sudo (YubiKey touch; not retried): sensors-detect --auto"
if ! sudo -v; then
    echo "sudo failed. Run it yourself, then re-run this recipe: sudo sensors-detect --auto" >&2
    exit 1
fi
# Keep its output and exit status; show the tail only when it failed.
detect_out=$(sudo sensors-detect --auto 2>&1)
detect_rc=$?
if [ "$detect_rc" -ne 0 ]; then
    printf '%s\n' "$detect_out" | tail -n 15 >&2
    echo "sensors-detect failed (exit $detect_rc). Nothing was written. Re-run: sudo sensors-detect --auto" >&2
    exit 1
fi

# Nothing to load: say so and stop.
if printf '%s\n' "$detect_out" | grep -qE 'no sensors were detected|No modules to load'; then
    echo "No sensor chip needs a driver on this machine; nothing written. (If your fan headers are still missing, the chip may be unsupported or need acpi_enforce_resources=lax, which this recipe does not set.)"
    exit 0
fi

# Collect the module names from BUS_MODULES and HWMON_MODULES of /etc/sysconfig/lm_sensors
# (lines like VAR="mod1 mod2"; the sed prints the text between the quotes), without duplicates
# and only names made of letters, digits, "_" and "-".
mods=()
if [ -r "$sysconfig" ]; then
    for var in BUS_MODULES HWMON_MODULES; do
        val=$(sed -n "s/^${var}=\"\\(.*\\)\"[[:space:]]*\$/\\1/p" "$sysconfig" | tail -n 1)
        for m in $val; do
            case "$m" in
                *[!A-Za-z0-9_-]* | "") echo "Ignoring an odd module name in $sysconfig: $m" >&2 ;;
                *)
                    # add the module unless it is already in the list
                    case " ${mods[*]:-} " in *" $m "*) ;; *) mods+=("$m") ;; esac
                    ;;
            esac
        done
    done
fi
if [ "${#mods[@]}" -eq 0 ]; then
    echo "sensors-detect found chips but listed no module to load (their drivers load by themselves); nothing written."
    exit 0
fi

echo "Modules to load: ${mods[*]}"

# Build the new file in a temporary one (removed on exit) and compare it with the target.
new=$(mktemp)
trap 'rm -f -- "$new"' EXIT
{
    echo "# Written by 'ujust sensors-setup' (sensors-detect --auto): drivers for this board's fan and temperature chips."
    echo "# Undo: sudo rm $target ; then 'sudo modprobe -r <module>' or reboot."
    printf '%s\n' "${mods[@]}"
} >"$new"

# failed becomes 1 when a privileged step fails (the exit status); ts stamps the backups.
failed=0
ts=$(date +%Y%m%d-%H%M%S)
if [ -e "$target" ] && cmp -s "$new" "$target"; then
    echo "Already done: $target has exactly this content."
else
    replace=1
    if [ -e "$target" ]; then
        echo "== $target exists and differs:"
        diff -u "$target" "$new" || true
        if [ "$mode" = ask ]; then
            menu_confirm "Replace it (a backup is kept)?" n || {
                replace=0
                echo "Kept the existing file."
            }
        fi
    fi
    if [ "$replace" = 1 ]; then
        if [ -e "$target" ]; then
            sudo cp -p "$target" "$target.bak-$ts" || failed=1
            echo "Backup: $target.bak-$ts"
        fi
        # Written through sudo tee, because the target is root-owned.
        if sudo tee "$target" <"$new" >/dev/null; then
            echo "Wrote $target"
        else
            echo "Could not write $target. Run: sudo tee $target" >&2
            failed=1
        fi
    fi
fi

# The older hand-made file also loads modules: offer to move it aside (never with --yes).
if [ -e "$legacy" ]; then
    echo "Note: the older hand-made file $legacy exists; it loads modules too."
    doit=0
    # only the question moves it: --yes never touches a file the user made by hand
    if [ "$mode" = yes ]; then
        echo "Left $legacy alone (--yes does not move a hand-made file; run without --yes to be asked)."
    elif menu_confirm "Replace $legacy with octarine-sensors.conf (a backup is kept)?" n; then
        doit=1
    fi
    if [ "$doit" = 1 ]; then
        if sudo mv "$legacy" "$legacy.bak-$ts"; then
            echo "Moved $legacy to $legacy.bak-$ts (undo: sudo mv it back)"
        else
            failed=1
        fi
    else
        echo "Kept $legacy."
    fi
fi

# Load the modules now.
for m in "${mods[@]}"; do
    if sudo modprobe "$m"; then
        echo "Loaded $m"
    else
        echo "Could not load $m (try: sudo modprobe $m)" >&2
        failed=1
    fi
done

# Show the fan, pump and temperature lines of `sensors` (the grep keeps the chip headers and
# the fan, pump and temp lines).
echo "== Fan and temperature lines from sensors:"
if command -v sensors >/dev/null 2>&1; then
    sensors 2>/dev/null | grep -Ei '^[A-Za-z0-9_-]+-(isa|pci|virtual|acpi|i2c)|fan[0-9]*:|pump|temp[0-9]*:|^[A-Za-z]+ *[0-9]*:.*°C' || echo "(sensors printed no fan or temperature lines)"
else
    echo "(sensors is not installed)"
fi
echo
echo "This persists across image updates (a file in /etc, the driver comes with the kernel): no need to re-run after an update, only after a hardware change."
echo "If some fan headers are still missing, some boards also need the kernel argument acpi_enforce_resources=lax; this recipe does not set it."
echo "Undo: sudo rm $target ; sudo modprobe -r ${mods[*]} ; sudo systemctl disable --now lm_sensors.service (sensors-detect enabled it)"
exit "$failed"
