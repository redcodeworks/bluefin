#!/usr/bin/env bash
# Build libfuse 2.9.9 as SHARED LIBRARIES ONLY from the unpacked release tarball (fetch-tarball.sh) and stage the image content:
#
#   build.sh <upstream.env> <source dir> <out dir>
#
# Why: type 2 AppImages dlopen libfuse.so.2; Dakota ships only libfuse3. Shipped: libfuse.so.2(.9.9) and libulockmgr.so.1(.0.1) with their symlinks, in
# usr/lib/x86_64-linux-gnu. NOT shipped (and not built: --disable-util): the setuid fusermount, mount.fuse, ulockmgr_server, udev rules and init scripts, plus headers,
# pkg-config file, .la files and man pages. The library runs `fusermount` from PATH/bindir (/usr/bin/fusermount), which on Dakota is a symlink to fusermount3,
# the only mount helper.
# The build checks the SONAMEs and that no file needs a GLIBC_ version above MAX_GLIBC (Dakota 20261207 has 2.44).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
envfile="${1:?upstream.env}"
srcdir="${2:?source dir}"
out="${3:?out dir}"
stage="${STAGE_SH:-${here}/../lib/stage.sh}"
max_glibc="${MAX_GLIBC:-2.44}"

dest="${srcdir}/_dest"
libdir=usr/lib/x86_64-linux-gnu
cd "${srcdir}"
./configure --prefix=/usr --libdir=/usr/lib/x86_64-linux-gnu --enable-lib --disable-util --disable-example --disable-static --disable-mtab --disable-rpath
make -j"$(nproc)"
make install DESTDIR="${dest}"

# the allow-list: real files (staged mode 0755) and the symlinks that point at them
files=("${libdir}/libfuse.so.2.9.9" "${libdir}/libulockmgr.so.1.0.1")
links=("libfuse.so.2:libfuse.so.2.9.9" "libulockmgr.so.1:libulockmgr.so.1.0.1")
for f in "${files[@]}"; do
    [[ -f "${dest}/${f}" && ! -L "${dest}/${f}" ]] || { echo "build.sh: expected install file missing: ${f}" >&2; (cd "${dest}" && find . | sort) >&2; exit 1; }
done
check_soname() { # file soname
    readelf -d "$1" | grep -qF "Library soname: [$2]" || { echo "build.sh: $1 lacks SONAME $2" >&2; exit 1; }
}
check_soname "${dest}/${libdir}/libfuse.so.2.9.9" libfuse.so.2
check_soname "${dest}/${libdir}/libulockmgr.so.1.0.1" libulockmgr.so.1
for f in "${files[@]}"; do
    top=$(objdump -T "${dest}/${f}" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -uV | tail -n1)
    echo "${f}: highest GLIBC_${top:-none}"
    if [[ -n "${top}" && "$(printf '%s\n%s\n' "${top}" "${max_glibc}" | sort -V | tail -n1)" != "${max_glibc}" ]]; then
        echo "build.sh: ${f} needs GLIBC_${top}, above the allowed ${max_glibc}" >&2; exit 1
    fi
done

mkdir -p "${out}"
bin_args=()
for f in "${files[@]}"; do bin_args+=(--bin "_dest/${f}:root/${f}"); done
"${stage}" --out "${out}" --env "${envfile}" --src "${srcdir}" "${bin_args[@]}" \
    --license COPYING.LIB:libfuse2-COPYING.LIB \
    --info 'built: libfuse 2.9.9 from the release tarball, shared libraries only (configure --enable-lib --disable-util --disable-example --disable-static); no fusermount, mount.fuse, headers or pkg-config file'
for l in "${links[@]}"; do ln -s "${l#*:}" "${out}/root/${libdir}/${l%%:*}"; done

# FILES: manifest of everything under root/ (symlinks included), one path per line, all under usr/
(cd "${out}/root" && find . \( -type f -o -type l \) | sed 's#^\./##' | LC_ALL=C sort) > "${out}/FILES"
expected=$({ printf '%s\n' "${files[@]}"; for l in "${links[@]}"; do echo "${libdir}/${l%%:*}"; done; } | LC_ALL=C sort)
[[ "$(cat "${out}/FILES")" == "${expected}" ]] || { echo "build.sh: the tree differs from the allow-list:" >&2; cat "${out}/FILES" >&2; exit 1; }
if find "${out}/root" -perm /6000 | grep -q .; then echo "build.sh: a setuid or setgid file in the tree" >&2; exit 1; fi
echo "FILES:"; cat "${out}/FILES"
