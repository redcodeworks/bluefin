# Personal recipes, loaded by Dakota's /usr/share/ublue-os/just/00-entry.just (import? of 60-custom.just); scripts live in /usr/share/dakota-layers.

# Copy Windows' boot files to Dakota's ESP for the boot menu (--help)
[group('System')]
[positional-arguments]
windows-boot-sync *args:
    #!/usr/bin/env bash
    set -uo pipefail
    lib=/usr/share/dakota-layers/lib/windows-boot-sync.sh
    case "${1:-}" in
        help | --help | -h) bash "$lib" --help; exit 0 ;;
    esac
    echo "Uses sudo once (YubiKey touch) to mount both EFI system partitions."
    sudo bash "$lib" "$@"

# Give your user access to USB devices by vendor: menu, checklist, udev rules (sudo)
[group('Setup')]
[positional-arguments]
device-access *args:
    #!/usr/bin/env bash
    d=/usr/share/dakota-layers
    export OCTARINE_MENU_LIB="$d/lib/menu.sh" DEVICE_ACCESS_DATA="$d/udev"
    exec bash "$d/lib/device-access.sh" "$@"

# Turn on Wake-on-LAN (magic packet) for the wired NIC through NetworkManager (--help)
[group('Setup')]
[positional-arguments]
wake-on-lan *args:
    #!/usr/bin/env bash
    d=/usr/share/dakota-layers
    export OCTARINE_MENU_LIB="$d/lib/menu.sh"
    exec bash "$d/lib/wake-on-lan.sh" "$@"

# Detect the fan and temperature chip of this board and load its driver at boot (--help)
[group('System')]
[positional-arguments]
sensors-setup *args:
    #!/usr/bin/env bash
    d=/usr/share/dakota-layers
    export OCTARINE_MENU_LIB="$d/lib/menu.sh"
    exec bash "$d/lib/sensors-setup.sh" "$@"

# Themes and icons from candy-for-gnome; no arguments opens a menu (--help)
[group('Appearance')]
[positional-arguments]
gnome-candy *args:
    #!/usr/bin/env bash
    d=/usr/share/dakota-layers
    export OCTARINE_MENU_LIB="$d/lib/menu.sh"
    exec bash "$d/lib/gnome-candy.sh" "$@"

# Add your user to the gamemode group so gamemoded may use its helpers (sudo)
[group('Setup')]
[positional-arguments]
gamemode-setup *args:
    #!/usr/bin/env bash
    set -uo pipefail
    case "${1:-}" in
        "") ;;
        help | --help | -h)
            echo "ujust gamemode-setup: adds $USER to the group gamemode (sudo usermod -aG gamemode), which gamemode's polkit rule needs for the CPU governor, split-lock and core helpers."
            echo "Log out and in again afterwards. Undo: sudo gpasswd -d $USER gamemode"
            exit 0 ;;
        *) echo "Usage: ujust gamemode-setup" >&2; exit 1 ;;
    esac
    if id -nG "$USER" | tr ' ' '\n' | grep -qx gamemode; then echo "Already done: $USER is in the group gamemode."; exit 0; fi
    echo "Uses sudo (security-key touch) to add $USER to the group gamemode."
    getent group gamemode > /dev/null || sudo systemd-sysusers || { echo "The group gamemode does not exist and systemd-sysusers failed." >&2; exit 1; }
    sudo usermod -aG gamemode "$USER" || { echo "Failed. Run it yourself: sudo usermod -aG gamemode $USER" >&2; exit 1; }
    echo "Done. Log out and in again. Undo: sudo gpasswd -d $USER gamemode"

# Choose a sched_ext CPU scheduler: at boot and while GameMode runs (--help)
[group('Setup')]
[positional-arguments]
scheduler *args:
    #!/usr/bin/env bash
    d=/usr/share/dakota-layers
    export OCTARINE_MENU_LIB="$d/lib/menu.sh"
    exec bash "$d/lib/scheduler.sh" "$@"

# Write your display size and refresh rate for the SteamOS session (--help)
[group('Gaming')]
[positional-arguments]
steamos-session *args:
    #!/usr/bin/env bash
    exec bash /usr/share/dakota-layers/lib/steamos-session.sh "$@"

# Turn the Cockpit web console (a privileged container, off by default) on or off (--help)
[group('System')]
[positional-arguments]
cockpit *args:
    #!/usr/bin/env bash
    d=/usr/share/dakota-layers
    export OCTARINE_MENU_LIB="$d/lib/menu.sh"
    exec bash "$d/lib/cockpit.sh" "$@"
