#!/usr/bin/env bash
# Post-process the BuildStream artifact of bins/bst/elements/pcp.bst (Performance Co-Pilot,
# C-only core) into the component output of dakota-bins:
#
#   postprocess.sh <upstream.env> <artifact tree> <out dir>
#
# <artifact tree> is `bst artifact checkout --deps none pcp.bst`: the raw install tree plus
# usr/share/dakota-bins/pcp-record/ (install.tmpfiles, install.manifest, COPYING,
# debian/copyright, debian/pcp.sysusers.in, VERSION.pcp), which the element copies there
# because those are source files and install-sh records.
#
# Layout (the point of this script): PCP's own install-sh refuses regular files below /var.
# With DIST_ROOT, NO_CHOWN, DIST_TMPFILES and DIST_MANIFEST set (how Fedora and Debian build
# it) every real file lands under /usr (binaries, libraries, the PMDA masters in
# /usr/libexec/pcp/pmdas) or /etc (pcp.conf, pcp/, default/), and /var/lib/pcp only gets
# symlinks, which install-sh also records as tmpfiles.d `L+` lines. A bootc image does not
# apply /var from the image to an existing system, so NOTHING below var/ is shipped:
# usr/lib/tmpfiles.d/pcp.conf is generated here (the L+ links whose target is shipped, plus
# the /var directories with the owner and mode from the install manifest), and
# usr/lib/sysusers.d/pcp.conf is upstream's debian/pcp.sysusers.in. Everything shipped is
# chosen by allow.txt (req/opt/no globs; the files that match nothing are printed).
#
# The checks: every shipped ELF file has no RPATH/RUNPATH, no setuid/setgid file, GLIBC_
# symbols at most MAX_GLIBC (Dakota 20261207 has 2.44), shipped symlinks resolve inside the
# tree. The shipped ELF files are stripped (strip --strip-unneeded), the element does not
# strip. EXTRA_INFO (env) is added to BUILDINFO.
set -euo pipefail

# Directory of this script, and the arguments: pin file, BuildStream artifact tree, output.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
envfile="${1:?upstream.env}"
dest="${2:?artifact tree}"
out="${3:?out dir}"

# stage.sh writes LICENSES, SOURCE and BUILDINFO; allow.txt is the allow-list; MAX_GLIBC is
# the highest glibc symbol version the host (Dakota) provides.
stage="${STAGE_SH:-${here}/../lib/stage.sh}"
allow="${ALLOW_LIST:-${here}/allow.txt}"
max_glibc="${MAX_GLIBC:-2.44}"
libdir=usr/lib/x86_64-linux-gnu

# The record directory the element filled, as a path (rec, before dest is made absolute) and
# relative to the tree (recrel).
rec="${dest}/usr/share/dakota-bins/pcp-record"
recrel=usr/share/dakota-bins/pcp-record
dest=$(cd "${dest}" && pwd)

# The element must have recorded these files.
for f in install.tmpfiles install.manifest COPYING VERSION.pcp copyright pcp.sysusers.in; do
    [[ -s "${rec}/${f}" ]] || {
        echo "postprocess.sh: ${rec}/${f} is missing or empty (the element did not record it)" >&2
        exit 1
    }
done

# The built version (VERSION.pcp is a shell fragment, read in a subshell) must match the tag
# pinned in upstream.env.
version=$(
    . "${rec}/VERSION.pcp"
    echo "${PACKAGE_MAJOR}.${PACKAGE_MINOR}.${PACKAGE_REVISION}"
)
tag=$(sed -n 's/^UPSTREAM_TAG=//p' "${envfile}")
[[ "${version}" == "${tag}" ]] || {
    echo "postprocess.sh: VERSION.pcp says ${version}, upstream.env pins tag ${tag}" >&2
    exit 1
}

