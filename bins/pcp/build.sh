#!/usr/bin/env bash
# Build Performance Co-Pilot (C-only core) from the pinned source (already checked out by lib/fetch-source.sh) and stage the image content:
#
#   build.sh <upstream.env> <source dir> <out dir>
#
# Layout (the point of this script): PCP's own install-sh refuses regular files below /var. With DIST_ROOT, NO_CHOWN, DIST_TMPFILES and DIST_MANIFEST set (how Fedora and Debian
# build it) every real file lands under /usr (binaries, libraries, the PMDA masters in /usr/libexec/pcp/pmdas) or /etc (pcp.conf, pcp/, default/), and /var/lib/pcp only gets
# symlinks, which install-sh also records as tmpfiles.d `L+` lines. A bootc image does not apply /var from the image to an existing system, so NOTHING below var/ is shipped:
# usr/lib/tmpfiles.d/pcp.conf is generated here (the L+ links whose target is shipped, plus the /var directories with the owner and mode from the install manifest), and
# usr/lib/sysusers.d/pcp.conf is upstream's debian/pcp.sysusers.in. Everything shipped is chosen by allow.txt (req/opt/no globs).
# Not built: Python, Perl, Qt, SELinux policy, bpf, perfevent, infiniband, the optional PMDAs, pmproxy (no libuv in the builder), pmie. libpcp_web IS built (libpcp, pmlogger and others need it) with the vendored inih.
# The build checks: every shipped ELF file has no RPATH/RUNPATH, no setuid/setgid file, GLIBC_ symbols at most MAX_GLIBC (Dakota 20261207 has 2.44), shipped symlinks resolve inside the tree.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
envfile="${1:?upstream.env}"
srcdir="${2:?source dir}"
out="${3:?out dir}"
stage="${STAGE_SH:-${here}/../lib/stage.sh}"
allow="${ALLOW_LIST:-${here}/allow.txt}"
max_glibc="${MAX_GLIBC:-2.44}"
libdir=usr/lib/x86_64-linux-gnu

dest="${srcdir}/_dest"
cd "${srcdir}"
[[ -x ./configure && -f VERSION.pcp ]] || { echo "build.sh: no configure script or VERSION.pcp in ${srcdir}" >&2; exit 1; }
version=$(. ./VERSION.pcp; echo "${PACKAGE_MAJOR}.${PACKAGE_MINOR}.${PACKAGE_REVISION}")
tag=$(sed -n 's/^UPSTREAM_TAG=//p' "${envfile}")
[[ "${version}" == "${tag}" ]] || { echo "build.sh: VERSION.pcp says ${version}, upstream.env pins tag ${tag}" >&2; exit 1; }

# the systemd directories are given explicitly (the builder's pkg-config would answer the same); every switch that is off here needs a library or tool the builder does not have
export SYSTEMD_SYSTEMUNITDIR=/usr/lib/systemd/system SYSTEMD_TMPFILESDIR=/usr/lib/tmpfiles.d SYSTEMD_SYSUSERSDIR=/usr/lib/sysusers.d
# ac_cv_lib_inih_ini_parse=no: the builder's libinih.so.1 (inih r61) does not exist on Dakota (libinih.so.0); libpcp_web then compiles upstream's vendored inih statically (same parser, no feature lost).
# --with-secure-sockets=no: it needs SASL and OpenSSL together, and the builder's libsasl2.so.2 is not Dakota's libsasl2.so.3 (so no TLS/SASL for REMOTE pmcd connections; a local collector needs none).
ac_cv_lib_inih_ini_parse=no ./configure --prefix=/usr --libexecdir=/usr/libexec --sysconfdir=/etc --localstatedir=/var --libdir=/usr/lib/x86_64-linux-gnu --with-sysconfigdir=/etc/default \
    SED=/usr/bin/sed ECHO=/usr/bin/echo \
    --with-systemd=yes --with-secure-sockets=no --with-transparent-decompression=yes \
    --with-python3=no --with-perl=no --with-qt=no --with-qt3d=no --with-selinux=no --with-dstat-symlink=no --with-static-probes=no \
    --with-infiniband=no --with-perfevent=no --with-pmdagfs2=no --with-pmdastatsd=no --with-pmdabpf=no --with-pmdabpftrace=no \
    --with-pmdamongodb=no --with-pmdamysql=no --with-pmdanutcracker=no --with-pmdasnmp=no
