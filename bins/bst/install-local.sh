#!/usr/bin/env bash
# Install a dakota-bins component from a LOCAL build under a prefix (default /usr/local), so a
# machine that runs stock Dakota can keep the files the bluefin layer used to ship. Maintainer
# tool: it is not used by CI and nothing in the image reads it.
#
#   bins/bst/install-local.sh <component> [--prefix DIR] [--from-out DIR] [--dry-run]
#                             [--verify | --remove]
#
# default      BUILD with bins/bst/local-build.sh (work and out dirs under
#              ${XDG_CACHE_HOME:-$HOME/.cache}/bins-local/<component>/, so the BuildStream cache
#              is reused; no sudo), then INSTALL the post-processed output into
#              <prefix>/lib/<component>/ and write SHA256SUMS next to the files. The install
#              step is ONE privileged call (one sudo, one YubiKey touch).
# --from-out   skip the build and install an existing post-processed output directory
#              (what local-build.sh leaves in its <out dir>, e.g. one checked out of a distrobox)
# --verify     sha256sum -c SHA256SUMS in the install dir; exit non-zero on a mismatch, a missing
#              or an extra file; no sudo. The persistence test after an image upgrade.
# --remove     remove <prefix>/lib/<component> (one sudo); refuses any other path
# --dry-run    print every command and path, change nothing (the build included)
#
# Environment: SUDO (default `sudo`; empty means none, root never uses it; tests set SUDO=),
# XDG_CACHE_HOME, PODMAN and the other local-build.sh variables.
#
# Scope: ONLY components in the table below. extest is relocatable (no path is baked in). The
# others (gamemode, fuse2, scx, pcp) bake --prefix=/usr into units and paths, so copying them is
# not enough; they get their own install map here when a relocatable build exists. PCP never.
set -euo pipefail

# Directory of this script (bins/bst), independent of the caller's working directory.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# The per-component install table: files as <mode>:<path in the output> (copied to the same
# relative path), and directories whose regular files are copied with mode 0644. Add a component
# by adding an entry to both arrays.
declare -A install_files=(
    [extest]="0755:lib64/libextest.so 0755:lib/x86_64-linux-gnu/libextest.so 0644:SOURCE 0644:BUILDINFO"
)
declare -A install_dirs=(
    [extest]="LICENSES"
)

usage() {
    echo "usage: install-local.sh <component> [--prefix DIR] [--from-out DIR] [--dry-run] [--verify | --remove]" >&2
    exit 2
}

die() {
    echo "install-local.sh: $*" >&2
    exit 1
}

# The privileged part of an install: copy the validated files into a fresh temp dir beside the
# target, write SHA256SUMS, then swap the directory in. Runs as root (declare -f ships it to
# one sudo call), so it uses only coreutils and trusts nothing but its arguments.
#   do_install <out dir> <prefix> <component> "<mode:path ...>" "<dir ...>"
do_install() {
    set -euo pipefail
    local src="$1" prefix="$2" comp="$3" files="$4" dirs="$5"
    local parent="${prefix}/lib" dest="${prefix}/lib/${comp}" tmp spec f
    [[ ! -L "${parent}" && ! -L "${dest}" ]] || {
        echo "install-local.sh: ${parent} or ${dest} is a symlink, refusing" >&2
        return 1
    }
    mkdir -p "${parent}"
    tmp=$(mktemp -d "${parent}/.${comp}.new.XXXXXX")
    for spec in ${files}; do
        install -Dm"${spec%%:*}" "${src}/${spec#*:}" "${tmp}/${spec#*:}"
    done
    for f in ${dirs}; do
        (cd "${src}" && find "${f}" -type f -print0) | while IFS= read -r -d '' p; do
            install -Dm0644 "${src}/${p}" "${tmp}/${p}"
        done
    done
    (cd "${tmp}" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | LC_ALL=C sort | xargs -d '\n' sha256sum > SHA256SUMS)
    chmod 0644 "${tmp}/SHA256SUMS"
    chmod 0755 "${tmp}"
    # a directory cannot be renamed over a non-empty one: move the old aside, rename the new in, drop the old
    if [[ -e "${dest}" ]]; then
        mv "${dest}" "${tmp}.old"
    fi
    mv "${tmp}" "${dest}"
    rm -rf "${tmp}.old"
}

