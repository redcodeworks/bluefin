#!/usr/bin/env bash
# Post-process the BuildStream artifact of bins/bst/elements/fuse2.bst into the component
# output of dakota-bins:
#
#   postprocess.sh <upstream.env> <artifact tree> <out dir>
#
# Shipped: libfuse.so.2(.9.9) and libulockmgr.so.1(.0.1) with their symlinks, in
# usr/lib/x86_64-linux-gnu. NOT shipped: headers, pkg-config file, .la files, man pages and
# everything else make install wrote (the allow-list below is exact). The setuid fusermount,
# mount.fuse, ulockmgr_server, udev rules and init scripts are not built at all
# (--disable-util).
#
# The checks: SONAMEs, no RPATH/RUNPATH, GLIBC_ symbols at most MAX_GLIBC (Dakota 20261207 has
# 2.44), no setuid file. The shipped libraries are stripped.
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

libdir=usr/lib/x86_64-linux-gnu
# Where the element recorded the license text inside the artifact.
rec=usr/share/dakota-bins/fuse2-record

# The real library files, and the symlinks (<link name>:<target>) that are created again in
# the output below.
files=("${libdir}/libfuse.so.2.9.9" "${libdir}/libulockmgr.so.1.0.1")
links=("libfuse.so.2:libfuse.so.2.9.9" "libulockmgr.so.1:libulockmgr.so.1.0.1")

# Everything the element must have installed has to be there, as real files (no symlinks).
for f in "${files[@]}"; do
    [[ -f "${dest}/${f}" && ! -L "${dest}/${f}" ]] || {
        echo "postprocess.sh: expected install file missing: ${f}" >&2
        (cd "${dest}" && find . -type f -o -type l | sort) >&2
        exit 1
    }
done
[[ -s "${dest}/${rec}/COPYING.LIB" ]] || {
    echo "postprocess.sh: ${rec}/COPYING.LIB is missing (the element did not record it)" >&2
    exit 1
}

# check_soname FILE SONAME: the ELF file must declare exactly this SONAME.
check_soname() { # file soname
    readelf -d "$1" | grep -qF "Library soname: [$2]" || {
        echo "postprocess.sh: $1 lacks SONAME $2" >&2
        exit 1
    }
}
check_soname "${dest}/${libdir}/libfuse.so.2.9.9" libfuse.so.2
check_soname "${dest}/${libdir}/libulockmgr.so.1.0.1" libulockmgr.so.1

command -v strip > /dev/null || {
    echo "postprocess.sh: strip is not installed" >&2
    exit 1
}

# Strip each library, then check it: no RPATH/RUNPATH, glibc symbol versions.
for f in "${files[@]}"; do
    chmod u+w "${dest}/${f}"
    strip --strip-unneeded "${dest}/${f}"

    if readelf -d "${dest}/${f}" | grep -qE '\((RPATH|RUNPATH)\)'; then
        echo "postprocess.sh: ${f} has an RPATH or RUNPATH" >&2
        exit 1
    fi

    # Highest GLIBC_x.y version among the dynamic symbols (sort -V orders version numbers).
    top=$(objdump -T "${dest}/${f}" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -uV | tail -n1 || true)
    echo "${f}: highest GLIBC_${top:-none}"

    # The larger of top and max_glibc must be max_glibc, else the file needs a newer glibc.
    if [[ -n "${top}" && "$(printf '%s\n%s\n' "${top}" "${max_glibc}" | sort -V | tail -n1)" != "${max_glibc}" ]]; then
        echo "postprocess.sh: ${f} needs GLIBC_${top}, above the allowed ${max_glibc}" >&2
        exit 1
    fi
done

# Stage the output: one --bin argument per library (source path : path below root/), the
# license text and the SOURCE/BUILDINFO notes.
mkdir -p "${out}"
bin_args=()
for f in "${files[@]}"; do
    bin_args+=(--bin "${f}:root/${f}")
done
"${stage}" --out "${out}" --env "${envfile}" --src "${dest}" "${bin_args[@]}" \
    --license "${rec}/COPYING.LIB:libfuse2-COPYING.LIB" \
    --info "built: libfuse 2.9.9 from the release tarball with BuildStream against Dakota's freedesktop-sdk, shared libraries only (configure --enable-lib --disable-util --disable-example --disable-static); no fusermount, mount.fuse, headers or pkg-config file" \
    --info "the glibc line above is the host that ran this post-processing; the files link the glibc of the Dakota junction pin (${EXTRA_INFO:-no pin info given})"

# Recreate the symlinks: "${l#*:}" is the part after the colon (the target), "${l%%:*}" the
# part before it (the link name).
for l in "${links[@]}"; do
    ln -s "${l#*:}" "${out}/root/${libdir}/${l%%:*}"
done

# FILES: manifest of everything under root/ (symlinks included), one path per line, all under usr/
(cd "${out}/root" && find . \( -type f -o -type l \) | sed 's#^\./##' | LC_ALL=C sort) > "${out}/FILES"

# The tree must equal the allow-list exactly: the real files plus the link names.
expected=$({
    printf '%s\n' "${files[@]}"
    for l in "${links[@]}"; do
        echo "${libdir}/${l%%:*}"
    done
} | LC_ALL=C sort)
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