# Only vendor and src are built and installed (no qa, man, html, images, build, debian). SUBDIRS must NOT go on the make command line: a command-line variable reaches the sub-makes
# through MAKEFLAGS and src/GNUmakefile then looks for a `vendor` target (first build, 2026-12-10). So the top-level GNUmakefile itself is edited: its SUBDIRS is `vendor src`, then
# `SUBDIRS += qa` (inside an ifneq) and `SUBDIRS += man html images build debian`; both additions go.
sed -i -e '/^SUBDIRS += qa$/d' -e '/^SUBDIRS += man html images build debian$/d' GNUmakefile
[[ "$(grep -c '^SUBDIRS' GNUmakefile)" == 1 && "$(sed -n 's/^SUBDIRS = //p' GNUmakefile)" == "vendor src" ]] || { echo "build.sh: the top-level GNUmakefile SUBDIRS is not exactly 'vendor src' after the edit:" >&2; grep -n SUBDIRS GNUmakefile >&2; exit 1; }
make -j"$(nproc)" default_pcp
rm -rf "${dest}" install.tmpfiles install.manifest
DIST_ROOT="${dest}" NO_CHOWN=true DIST_TMPFILES="${PWD}/install.tmpfiles" DIST_MANIFEST="${PWD}/install.manifest" make install_pcp
[[ -s install.tmpfiles && -s install.manifest ]] || { echo "build.sh: install-sh recorded no tmpfiles or manifest lines" >&2; exit 1; }

