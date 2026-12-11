#!/usr/bin/env bash
# Post-process the BuildStream artifact of bins/bst/elements/niri.bst into the component output of dakota-bins:
#
#   postprocess.sh <upstream.env> <artifact tree> <out dir>
#
# An exact allow-list selects the compositor, the session wrapper and the session files from the install tree into <out>/root; stage.sh adds LICENSES, SOURCE and BUILDINFO. Shipped:
# usr/bin/niri, usr/bin/niri-session, the user units niri.service and niri-shutdown.target, usr/share/wayland-sessions/niri.desktop, usr/share/xdg-desktop-portal/niri-portals.conf and the
# default config as usr/share/niri/default-config.kdl. Checks: niri is an ELF with no RPATH/RUNPATH and GLIBC_ at most MAX_GLIBC (Dakota 20261207 has 2.44), no setuid file; stripped;
# the NEEDED libraries are printed (the compat check and `ldd` on Dakota decide whether they exist there). The licenses of the statically linked crates are not shipped individually
# (the same gap as scx and extest); the GPL-3.0 text of niri is, and the MIT texts of the statically linked libdisplay-info 0.3.0 and libseat 0.9.3.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
envfile="${1:?upstream.env}"
dest="${2:?artifact tree}"
out="${3:?out dir}"
stage="${STAGE_SH:-${here}/../lib/stage.sh}"
max_glibc="${MAX_GLIBC:-2.44}"
dest=$(cd "${dest}" && pwd)
rec=usr/share/dakota-bins/niri-record

binaries=(usr/bin/niri)
scripts=(usr/bin/niri-session)
data=(
    usr/lib/systemd/user/niri.service
    usr/lib/systemd/user/niri-shutdown.target
    usr/share/wayland-sessions/niri.desktop
    usr/share/xdg-desktop-portal/niri-portals.conf
    usr/share/niri/default-config.kdl
)
for f in "${binaries[@]}" "${scripts[@]}" "${data[@]}" "${rec}/LICENSE" "${rec}/toolchain.txt"; do
    [[ -f "${dest}/${f}" ]] || { echo "postprocess.sh: expected install file missing: ${f}" >&2; (cd "${dest}" && find . -type f | sort) >&2; exit 1; }
done
command -v strip > /dev/null || { echo "postprocess.sh: strip is not installed" >&2; exit 1; }
for f in "${binaries[@]}"; do
    chmod u+w "${dest}/${f}"
    strip --strip-unneeded "${dest}/${f}"
    if readelf -d "${dest}/${f}" | grep -qE '\((RPATH|RUNPATH)\)'; then echo "postprocess.sh: ${f} has an RPATH or RUNPATH" >&2; exit 1; fi
    top=$(objdump -T "${dest}/${f}" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -uV | tail -n1 || true)
    echo "${f}: highest GLIBC_${top:-none}; needs: $(readelf -d "${dest}/${f}" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | tr '\n' ' ')"
    if [[ -n "${top}" && "$(printf '%s\n%s\n' "${top}" "${max_glibc}" | sort -V | tail -n1)" != "${max_glibc}" ]]; then
        echo "postprocess.sh: ${f} needs GLIBC_${top}, above the allowed ${max_glibc}" >&2; exit 1
    fi
done

mkdir -p "${out}"
for f in "${data[@]}"; do install -D -m 0644 "${dest}/${f}" "${out}/root/${f}"; done
for f in "${scripts[@]}"; do install -D -m 0755 "${dest}/${f}" "${out}/root/${f}"; done
bin_args=()
for f in "${binaries[@]}"; do bin_args+=(--bin "${f}:root/${f}"); done
# BUILDINFO records the tools of the BuildStream sandbox (written by the element), not the host's
export BUILDINFO_TOOLCHAIN_FILE="${dest}/${rec}/toolchain.txt"
"${stage}" --out "${out}" --env "${envfile}" --src "${dest}" "${bin_args[@]}" \
    --license "${rec}/LICENSE:niri-LICENSE" \
    --license "${rec}/deps/libdisplay-info-LICENSE:libdisplay-info-LICENSE" \
    --license "${rec}/deps/libseat-LICENSE:libseat-LICENSE" \
    --source "static libdisplay-info: https://gitlab.freedesktop.org/emersion/libdisplay-info 0.3.0 (MIT) commit=47a5590e9c4eb35d67651b8c05a55f1a48259329" \
    --source "static libseat: https://git.sr.ht/~kennylevinsen/seatd 0.9.3 (MIT) commit=daa8196e10b180b8b0caeafa8e5f860eb1bd6706" \
    --info "built: cargo --release --frozen --offline -p niri (default features: dbus, systemd, xdp-gnome-screencast) with BuildStream against Dakota's freedesktop-sdk; dependencies from the release asset niri-26.04-vendored-dependencies.tar.xz (smithay git rev ff5fa7df included)" \
    --info "the glibc line above is the host that ran this post-processing; the files link the glibc of the Dakota junction pin (${EXTRA_INFO:-no pin info given})"

(cd "${out}/root" && find . -type f | sed 's#^\./##' | LC_ALL=C sort) > "${out}/FILES"
expected=$(printf '%s\n' "${binaries[@]}" "${scripts[@]}" "${data[@]}" | LC_ALL=C sort)
[[ "$(cat "${out}/FILES")" == "${expected}" ]] || { echo "postprocess.sh: the tree differs from the allow-list:" >&2; cat "${out}/FILES" >&2; exit 1; }
if find "${out}/root" -perm /6000 | grep -q .; then echo "postprocess.sh: a setuid or setgid file in the tree" >&2; exit 1; fi
echo "FILES:"; cat "${out}/FILES"
