#!/bin/bash
# Keep a copy of Windows' \EFI\Microsoft on Dakota's ESP so systemd-boot lists "Windows Boot Manager".
# systemd-boot only auto-detects Windows on its own ESP; here Windows has a separate disk and ESP.
# Run through `ujust windows-boot-sync` (sudo). Default: report only. --apply: copy or refresh.
set -uo pipefail
export LC_ALL=C

usage() {
    cat <<'USAGE'
ujust windows-boot-sync [--apply]

Compares \EFI\Microsoft on the Windows EFI system partition with the copy on Dakota's ESP
(that copy makes systemd-boot show "Windows Boot Manager").
  (no option)  report only: found partitions, in sync or not, nothing is written
  --apply      copy it, or refresh a stale copy (old copy kept until the new one verifies)
Windows updates its own ESP, so run this after major Windows updates; a stale copy may
fail with a Secure Boot error (the firmware Windows entry still works).
Undo: delete \EFI\Microsoft from Dakota's ESP.
USAGE
}

apply=0
case "${1:-}" in
    "") ;;
    --apply) apply=1 ;;
    -h | --help | help) usage; exit 0 ;;
    *) usage >&2; exit 1 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "needs root: run it as 'ujust windows-boot-sync'" >&2; exit 1; }

esp_type=c12a7328-f81f-11d2-ba4b-00a0c93ec93b
dak_uuid="$(tail -c +5 /sys/firmware/efi/efivars/LoaderDevicePartUUID-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f 2>/dev/null | tr -d '\0' | tr 'A-F' 'a-f')"
[[ $dak_uuid =~ ^[0-9a-f-]{36}$ ]] || { echo "cannot tell which ESP this system booted from (LoaderDevicePartUUID)" >&2; exit 1; }
dak_dev="/dev/disk/by-partuuid/$dak_uuid"
[ -b "$dak_dev" ] || { echo "Dakota's ESP $dak_dev does not exist" >&2; exit 1; }

work="$(mktemp -d /run/windows-boot-sync.XXXXXX)"
mkdir "$work/dak" "$work/win"
cleanup() { umount "$work/win" 2>/dev/null; umount "$work/dak" 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT

# Find the Windows ESP: another ESP-type partition that holds EFI/Microsoft/Boot/bootmgfw.efi.
win_dev=
while read -r path ptype; do
    [ "$ptype" = "$esp_type" ] || continue
    [ "$(readlink -f "$path")" = "$(readlink -f "$dak_dev")" ] && continue
    if mount -t vfat -o ro,nodev,nosuid,noexec "$path" "$work/win" 2>/dev/null; then
        if [ -f "$work/win/EFI/Microsoft/Boot/bootmgfw.efi" ]; then win_dev="$path"; break; fi
        umount "$work/win"
    fi
done < <(lsblk -rpno PATH,PARTTYPE)
[ -n "$win_dev" ] || { echo "no Windows EFI system partition found (no other ESP with bootmgfw.efi)" >&2; exit 1; }
mount -t vfat -o rw,nodev,nosuid,noexec,umask=0077 "$dak_dev" "$work/dak" || { echo "cannot mount Dakota's ESP" >&2; exit 1; }

src="$work/win/EFI/Microsoft"; dst="$work/dak/EFI/Microsoft"
echo "Windows ESP:  $win_dev  ($(du -sh "$src" | cut -f1), $(find "$src" -type f | wc -l) files)"
echo "Dakota ESP:   $dak_dev  (free: $(df -h "$work/dak" | awk 'NR==2{print $4}'))"

if [ -d "$dst" ] && diff -rq "$src" "$dst" >/dev/null 2>&1; then
    echo "Copy on Dakota's ESP is already in sync. Nothing to do."
    exit 0
fi
if [ -d "$dst" ]; then
    echo "Copy on Dakota's ESP differs from Windows' (stale):"
    diff -rq "$src" "$dst" 2>&1 | sed 's/^/    /' | head -10
else
    echo "No copy on Dakota's ESP yet."
fi
if [ "$apply" -ne 1 ]; then
    echo "Report only. Run 'ujust windows-boot-sync --apply' to copy."
    exit 0
fi

new="$work/dak/EFI/Microsoft.new"; old="$work/dak/EFI/Microsoft.old"
rm -rf "$new" "$old"
cp -rT --no-preserve=ownership,mode "$src" "$new" || { rm -rf "$new"; echo "copy failed; nothing changed" >&2; exit 1; }
sync -f "$work/dak"
diff -rq "$src" "$new" >/dev/null || { rm -rf "$new"; echo "verification failed; nothing changed" >&2; exit 1; }
[ -d "$dst" ] && mv "$dst" "$old"
mv "$new" "$dst" || { [ -d "$old" ] && mv "$old" "$dst"; echo "swap failed; restored" >&2; exit 1; }
rm -rf "$old"
sync -f "$work/dak"
echo "Copied and verified. The next boot menu shows 'Windows Boot Manager'."
echo "Undo: delete \\EFI\\Microsoft from Dakota's ESP."
