#!/bin/bash
# ujust cockpit: switch the Cockpit web service container (Quadlet cockpit-ws.container, unit
# cockpit.service) on or off. Opt-in: the image ships it disabled.
set -uo pipefail

# The shared menu helpers (gum menus, confirm prompt); optional.
menu_lib="${OCTARINE_MENU_LIB:-/usr/share/dakota-layers/lib/menu.sh}"
# shellcheck source=/dev/null
if [ -r "$menu_lib" ]; then . "$menu_lib"; fi

usage="Usage: ujust cockpit [enable|disable|status] [--yes|--no] [-h]"

# action: enable, disable or status (empty: ask); mode: ask, yes or no (--no only shows what would run).
action=""
mode=ask
for a in "$@"; do
    case "$a" in
        help | --help | -h)
            printf '%s\n' 'Cockpit web console in a container, off by default: `ujust cockpit [enable|disable|status] [--yes|--no]`. enable runs `sudo systemctl enable --now cockpit.service` (one sudo call, a security-key touch; the first start pulls quay.io/cockpit/ws, pinned by digest) and then Cockpit answers on port 9090 of THIS machine: open https://localhost:9090 (self-signed certificate; plain http on that port redirects to https). The firewall zone does not open 9090 to the network. Log in with your user name and your account password (not the YubiKey): the container logs in to the host through SSH to localhost, which is allowed for password login from 127.0.0.1 and ::1 only. disable runs `sudo systemctl disable --now cockpit.service`. status needs no root. SECURITY: the container is privileged with the host root mounted and --pid host, so a Cockpit login is a root-equivalent console. No arguments: shows the status and, on a terminal, offers a menu. --yes and --no skip the question (--no only shows what would run).'
            exit 0
            ;;
        enable | disable | status) action=$a ;;
        --yes) mode=yes ;;
        --no) mode=no ;;
        *)
            echo "Unknown argument: $a" >&2
            echo "$usage" >&2
            exit 1
            ;;
    esac
done

# sudo is used for the one change; running as root would skip the intended prompt.
if [ "$(id -u)" = 0 ]; then
    echo "Run this as your user, not as root: sudo is used for the one change." >&2
    exit 1
fi

unit=cockpit.service

# show_status: print whether the wrapper unit is enabled and whether the container service
# runs ("unknown" when systemctl prints nothing).
show_status() {
    local en ac
    en=$(systemctl is-enabled "$unit" 2>/dev/null)
    [ -n "$en" ] || en=unknown
    ac=$(systemctl is-active cockpit-ws.service 2>/dev/null)
    [ -n "$ac" ] || ac=unknown
    echo "Cockpit: $unit is $en, the container service cockpit-ws.service is $ac."
    if [ "$ac" = active ]; then
        echo "Open https://localhost:9090 (log in with your account password)."
    fi
}

# No action given: show the status and, on a terminal with gum, offer a menu; otherwise print
# the usage and stop.
if [ -z "$action" ]; then
    show_status
    if declare -F menu_ready_one >/dev/null && menu_ready_one; then
        menu_one "Cockpit" "enable^Enable and start Cockpit^0" "disable^Disable and stop Cockpit^0" "status^Only show the status^0" || exit 0
        action=${MENU_ONE:-status}
        mode=yes
    else
        echo "$usage"
        exit 0
    fi
fi

case "$action" in
    status)
        show_status
        exit 0
        ;;
    enable) verb="enable --now" ;;
    disable) verb="disable --now" ;;
esac

# $verb is deliberately unquoted: it expands to two words ("enable" "--now").
cmd=(sudo systemctl $verb "$unit")
echo "Will run: ${cmd[*]}"
[ "$action" = enable ] && echo "Privileged container with the host root mounted: a Cockpit login is a root-equivalent console."

# --no: show only. Without --yes/--no: ask (when a confirm helper exists), else tell how to run it.
if [ "$mode" = no ]; then
    echo "(--no: nothing was run or changed)"
    exit 0
fi
if [ "$mode" = ask ]; then
    if declare -F menu_confirm >/dev/null; then
        menu_confirm "Run it?" n || {
            echo "Left as it is."
            exit 0
        }
    else
        echo "Add --yes to run it." >&2
        exit 0
    fi
fi

echo "Uses sudo once (security-key touch); not retried."
if ! "${cmd[@]}"; then
    echo "Failed. Run it yourself: ${cmd[*]}   (details: journalctl -u cockpit-ws.service -b)" >&2
    exit 1
fi
show_status