# The privileged part of --remove: refuses anything but exactly <prefix>/lib/<component>.
#   do_remove <prefix> <component> <path>
do_remove() {
    set -euo pipefail
    local prefix="$1" comp="$2" path="$3"
    [[ "${path}" == "${prefix}/lib/${comp}" && "${path##*/}" == "${comp}" ]] || {
        echo "install-local.sh: refusing to remove ${path}: not ${prefix}/lib/${comp}" >&2
        return 1
    }
    [[ ! -L "${path}" ]] || {
        echo "install-local.sh: ${path} is a symlink, refusing" >&2
        return 1
    }
    rm -rf --one-file-system -- "${path}"
}

# Arguments.
comp=""
prefix="/usr/local"
from_out=""
mode=install
dry=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix) prefix="${2:-}"; shift 2 || usage ;;
        --from-out) from_out="${2:-}"; shift 2 || usage ;;
        --dry-run) dry=1; shift ;;
        --verify) mode=verify; shift ;;
        --remove) mode=remove; shift ;;
        -h | --help) usage ;;
        -*) echo "install-local.sh: unknown option $1" >&2; usage ;;
        *) [[ -z "${comp}" ]] || usage; comp="$1"; shift ;;
    esac
done
[[ -n "${comp}" ]] || usage

# The component: same name pattern as local-build.sh, and listed in components.tsv.
mapfile -t all_comps < <(grep -vE '^[[:space:]]*(#|$)' "${here}/../components.tsv" | cut -f1)
[[ "${comp}" =~ ^[a-z0-9_-]+$ && " ${all_comps[*]} " == *" ${comp} "* ]] ||
    die "${comp} is not a component of bins/components.tsv"
[[ -n "${install_files[${comp}]:-}" ]] ||
    die "${comp} bakes --prefix=/usr into its units/paths: not relocatable by copying, see docs (CLAUDE.md, 'install-local.sh'); only extest is supported"

