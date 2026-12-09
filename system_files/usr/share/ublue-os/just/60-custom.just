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
