#!/usr/bin/env bash
# Post-process the BuildStream artifact of bins/bst/elements/extest.bst into the component
# output of dakota-bins:
#
#   postprocess.sh <upstream.env> <artifact tree> <out dir>
#
# Output: lib64/libextest.so and, as the same file, lib/x86_64-linux-gnu/libextest.so (no
# root/ level: the image installer copies these two paths), LICENSES/extest-LICENSE, SOURCE,
# BUILDINFO.
#
# Checks: both files are identical ELF shared objects, no RPATH/RUNPATH, GLIBC_ at most
# MAX_GLIBC (Dakota 20261207 has 2.44), no setuid; stripped.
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

# Where the element recorded the license text inside the artifact.
rec=usr/share/dakota-bins/extest-record

# The two copies of the library that are shipped.
libs=(lib64/libextest.so lib/x86_64-linux-gnu/libextest.so)

# Everything the element must have installed has to be there.
for f in "${libs[@]}" "${rec}/LICENSE"; do
    [[ -f "${dest}/${f}" ]] || {
        echo "postprocess.sh: expected install file missing: ${f}" >&2
        (cd "${dest}" && find . -type f | sort) >&2
        exit 1
    }
done

command -v strip > /dev/null || {
    echo "postprocess.sh: strip is not installed" >&2
    exit 1
}

# Strip each library, then check it: shared object, no RPATH/RUNPATH, glibc symbol versions.
for f in "${libs[@]}"; do
    chmod u+w "${dest}/${f}"
    strip --strip-unneeded "${dest}/${f}"

    readelf -h "${dest}/${f}" | grep -q 'Type:.*DYN' || {
        echo "postprocess.sh: ${f} is not a shared object" >&2
        exit 1
    }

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

# The two shipped paths must be the same file.
cmp -s "${dest}/${libs[0]}" "${dest}/${libs[1]}" || {
    echo "postprocess.sh: the two libextest.so copies differ" >&2
    exit 1
}

# No setuid or setgid bit (mode bits 06000) anywhere in the library directories.
if find "${dest}/lib64" "${dest}/lib" -perm /6000 | grep -q .; then
    echo "postprocess.sh: a setuid or setgid file in the tree" >&2
    exit 1
fi

# Stage the output: the two libraries, the license text and the SOURCE/BUILDINFO notes.
mkdir -p "${out}"
"${stage}" --out "${out}" --env "${envfile}" --src "${dest}" \
    --bin "${libs[0]}:${libs[0]}" --bin "${libs[1]}:${libs[1]}" \
    --license "${rec}/LICENSE:extest-LICENSE" \
    --info "built: x86_64-unknown-linux-gnu with BuildStream against Dakota's freedesktop-sdk, crates vendored by the cargo source, cargo --frozen --offline (lib64/libextest.so and lib/x86_64-linux-gnu/libextest.so, the same file; 32-bit dropped 2026-12-09)" \
    --info "the glibc line above is the host that ran this post-processing; the files link the glibc of the Dakota junction pin (${EXTRA_INFO:-no pin info given})"

echo "output files:"
(cd "${out}" && find . -type f | sort)
