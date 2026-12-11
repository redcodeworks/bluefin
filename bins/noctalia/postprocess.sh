#!/usr/bin/env bash
# Post-process the BuildStream artifact of bins/bst/elements/noctalia.bst into the component output of dakota-bins:
#
#   postprocess.sh <upstream.env> <artifact tree> <out dir>
#
# Selects from the install tree into <out>/root: usr/bin/noctalia, usr/libexec/noctalia/noctalia-pam-helper (the lock screen's PAM helper), the two desktop entries, the icon and the whole
# runtime asset tree usr/share/noctalia/assets (required at runtime: fonts, translations, templates, sounds); stage.sh adds LICENSES, SOURCE and BUILDINFO. The licenses of noctalia, its
# vendored third_party code and the statically linked libraries (libsodium, sdbus-c++, libqalculate, md4c, nlohmann_json, stb) go to LICENSES. Checks: both ELF files have no RPATH/RUNPATH and
# GLIBC_ at most MAX_GLIBC (Dakota 20261207 has 2.44), no setuid file, stripped; the NEEDED libraries are printed (scripts/check-bins-on-base.sh runs ldd of them inside dakota:stable).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
envfile="${1:?upstream.env}"
dest="${2:?artifact tree}"
out="${3:?out dir}"
stage="${STAGE_SH:-${here}/../lib/stage.sh}"
max_glibc="${MAX_GLIBC:-2.44}"
dest=$(cd "${dest}" && pwd)
rec=usr/share/dakota-bins/noctalia-record

binaries=(usr/bin/noctalia usr/libexec/noctalia/noctalia-pam-helper)
data=(
    usr/share/applications/dev.noctalia.Noctalia.desktop
    usr/share/applications/dev.noctalia.Noctalia.Annotator.desktop
    usr/share/icons/hicolor/scalable/apps/noctalia.svg
)
assets=usr/share/noctalia/assets
for f in "${binaries[@]}" "${data[@]}" "${assets}/translations/en.json" "${rec}/LICENSE" "${rec}/toolchain.txt"; do
    [[ -f "${dest}/${f}" ]] || { echo "postprocess.sh: expected install file missing: ${f}" >&2; (cd "${dest}" && find . -type f | sort | head -n 80) >&2; exit 1; }
done
[[ -f "${dest}/${assets}/fonts/noctalia-tabler.ttf" && -f "${dest}/${assets}/fonts/tabler.json" ]] || { echo "postprocess.sh: the library assets (fonts/noctalia-tabler.ttf, fonts/tabler.json) are not in ${assets}" >&2; exit 1; }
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
# the static libraries must really be inside the binary (an accidental shared link would fail on Dakota's host)
for lib in libsodium libsdbus-c++ libqalculate libmd4c libjemalloc; do
    if readelf -d "${dest}/usr/bin/noctalia" | grep -q "\[${lib}\.so"; then echo "postprocess.sh: noctalia needs ${lib}.so, which Dakota does not ship (it must be linked statically)" >&2; exit 1; fi
done

mkdir -p "${out}"
for f in "${data[@]}"; do install -D -m 0644 "${dest}/${f}" "${out}/root/${f}"; done
(cd "${dest}" && find "${assets}" -type f -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' f; do install -D -m 0644 "${f}" "${out}/root/${f}"; done)
bin_args=()
for f in "${binaries[@]}"; do bin_args+=(--bin "${f}:root/${f}"); done
# BUILDINFO records the tools of the BuildStream sandbox (written by the element), not the host's
export BUILDINFO_TOOLCHAIN_FILE="${dest}/${rec}/toolchain.txt"
lic_args=(--license "${rec}/LICENSE:noctalia-LICENSE")
while IFS= read -r f; do lic_args+=(--license "${f}:$(echo "${f#"${rec}"/}" | tr / -)"); done < <(cd "${dest}" && find "${rec}/third_party" "${rec}/deps" -type f | LC_ALL=C sort)
"${stage}" --out "${out}" --env "${envfile}" --src "${dest}" "${bin_args[@]}" "${lic_args[@]}" \
    --source "static libsodium: https://github.com/jedisct1/libsodium/releases/download/1.0.22-RELEASE/libsodium-1.0.22.tar.bz2 1.0.22 (ISC) sha256=51b93737bf62e8549b0e94dce0fba92169e31c8ecc160883460a9bdaa6d2c298" \
    --source "static sdbus-c++: https://github.com/Kistler-Group/sdbus-cpp v2.4.0 (LGPL-2.1-or-later) commit=83c6786e843795bef1667c178fd387cdafbc5d84" \
    --source "static libqalculate: https://github.com/Qalculate/libqalculate/releases/download/v5.13.2/libqalculate-5.13.2.tar.gz 5.13.2 (GPL-2.0-or-later) sha256=81af6c54018d5cbc9ce4df5a82c3ffb7b195193d72dcabb904f522b69936f3e6" \
    --source "static md4c: https://github.com/mity/md4c release-0.5.2 (MIT) commit=729e6b8b320caa96328968ab27d7db2235e4fb47" \
    --source "static nlohmann_json: https://github.com/nlohmann/json/releases/download/v3.12.0/json.tar.xz 3.12.0 (MIT, header only) sha256=42f6e95cad6ec532fd372391373363b62a14af6d771056dbfc86160e6dfff7aa" \
    --source "static stb: https://github.com/nothings/stb stb_image_resize2.h and stb_image_write.h (public domain or MIT, header only) commit=904aa67e1e2d1dec92959df63e700b166d5c1022" \
    --info "built: meson release build (system_libraries=false: Luau, fzy, Material Color Utilities and Wuffs vendored by upstream; jemalloc off) with BuildStream against Dakota's freedesktop-sdk; libsodium, sdbus-c++, libqalculate and md4c linked statically" \
    --info "the glibc line above is the host that ran this post-processing; the files link the glibc of the Dakota junction pin (${EXTRA_INFO:-no pin info given})"

(cd "${out}/root" && find . -type f | sed 's#^\./##' | LC_ALL=C sort) > "${out}/FILES"
expected=$( (printf '%s\n' "${binaries[@]}" "${data[@]}"; cd "${dest}" && find "${assets}" -type f) | LC_ALL=C sort)
[[ "$(cat "${out}/FILES")" == "${expected}" ]] || { echo "postprocess.sh: the tree differs from the allow-list:" >&2; diff <(cat "${out}/FILES") <(echo "${expected}") >&2 || true; exit 1; }
if find "${out}/root" -perm /6000 | grep -q .; then echo "postprocess.sh: a setuid or setgid file in the tree" >&2; exit 1; fi
echo "FILES: $(wc -l < "${out}/FILES") files"; grep -v "^${assets}/" "${out}/FILES" || true
