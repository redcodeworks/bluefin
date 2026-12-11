#!/bin/bash
# Ported from octarine-os (60-custom.just, recipe wake-on-lan) for Dakota; see /usr/share/ublue-os/just/60-custom.just.
set -uo pipefail
usage="Usage: ujust wake-on-lan [--yes|--no] [--status] [--off] [--nic IFACE] [-h]"

# mode: ask, yes or no (--no only prints the plan); action: on, off or status; nic_want: the
# interface named with --nic (empty: use the default route's).
mode=ask
action=on
nic_want=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --yes) mode=yes ;;
        --no) mode=no ;;
        --status) action=status ;;
        --off) action=off ;;
        --nic)
            shift
            if [ "$#" -eq 0 ]; then
                echo "--nic needs an interface" >&2
                exit 2
            fi
            nic_want=$1
            ;;
        --nic=*) nic_want=${1#--nic=} ;;
        help | --help | -h)
            printf '%s\n' 'Wake-on-LAN for the wired NIC, set through NetworkManager so it persists: `ujust wake-on-lan [--yes|--no] [--status] [--off] [--nic IFACE]`. Finds the NIC with the default route (or --nic), reads whether it supports magic-packet wake (ethtool Wake-on contains g; without ethtool or without the right to read it, the sysfs power/wakeup file is used), takes the profile that is active on the PHYSICAL device (when the NIC is a bridge port that is the port profile, not the bridge), and runs `sudo nmcli connection modify "<profile>" 802-3-ethernet.wake-on-lan magic` and `sudo nmcli device reapply <iface>` (sudo, a security-key touch, never retried; the exact commands are printed when one fails). --off sets the value ignore. --status shows the setting and the MAC address. Undo: ujust wake-on-lan --off. This only configures the operating system: also enable Wake on LAN (often named Power On By PCI-E) in the BIOS or UEFI, and switch off ErP or EuP deep-sleep savings if the machine does not wake from a full shutdown (names vary). The real test is yours: shut down, then send a magic packet from another machine (wakeonlan MAC or etherwake MAC). Some drivers reset the setting at shutdown: not verified here. No tools are installed.'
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

# sudo is used for the one change; running as root would skip the intended prompt.
if [ "$(id -u)" = 0 ]; then
    echo "Run this as your user, not as root: sudo is used for the one change." >&2
    exit 1
fi

# net_dir: sysfs network devices (overridable for tests).
net_dir="${WOL_NET_DIR:-/sys/class/net}"

# The NIC: the one given, else the device of the default route (awk prints the word after "dev").
nic="$nic_want"
if [ -z "$nic" ]; then nic=$(ip -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}'); fi
if [ -z "$nic" ]; then
    echo "No wired NIC found (no default route). Name one with --nic IFACE." >&2
    exit 1
fi
# a bridge is not the physical device: look for its port
if [ -d "$net_dir/$nic/bridge" ]; then
    port=$(ls "$net_dir/$nic/brif" 2>/dev/null | head -n1)
    if [ -n "$port" ]; then
        echo "$nic is a bridge: the physical port is $port."
        nic=$port
    fi
fi

# support: yes (ethtool shows `g`), no (readable, no `g`) or unknown (ethtool missing, or "netlink error: Operation not permitted" as a normal user)
support=unknown
if command -v ethtool >/dev/null 2>&1; then
    wline=$(ethtool "$nic" 2>/dev/null | grep -E 'Supports Wake-on:' | head -n1)
    # "${wline#*:}" is the text after the first colon: the supported wake modes ("g" = magic packet).
    if [ -n "$wline" ]; then case "${wline#*:}" in *g*) support=yes ;; *) support=no ;; esac; fi
fi
if [ "$support" = no ]; then
    echo "$nic does not report magic-packet wake support: nothing to do."
    exit 0
fi

# The NetworkManager profile active on the NIC ("--" means none), its current wake-on-lan
# setting and the MAC address.
prof=$(nmcli -g GENERAL.CONNECTION device show "$nic" 2>/dev/null)
if [ -z "$prof" ] || [ "$prof" = "--" ]; then echo "No active NetworkManager profile on $nic." >&2; exit 1; fi
cur=$(nmcli -g 802-3-ethernet.wake-on-lan connection show "$prof" 2>/dev/null | head -n1)
mac=$(cat "$net_dir/$nic/address" 2>/dev/null)