# ---- the allow-list
kinds=() pats=()
while IFS= read -r line; do
    line=${line%%#*}
    [[ -n "${line//[[:space:]]/}" ]] || continue
    read -r k p extra <<<"${line}"
    [[ "${k}" =~ ^(req|opt|no)$ && -n "${p}" && -z "${extra}" && "${p}" != var/* && "${p}" != /* ]] || { echo "build.sh: bad allow-list line '${line}'" >&2; exit 1; }
    kinds+=("${k}"); pats+=("${p}")
done < "${allow}"
mapfile -t all < <(cd "${dest}" && find . \( -type f -o -type l \) | sed 's#^\./##' | LC_ALL=C sort)
shipped=() skipped=()
declare -A reqhit=()
for f in "${all[@]}"; do
    verdict=skip
    for i in "${!pats[@]}"; do
        # shellcheck disable=SC2053  # the pattern is meant to be a glob
        [[ "${f}" == ${pats[$i]} ]] || continue
        case "${kinds[$i]}" in
            no) verdict=no; break ;;
            req) reqhit[${pats[$i]}]=1; verdict=ship ;;
            opt) verdict=ship ;;
        esac
    done
    if [[ "${verdict}" == ship ]]; then shipped+=("${f}"); else skipped+=("${f}"); fi
done
missing=0
for i in "${!pats[@]}"; do
    if [[ "${kinds[$i]}" == req && -z "${reqhit[${pats[$i]}]:-}" ]]; then echo "build.sh: required by allow.txt but not installed: ${pats[$i]}" >&2; missing=1; fi
done
if [[ "${missing}" == 1 ]]; then echo "installed:" >&2; printf '  %s\n' "${all[@]}" >&2; exit 1; fi
echo "not shipped (${#skipped[@]} files; the list is for choosing allow.txt entries):"
printf '  %s\n' "${skipped[@]}" | grep -v -E '^  (usr/share/(man|doc)|usr/include|var/)' || true

mkdir -p "${out}/root"
for f in "${shipped[@]}"; do
    mkdir -p "${out}/root/$(dirname "${f}")"
    cp -a "${dest}/${f}" "${out}/root/${f}"
done
# shipped symlinks must be relative and resolve to something shipped
for f in "${shipped[@]}"; do
    [[ -L "${out}/root/${f}" ]] || continue
    t=$(readlink "${out}/root/${f}")
    [[ "${t}" != /* && -e "${out}/root/${f}" ]] || { echo "build.sh: shipped symlink ${f} -> ${t} is absolute or dangling in the staged tree" >&2; exit 1; }
done

# ---- checks on every shipped ELF file
elfs=()
for f in "${shipped[@]}"; do
    [[ -f "${out}/root/${f}" && ! -L "${out}/root/${f}" ]] || continue
    [[ "$(head -c4 "${out}/root/${f}" | od -An -c | tr -d ' ')" == '177ELF' ]] || continue
    elfs+=("${f}")
done
[[ ${#elfs[@]} -gt 0 ]] || { echo "build.sh: no ELF file shipped" >&2; exit 1; }
for f in "${elfs[@]}"; do
    if readelf -d "${out}/root/${f}" | grep -qE '\((RPATH|RUNPATH)\)'; then echo "build.sh: ${f} has an RPATH or RUNPATH" >&2; exit 1; fi
    top=$(objdump -T "${out}/root/${f}" 2>/dev/null | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -uV | tail -n1 || true)
    if [[ -n "${top}" && "$(printf '%s\n%s\n' "${top}" "${max_glibc}" | sort -V | tail -n1)" != "${max_glibc}" ]]; then
        echo "build.sh: ${f} needs GLIBC_${top}, above the allowed ${max_glibc}" >&2; exit 1
    fi
done
echo "checked ${#elfs[@]} ELF files: no RPATH/RUNPATH, GLIBC_ at most ${max_glibc}"
readelf -d "${out}/root/${libdir}/libpcp.so.4" | grep -qF 'Library soname: [libpcp.so.4]' || { echo "build.sh: libpcp.so.4 lacks its SONAME" >&2; exit 1; }
if find "${out}/root" -perm /6000 | grep -q .; then echo "build.sh: a setuid or setgid file in the tree" >&2; exit 1; fi

# ---- sysusers.d: upstream's own line, byte for byte
expected_user='u pcp - "Performance Co-Pilot" /var/lib/pcp'
[[ "$(cat debian/pcp.sysusers.in)" == "${expected_user}" ]] || { echo "build.sh: debian/pcp.sysusers.in changed upstream: $(cat debian/pcp.sysusers.in)" >&2; exit 1; }
install -D -m 0644 debian/pcp.sysusers.in "${out}/root/usr/lib/sysusers.d/pcp.conf"

# ---- tmpfiles.d: /var is not shipped, so what install-sh recorded becomes a tmpfiles file
shipped_set=" ${shipped[*]} "
tf="${out}/root/usr/lib/tmpfiles.d/pcp.conf"
mkdir -p "$(dirname "${tf}")"
reboot_paths=" $( [[ -f "${dest}/usr/lib/tmpfiles.d/pcp-reboot-init.conf" ]] && awk '!/^#/ && NF {print $2}' "${dest}/usr/lib/tmpfiles.d/pcp-reboot-init.conf" | tr '\n' ' ') "
{
    echo "# Generated by bins/pcp/build.sh from the install-sh record of the PCP 7.2.3 build; do not edit."
    echo "# Directories below /var and /run (owner and mode from install.manifest; pcp-reboot-init.conf declares the run and log ones), then the /var symlinks into /usr and /etc."
    while read -r kind mode owner group path; do
        [[ "${kind}" == d && "${path}" =~ ^/var/ ]] || continue
        [[ "${path}" =~ /(pmie|pmproxy|pmfind|pmsnap|testsuite|pmdas)(/|$) ]] && continue
        [[ "${reboot_paths}" == *" ${path} "* ]] && continue
        [[ "${owner}" == 0 ]] && owner=root
        [[ "${group}" == 0 ]] && group=root
        printf 'd %s 0%s %s %s - -\n' "${path}" "${mode}" "${owner}" "${group}"
    done < "${srcdir}/install.manifest"
    while read -r type path _m _u _g _a arg; do
        [[ "${type}" == 'L+' && "${path}" =~ ^/var/ ]] || continue
        target=$(realpath -m "$(dirname "${path}")/${arg}")
        [[ "${shipped_set}" == *" ${target#/} "* ]] || continue
        printf 'L+ %s - - - - %s\n' "${path}" "${arg}"
    done < <(sort -u "${srcdir}/install.tmpfiles")
} > "${tf}"
grep -q '^L+ /var/lib/pcp/pmdas/linux/pmda_linux.so ' "${tf}" || { echo "build.sh: no /var link for the linux PMDA in the generated tmpfiles file:" >&2; cat "${tf}" >&2; exit 1; }
echo "generated tmpfiles.d/pcp.conf: $(grep -c '^d ' "${tf}") directories, $(grep -c '^L+ ' "${tf}") links"

# ---- pmcd.conf and local.conf: keep only the PMDAs that are shipped (a line for a missing PMDA would only make pmcd log an error at every start)
filter_conf() { # file
    local file=$1 line name kept="" dropped=0
    [[ -f "${file}" ]] || return 0
    while IFS= read -r line; do
        if [[ "${line}" =~ /var/lib/pcp/pmdas/([A-Za-z0-9_]+)/ ]]; then
            name=${BASH_REMATCH[1]}
            if [[ ! -d "${out}/root/usr/libexec/pcp/pmdas/${name}" ]]; then echo "dropped from ${file#"${out}"/root/}: ${line}"; dropped=$((dropped + 1)); continue; fi
        fi
        kept+="${line}"$'\n'
    done < "${file}"
    printf '%s' "${kept}" > "${file}"
}
filter_conf "${out}/root/etc/pcp/pmcd/pmcd.conf"
filter_conf "${out}/root/etc/pcp/local.conf"
grep -qE '^pmcd[[:space:]]' "${out}/root/etc/pcp/pmcd/pmcd.conf" && grep -qE '^linux[[:space:]]' "${out}/root/etc/pcp/pmcd/pmcd.conf" || { echo "build.sh: pmcd.conf lost the pmcd or linux line" >&2; cat "${out}/root/etc/pcp/pmcd/pmcd.conf" >&2; exit 1; }

# a type=exec check: PCP asked systemd-analyze for its version (the builder has it); simple would still work
grep -q '^Type=exec' "${out}/root/usr/lib/systemd/system/pmlogger_check.service" || echo "::warning::pmlogger_check.service is not Type=exec (systemd-analyze missing in the builder?)"

# ---- stage.sh: the licenses, SOURCE and BUILDINFO (and a fresh 0755 copy of three of the binaries)
"${stage}" --out "${out}" --env "${envfile}" --src "${srcdir}" \
    --bin "_dest/${libdir}/libpcp.so.4:root/${libdir}/libpcp.so.4" \
    --bin "_dest/usr/libexec/pcp/bin/pmcd:root/usr/libexec/pcp/bin/pmcd" \
    --bin "_dest/usr/libexec/pcp/bin/pmlogger:root/usr/libexec/pcp/bin/pmlogger" \
    --license COPYING:pcp-COPYING \
    --license debian/copyright:pcp-copyright \
    --license vendor/github.com/benhoyt/inih/LICENSE.txt:inih-LICENSE \
    --info "built: PCP ${version}, C-only core (configure --with-systemd=yes --with-secure-sockets=no, Python, Perl, Qt, SELinux, bpf and the optional PMDAs off); real files below /usr and /etc, /var recreated by tmpfiles.d"
{
    echo "shared libraries needed by the other shipped ELF files:"
    for f in "${elfs[@]}"; do readelf -d "${out}/root/${f}" | sed -n 's/.*(NEEDED)[[:space:]]*Shared library: \[\(.*\)\]/  \1/p'; done | sort -u
} >> "${out}/BUILDINFO"

# FILES: manifest of everything under root/ (symlinks included), all under usr/ or etc/
(cd "${out}/root" && find . \( -type f -o -type l \) | sed 's#^\./##' | LC_ALL=C sort) > "${out}/FILES"
if grep -qvE '^(usr|etc)/' "${out}/FILES"; then echo "build.sh: a file outside usr/ and etc/ in the tree:" >&2; grep -vE '^(usr|etc)/' "${out}/FILES" >&2; exit 1; fi
echo "FILES: $(wc -l < "${out}/FILES") files"; cat "${out}/FILES"