# ---- the allow-list
# Read allow.txt: one "<req|opt|no> <glob>" per line, # comments and blank lines allowed.
# kinds[i] and pats[i] hold the two columns of entry i.
kinds=() pats=()
while IFS= read -r line; do
    line=${line%%#*}
    [[ -n "${line//[[:space:]]/}" ]] || continue
    read -r k p extra <<<"${line}"
    # Exactly two columns, a known kind, and no pattern below var/ or with a leading slash.
    [[ "${k}" =~ ^(req|opt|no)$ && -n "${p}" && -z "${extra}" && "${p}" != var/* && "${p}" != /* ]] || {
        echo "postprocess.sh: bad allow-list line '${line}'" >&2
        exit 1
    }
    kinds+=("${k}")
    pats+=("${p}")
done < "${allow}"

# Every file and symlink of the install tree, relative paths, sorted.
mapfile -t all < <(cd "${dest}" && find . \( -type f -o -type l \) | sed 's#^\./##' | LC_ALL=C sort)

# Classify each file: the patterns are tried in order; `no` wins at once, `req` and `opt`
# mark the file as shipped (req also records that its pattern matched something).
shipped=() skipped=()
declare -A reqhit=()
for f in "${all[@]}"; do
    verdict=skip
    for i in "${!pats[@]}"; do
        # shellcheck disable=SC2053  # the pattern is meant to be a glob
        [[ "${f}" == ${pats[$i]} ]] || continue
        case "${kinds[$i]}" in
            no)
                verdict=no
                break
                ;;
            req)
                reqhit[${pats[$i]}]=1
                verdict=ship
                ;;
            opt) verdict=ship ;;
        esac
    done

    if [[ "${verdict}" == ship ]]; then
        shipped+=("${f}")
    else
        skipped+=("${f}")
    fi
done

# Every `req` pattern must have matched at least one file.
missing=0
for i in "${!pats[@]}"; do
    if [[ "${kinds[$i]}" == req && -z "${reqhit[${pats[$i]}]:-}" ]]; then
        echo "postprocess.sh: required by allow.txt but not installed: ${pats[$i]}" >&2
        missing=1
    fi
done
if [[ "${missing}" == 1 ]]; then
    echo "installed:" >&2
    printf '  %s\n' "${all[@]}" >&2
    exit 1
fi

# Print what is not shipped, minus man pages, docs, headers and /var, to help choose allow.txt entries.
echo "not shipped (${#skipped[@]} files; the list is for choosing allow.txt entries):"
printf '  %s\n' "${skipped[@]}" | grep -v -E '^  (usr/share/(man|doc)|usr/include|var/)' || true

# no Python TOOL may ship by accident: a shipped non-ELF file that starts with a python shebang (pmrep, pmpython, pcp2*, the Python PMDAs ...) fails the build; list it under `no` in allow.txt
# (the modules of the Python bindings are not scripts: they have no shebang)
pyscripts=()
for f in "${shipped[@]}"; do
    [[ -f "${dest}/${f}" && ! -L "${dest}/${f}" ]] || continue
    [[ "${f}" != usr/lib/python3.*/site-packages/* ]] || continue
    # first line of the first 200 bytes, matched as text even when the file is binary (-a)
    if head -c 200 "${dest}/${f}" 2> /dev/null | head -n1 | grep -qaE '^#!.*(python|pmpython)'; then
        pyscripts+=("${f}")
    fi
done
if [[ ${#pyscripts[@]} -gt 0 ]]; then
    echo "postprocess.sh: python scripts would ship (the Python tools are not part of this component; add a no line to allow.txt for each):" >&2
    printf '  %s\n' "${pyscripts[@]}" >&2
    exit 1
fi

# strip the shipped ELF files in the artifact tree (a private copy of the checkout), before they are copied
command -v strip > /dev/null || {
    echo "postprocess.sh: strip is not installed" >&2
    exit 1
}
for f in "${shipped[@]}"; do
    [[ -f "${dest}/${f}" && ! -L "${dest}/${f}" ]] || continue
    # ELF files start with the bytes 0x7f 'E' 'L' 'F' (od -c prints them as 177 E L F)
    [[ "$(head -c4 "${dest}/${f}" | od -An -c | tr -d ' ')" == '177ELF' ]] || continue
    chmod u+w "${dest}/${f}"
    strip --strip-unneeded "${dest}/${f}"
done

# Copy the shipped files (symlinks as symlinks) into <out>/root.
mkdir -p "${out}/root"
for f in "${shipped[@]}"; do
    mkdir -p "${out}/root/$(dirname "${f}")"
    cp -a --no-preserve=ownership "${dest}/${f}" "${out}/root/${f}"
done

# shipped symlinks must be relative and resolve to something shipped
for f in "${shipped[@]}"; do
    [[ -L "${out}/root/${f}" ]] || continue
    t=$(readlink "${out}/root/${f}")
    [[ "${t}" != /* && -e "${out}/root/${f}" ]] || {
        echo "postprocess.sh: shipped symlink ${f} -> ${t} is absolute or dangling in the staged tree" >&2
        exit 1
    }
done

# ---- checks on every shipped ELF file
# Collect the shipped regular files that start with the ELF magic.
elfs=()
for f in "${shipped[@]}"; do
    [[ -f "${out}/root/${f}" && ! -L "${out}/root/${f}" ]] || continue
    [[ "$(head -c4 "${out}/root/${f}" | od -An -c | tr -d ' ')" == '177ELF' ]] || continue
    elfs+=("${f}")
done
[[ ${#elfs[@]} -gt 0 ]] || {
    echo "postprocess.sh: no ELF file shipped" >&2
    exit 1
}

for f in "${elfs[@]}"; do
    if readelf -d "${out}/root/${f}" | grep -qE '\((RPATH|RUNPATH)\)'; then
        echo "postprocess.sh: ${f} has an RPATH or RUNPATH" >&2
        exit 1
    fi

    # Highest GLIBC_x.y version among the dynamic symbols (sort -V orders version numbers).
    top=$(objdump -T "${out}/root/${f}" 2>/dev/null | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -uV | tail -n1 || true)
    # The larger of top and max_glibc must be max_glibc, else the file needs a newer glibc.
    if [[ -n "${top}" && "$(printf '%s\n%s\n' "${top}" "${max_glibc}" | sort -V | tail -n1)" != "${max_glibc}" ]]; then
        echo "postprocess.sh: ${f} needs GLIBC_${top}, above the allowed ${max_glibc}" >&2
        exit 1
    fi
done
echo "checked ${#elfs[@]} ELF files: no RPATH/RUNPATH, GLIBC_ at most ${max_glibc}"

readelf -d "${out}/root/${libdir}/libpcp.so.4" | grep -qF 'Library soname: [libpcp.so.4]' || {
    echo "postprocess.sh: libpcp.so.4 lacks its SONAME" >&2
    exit 1
}

# No setuid or setgid bit (mode bits 06000) anywhere in the tree.
if find "${out}/root" -perm /6000 | grep -q .; then
    echo "postprocess.sh: a setuid or setgid file in the tree" >&2
    exit 1
fi

# ---- sysusers.d: upstream's own line, byte for byte
expected_user='u pcp - "Performance Co-Pilot" /var/lib/pcp'
[[ "$(cat "${rec}/pcp.sysusers.in")" == "${expected_user}" ]] || {
    echo "postprocess.sh: debian/pcp.sysusers.in changed upstream: $(cat "${rec}/pcp.sysusers.in")" >&2
    exit 1
}
install -D -m 0644 "${rec}/pcp.sysusers.in" "${out}/root/usr/lib/sysusers.d/pcp.conf"

# ---- tmpfiles.d: /var is not shipped, so what install-sh recorded becomes a tmpfiles file
# shipped_set: the shipped paths as one space separated string, for quick membership tests.
shipped_set=" ${shipped[*]} "
tf="${out}/root/usr/lib/tmpfiles.d/pcp.conf"
mkdir -p "$(dirname "${tf}")"

# The paths that upstream's pcp-reboot-init.conf already declares (second column of every
# non-comment line), so they are not declared twice.
reboot_paths=" $( [[ -f "${dest}/usr/lib/tmpfiles.d/pcp-reboot-init.conf" ]] && awk '!/^#/ && NF {print $2}' "${dest}/usr/lib/tmpfiles.d/pcp-reboot-init.conf" | tr '\n' ' ') "

{
    echo "# Generated by bins/pcp/build.sh from the install-sh record of the PCP 7.2.3 build; do not edit."
    echo "# Directories below /var and /run (owner and mode from install.manifest; pcp-reboot-init.conf declares the run and log ones), then the /var symlinks into /usr and /etc."

    # Directories: lines "d <mode> <owner> <group> <path>" of the install manifest, for paths
    # below /var only, without the components that are not shipped and without the paths the
    # reboot-init file already declares; numeric owner/group 0 becomes root.
    while read -r kind mode owner group path; do
        [[ "${kind}" == d && "${path}" =~ ^/var/ ]] || continue
        [[ "${path}" =~ /(pmie|pmproxy|pmfind|pmsnap|testsuite|pmdas)(/|$) ]] && continue
        [[ "${reboot_paths}" == *" ${path} "* ]] && continue
        [[ "${owner}" == 0 ]] && owner=root
        [[ "${group}" == 0 ]] && group=root
        printf 'd %s 0%s %s %s - -\n' "${path}" "${mode}" "${owner}" "${group}"
    done < "${rec}/install.manifest"

    # Links: the `L+` lines of the tmpfiles record whose link lives below /var and whose
    # target (resolved relative to the link's directory) is a shipped file.
    while read -r type path _m _u _g _a arg; do
        [[ "${type}" == 'L+' && "${path}" =~ ^/var/ ]] || continue
        target=$(realpath -m "$(dirname "${path}")/${arg}")
        [[ "${shipped_set}" == *" ${target#/} "* ]] || continue
        printf 'L+ %s - - - - %s\n' "${path}" "${arg}"
    done < <(sort -u "${rec}/install.tmpfiles")
} > "${tf}"

# Sanity check: the link for the linux PMDA must be there.
grep -q '^L+ /var/lib/pcp/pmdas/linux/pmda_linux.so ' "${tf}" || {
    echo "postprocess.sh: no /var link for the linux PMDA in the generated tmpfiles file:" >&2
    cat "${tf}" >&2
    exit 1
}
echo "generated tmpfiles.d/pcp.conf: $(grep -c '^d ' "${tf}") directories, $(grep -c '^L+ ' "${tf}") links"

# ---- pmcd.conf and local.conf: keep only the PMDAs that are shipped (a line for a missing PMDA would only make pmcd log an error at every start)
# filter_conf FILE: rewrite FILE without the lines whose PMDA directory
# (/var/lib/pcp/pmdas/<name>/) has no shipped master in usr/libexec/pcp/pmdas/<name>.
filter_conf() { # file
    local file=$1 line name kept="" dropped=0
    [[ -f "${file}" ]] || return 0
    while IFS= read -r line; do
        if [[ "${line}" =~ /var/lib/pcp/pmdas/([A-Za-z0-9_]+)/ ]]; then
            name=${BASH_REMATCH[1]}
            if [[ ! -d "${out}/root/usr/libexec/pcp/pmdas/${name}" ]]; then
                echo "dropped from ${file#"${out}"/root/}: ${line}"
                dropped=$((dropped + 1))
                continue
            fi
        fi
        kept+="${line}"$'\n'
    done < "${file}"
    printf '%s' "${kept}" > "${file}"
}
filter_conf "${out}/root/etc/pcp/pmcd/pmcd.conf"
filter_conf "${out}/root/etc/pcp/local.conf"

# pmcd.conf must still carry the pmcd and linux lines after filtering.
grep -qE '^pmcd[[:space:]]' "${out}/root/etc/pcp/pmcd/pmcd.conf" && grep -qE '^linux[[:space:]]' "${out}/root/etc/pcp/pmcd/pmcd.conf" || {
    echo "postprocess.sh: pmcd.conf lost the pmcd or linux line" >&2
    cat "${out}/root/etc/pcp/pmcd/pmcd.conf" >&2
    exit 1
}

# a type=exec check: configure asks systemd-analyze (in the build sandbox) for its version; without it the units are Type=simple, which still works
grep -q '^Type=exec' "${out}/root/usr/lib/systemd/system/pmlogger_check.service" || echo "::warning::pmlogger_check.service is not Type=exec (no systemd-analyze in the BuildStream sandbox?)"

# ---- stage.sh: the licenses, SOURCE and BUILDINFO (and a fresh 0755 copy of three of the binaries)
"${stage}" --out "${out}" --env "${envfile}" --src "${dest}" \
    --bin "${libdir}/libpcp.so.4:root/${libdir}/libpcp.so.4" \
    --bin "usr/libexec/pcp/bin/pmcd:root/usr/libexec/pcp/bin/pmcd" \
    --bin "usr/libexec/pcp/bin/pmlogger:root/usr/libexec/pcp/bin/pmlogger" \
    --license "${recrel}/COPYING:pcp-COPYING" \
    --license "${recrel}/copyright:pcp-copyright" \
    --info "built: PCP ${version}, C-only core, with BuildStream against Dakota's freedesktop-sdk (bins/bst; secure sockets on, system inih); real files below /usr and /etc, /var recreated by tmpfiles.d" \
    --info "the glibc line above is the host that ran this post-processing; the files link the glibc of the Dakota junction pin (${EXTRA_INFO:-no pin info given})"

# Append the libraries needed by the other shipped ELF files (unique names) to BUILDINFO.
{
    echo "shared libraries needed by the other shipped ELF files:"
    for f in "${elfs[@]}"; do
        readelf -d "${out}/root/${f}" | sed -n 's/.*(NEEDED)[[:space:]]*Shared library: \[\(.*\)\]/  \1/p'
    done | sort -u
} >> "${out}/BUILDINFO"

# FILES: manifest of everything under root/ (symlinks included), all under usr/ or etc/
(cd "${out}/root" && find . \( -type f -o -type l \) | sed 's#^\./##' | LC_ALL=C sort) > "${out}/FILES"
if grep -qvE '^(usr|etc)/' "${out}/FILES"; then
    echo "postprocess.sh: a file outside usr/ and etc/ in the tree:" >&2
    grep -vE '^(usr|etc)/' "${out}/FILES" >&2
    exit 1
fi
echo "FILES: $(wc -l < "${out}/FILES") files"
cat "${out}/FILES"