# Support could not be read without root: go on only when there is a sign that it works.
if [ "$support" = unknown ]; then
    if [ -e "$net_dir/$nic/device/power/wakeup" ] || [ "$cur" = magic ]; then
        echo "Support for magic-packet wake is not readable without root (ethtool needs privileges; 'sudo ethtool $nic' shows 'Supports Wake-on'). $net_dir/$nic/device/power/wakeup or the profile setting suggests it is available."
    else
        echo "$nic: support for magic-packet wake is not readable without root and there is no sysfs wakeup file, so there is no sign that it works: nothing to do. Check: sudo ethtool $nic"
        exit 0
    fi
fi

if [ "$action" = status ]; then
    echo "NIC $nic, profile '$prof', wake-on-lan setting: ${cur:-unknown}, MAC ${mac:-unknown}, support: $support"
    exit 0
fi

# The wanted value: magic (on) or ignore (off).
want=magic; [ "$action" = off ] && want=ignore
echo "NIC $nic (MAC ${mac:-unknown}), profile '$prof': wake-on-lan is '${cur:-unknown}', wanted '$want'."
if [ "$cur" = "$want" ]; then
    echo "Already done."
    exit 0
fi
undo_val=ignore; [ "$action" = off ] && undo_val=magic
echo "Undo: ujust wake-on-lan$([ "$action" = off ] || echo ' --off')"

# The privileged commands: c0 reads the real capability (only when it could not be read before), c1 sets
# the profile, c2 applies it to the running device.
c0=(sudo ethtool "$nic")
c1=(sudo nmcli connection modify "$prof" 802-3-ethernet.wake-on-lan "$want")
c2=(sudo nmcli device reapply "$nic")
confirm=0; [ "$support" = unknown ] && [ "$action" = on ] && command -v ethtool >/dev/null 2>&1 && confirm=1
echo "Commands (sudo, a security-key touch, never retried):"
if [ "$confirm" = 1 ]; then echo "  ${c0[*]}   (read only: confirms 'Supports Wake-on' includes g before anything is written)"; fi
echo "  ${c1[*]}"
echo "  ${c2[*]}"

if [ "$mode" = no ]; then
    echo "Plan only."
    exit 0
fi
if [ "$mode" != yes ]; then
    menu_lib="${OCTARINE_MENU_LIB:-/usr/share/dakota-layers/lib/menu.sh}"
    # shellcheck source=/dev/null
    if [ -r "$menu_lib" ]; then . "$menu_lib"; fi
    if ! declare -F menu_confirm >/dev/null || ! menu_confirm "Apply?" y; then
        echo "Nothing changed."
        exit 0
    fi
fi

# Read-only capability check through sudo before anything is written.
if [ "$confirm" = 1 ]; then
    if ! eo=$("${c0[@]}" 2>&1); then
        echo "FAILED: ${c0[*]}" >&2
        echo "Nothing was written. Run it yourself and look for 'Supports Wake-on'." >&2
        exit 1
    fi
    wl=$(grep -E 'Supports Wake-on:' <<<"$eo" | head -n1)
    case "${wl#*:}" in
        *g*) echo "Confirmed: $wl" ;;
        *)
            echo "$nic does not report magic-packet wake support (${wl:-no Wake-on line}): nothing changed."
            exit 0
            ;;
    esac
fi

# Modify the profile, then apply it to the device.
if ! "${c1[@]}"; then
    echo "FAILED: ${c1[*]}" >&2
    exit 1
fi
if ! "${c2[@]}"; then
    echo "FAILED: ${c2[*]}" >&2
    echo "The setting is saved in the profile; it applies at the next connection." >&2
    exit 1
fi
echo "Done. Check: nmcli -g 802-3-ethernet.wake-on-lan connection show '$prof'; ethtool $nic | grep Wake-on"
if [ "$action" = on ]; then
    echo "Reminder: this is the operating-system side only. Enable Wake on LAN (Power On By PCI-E) in the BIOS or UEFI, and switch off ErP or EuP if the machine does not wake from a full shutdown."
    echo "Test it: shut down, then from another machine: wakeonlan ${mac:-<MAC>}  (or etherwake ${mac:-<MAC>})"
fi
exit 0