# The prefix: absolute, not /, no .. and no whitespace; one trailing slash is dropped.
[[ -n "${prefix}" ]] || die "empty --prefix"
[[ "${prefix}" =~ [[:space:]] ]] && die "the prefix contains whitespace: ${prefix}"
[[ "${prefix}" == /* ]] || die "the prefix must be an absolute path: ${prefix}"
[[ "/${prefix}/" != *"/../"* ]] || die "the prefix contains ..: ${prefix}"
[[ "${prefix}" =~ //  ]] && die "the prefix contains //: ${prefix}"
prefix="${prefix%/}"
[[ -n "${prefix}" ]] || die "the prefix must not be /"
dest="${prefix}/lib/${comp}"

# Privilege: SUDO from the environment (default sudo), none for root or when SUDO is empty.
sudo_cmd=()
if [[ "${EUID}" -ne 0 ]]; then
    read -ra sudo_cmd <<< "${SUDO-sudo}"
fi

# Print a command and run it unless this is a dry run.
run() {
    echo "+ $*"
    [[ "${dry}" -eq 1 ]] || "$@"
}

# ---- --verify: no sudo, nothing is changed.
if [[ "${mode}" == verify ]]; then
    echo "verify ${dest}"
    [[ "${dry}" -eq 0 ]] || {
        echo "+ (cd ${dest} && sha256sum -c SHA256SUMS; compare the file list)"
        exit 0
    }
    [[ -d "${dest}" && ! -L "${dest}" && -f "${dest}/SHA256SUMS" ]] || die "${dest}/SHA256SUMS not found: is ${comp} installed?"
    (cd "${dest}" && sha256sum -c SHA256SUMS) || die "checksum mismatch or missing file in ${dest}"
    # an extra file is a difference too
    listed=$(cd "${dest}" && sed 's/^[0-9a-f]*  //' SHA256SUMS | LC_ALL=C sort)
    present=$(cd "${dest}" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | LC_ALL=C sort)
    [[ "${listed}" == "${present}" ]] || die "the files in ${dest} differ from SHA256SUMS"
    echo "ok: ${dest} matches SHA256SUMS"
    exit 0
fi

# ---- --remove: one privileged call.
if [[ "${mode}" == remove ]]; then
    echo "remove ${dest}"
    if [[ "${dry}" -eq 1 ]]; then
        echo "+ ${sudo_cmd[*]} bash -c <do_remove ${prefix} ${comp} ${dest}>"
        exit 0
    fi
    "${sudo_cmd[@]}" bash -c "$(declare -f do_remove)"'; do_remove "$@"' _ "${prefix}" "${comp}" "${dest}"
    echo "removed ${dest}"
    exit 0
fi

# ---- install: build (unless --from-out), validate, one privileged copy.
cache="${XDG_CACHE_HOME:-${HOME}/.cache}/bins-local/${comp}"
if [[ -z "${from_out}" ]]; then
    from_out="${cache}/out"
    run "${here}/local-build.sh" "${comp}" "${cache}/work" "${from_out}"
else
    [[ "${from_out}" == /* ]] || from_out="$(pwd)/${from_out}"
    echo "using the existing output ${from_out} (no build)"
fi

if [[ "${dry}" -eq 1 && ! -d "${from_out}" ]]; then
    echo "(dry run: ${from_out} does not exist yet, its content is not checked)"
else
    [[ -d "${from_out}" ]] || die "${from_out} is not a directory"
    # every file and directory of the map must be there, as regular non-empty files
    for spec in ${install_files[${comp}]}; do
        [[ -f "${from_out}/${spec#*:}" && ! -L "${from_out}/${spec#*:}" && -s "${from_out}/${spec#*:}" ]] ||
            die "${from_out}/${spec#*:} is missing, empty or a symlink"
    done
    for d in ${install_dirs[${comp}]}; do
        [[ -d "${from_out}/${d}" && ! -L "${from_out}/${d}" ]] || die "${from_out}/${d} is missing or a symlink"
        find "${from_out}/${d}" -type f | grep -q . || die "${from_out}/${d} holds no file"
    done
    # no symlink anywhere in the mapped parts and no setuid or setgid bit
    mapfile -t roots < <(for spec in ${install_files[${comp}]}; do echo "${from_out}/${spec#*:}"; done; for d in ${install_dirs[${comp}]}; do echo "${from_out}/${d}"; done)
    [[ -z "$(find "${roots[@]}" -type l)" ]] || die "a symlink in ${from_out}, refusing"
    [[ -z "$(find "${roots[@]}" -perm /6000)" ]] || die "a setuid or setgid file in ${from_out}, refusing"
fi

echo "install ${from_out} -> ${dest}"
for spec in ${install_files[${comp}]}; do echo "  ${spec%%:*} ${dest}/${spec#*:}"; done
for d in ${install_dirs[${comp}]}; do echo "  0644 ${dest}/${d}/ (regular files)"; done
echo "  0644 ${dest}/SHA256SUMS"
if [[ "${dry}" -eq 1 ]]; then
    echo "+ ${sudo_cmd[*]} bash -c <do_install ${from_out} ${prefix} ${comp}>"
    exit 0
fi
"${sudo_cmd[@]}" bash -c "$(declare -f do_install)"'; do_install "$@"' _ "${from_out}" "${prefix}" "${comp}" "${install_files[${comp}]}" "${install_dirs[${comp}]}"
echo "installed ${dest}; SHA256SUMS:"
cat "${dest}/SHA256SUMS"
echo "check later with: bins/bst/install-local.sh ${comp} --prefix ${prefix} --verify"
