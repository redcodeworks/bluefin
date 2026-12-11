#!/usr/bin/env bash
# Post-process the BuildStream artifact of bins/bst/elements/gamemode.bst into the component
# output of dakota-bins:
#
#   postprocess.sh <upstream.env> <artifact tree> <out dir>
#
# An explicit allow-list selects the daemon side (mode kept for the binaries) from the meson
# install tree into <out>/root; stage.sh adds LICENSES, SOURCE and BUILDINFO. Client side
# (libgamemode*, gamemode_client.h, pkg-config files, gamemoderun, gamemodelist, man pages,
# the pam limits file, examples) is NOT shipped: games and the client libraries live in the
# distrobox.
#
# Upstream 1.8.2 installs four privileged helpers (cpugovctl, gpuclockctl, cpucorectl,
# procsysctl) into libexecdir; gamemoded runs them through pkexec. The example gamemode.ini is
# installed upstream only with -Dwith-examples=true, so the element copies it from the source
# tree.
#
# Checks: no RPATH/RUNPATH, GLIBC_ at most MAX_GLIBC (Dakota 20261207 has 2.44), no setuid
# file; the binaries are stripped.
set -euo pipefail

# Directory of this script, and the arguments: pin file, BuildStream artifact tree, output.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
envfile="${1:?upstream.env}"
dest="${2:?artifact tree}"
out="${3:?out dir}"

# stage.sh writes LICENSES, SOURCE and BUILDINFO; MAX_GLIBC is the highest glibc symbol
# version the host (Dakota) provides.
stage="${STAGE_SH:-${here}/../lib/stage.sh}"
max_glibc="${MAX_GLIBC:-2.44}"
dest=$(cd "${dest}" && pwd)

# Where the element recorded the license text and the example config inside the artifact.
rec=usr/share/dakota-bins/gamemode-record

# The allow-list: ELF files (stripped and checked) and plain data files (copied with mode 0644).
binaries=(
    usr/bin/gamemoded
    usr/libexec/cpugovctl
    usr/libexec/gpuclockctl
    usr/libexec/cpucorectl
    usr/libexec/procsysctl
)
data=(
    usr/lib/systemd/user/gamemoded.service
    usr/lib/sysusers.d/gamemode.conf
    usr/share/dbus-1/services/com.feralinteractive.GameMode.service
    usr/share/polkit-1/actions/com.feralinteractive.GameMode.policy
    usr/share/polkit-1/rules.d/gamemode.rules
)

# Everything on the allow-list (and the recorded files) must exist; list what was installed
# when something is missing.
for f in "${binaries[@]}" "${data[@]}" "${rec}/LICENSE.txt" "${rec}/gamemode.ini"; do
    [[ -f "${dest}/${f}" ]] || {
        echo "postprocess.sh: expected install file missing: ${f}" >&2
        echo "installed:" >&2
        (cd "${dest}" && find . -type f | sort) >&2
        exit 1
    }
done
[[ -s "${dest}/${rec}/gamemode.ini" ]] || {
    echo "postprocess.sh: the example gamemode.ini is empty" >&2
    exit 1
}

command -v strip > /dev/null || {
    echo "postprocess.sh: strip is not installed" >&2
    exit 1
}

# Strip each binary, then check it: no RPATH/RUNPATH, glibc symbol versions.
for f in "${binaries[@]}"; do
    chmod u+w "${dest}/${f}"
    strip --strip-unneeded "${dest}/${f}"

    if readelf -d "${dest}/${f}" | grep -qE '\((RPATH|RUNPATH)\)'; then
        echo "postprocess.sh: ${f} has an RPATH or RUNPATH" >&2
        exit 1
    fi

    # Highest GLIBC_x.y version among the dynamic symbols (sort -V orders version numbers).
    top=$(objdump -T "${dest}/${f}" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -uV | tail -n1 || true)
    # The NEEDED entries (shared libraries the file links), joined on one line.
    echo "${f}: highest GLIBC_${top:-none}; needs: $(readelf -d "${dest}/${f}" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | tr '\n' ' ')"

    # The larger of top and max_glibc must be max_glibc, else the file needs a newer glibc.
    if [[ -n "${top}" && "$(printf '%s\n%s\n' "${top}" "${max_glibc}" | sort -V | tail -n1)" != "${max_glibc}" ]]; then
        echo "postprocess.sh: ${f} needs GLIBC_${top}, above the allowed ${max_glibc}" >&2
        exit 1
    fi
done

# Copy the data files, then the example config to its place under usr/share/gamemode.
mkdir -p "${out}"
for f in "${data[@]}"; do
    install -D -m 0644 "${dest}/${f}" "${out}/root/${f}"
done
install -D -m 0644 "${dest}/${rec}/gamemode.ini" "${out}/root/usr/share/gamemode/gamemode.ini"

# Stage the output: one --bin argument per binary (source path : path below root/), the
# license text and the SOURCE/BUILDINFO notes.
bin_args=()
for f in "${binaries[@]}"; do
    bin_args+=(--bin "${f}:root/${f}")
done
"${stage}" --out "${out}" --env "${envfile}" --src "${dest}" "${bin_args[@]}" \
    --license "${rec}/LICENSE.txt:gamemode-LICENSE.txt" \
    --info "built: meson release with BuildStream against Dakota's freedesktop-sdk, daemon side only (usr/bin/gamemoded, usr/libexec helpers, systemd user unit, D-Bus service, polkit policy and rules, sysusers.d, example gamemode.ini); inih is Dakota's libinih.so.0, linked dynamically" \
    --info "the glibc line above is the host that ran this post-processing; the files link the glibc of the Dakota junction pin (${EXTRA_INFO:-no pin info given})"

# FILES: manifest of everything under root/, one path per line, all under usr/
(cd "${out}/root" && find . -type f | sed 's#^\./##' | LC_ALL=C sort) > "${out}/FILES"
if grep -qv '^usr/' "${out}/FILES"; then
    echo "postprocess.sh: a file outside usr/ in the tree:" >&2
    grep -v '^usr/' "${out}/FILES" >&2
    exit 1
fi

# The tree must equal the allow-list exactly.
expected=$(printf '%s\n' "${binaries[@]}" "${data[@]}" usr/share/gamemode/gamemode.ini | LC_ALL=C sort)
[[ "$(cat "${out}/FILES")" == "${expected}" ]] || {
    echo "postprocess.sh: the tree differs from the allow-list:" >&2
    cat "${out}/FILES" >&2
    exit 1
}

# No setuid or setgid bit (mode bits 06000) anywhere in the tree.
if find "${out}/root" -perm /6000 | grep -q .; then
    echo "postprocess.sh: a setuid or setgid file in the tree" >&2
    exit 1
fi

echo "FILES:"
cat "${out}/FILES"
