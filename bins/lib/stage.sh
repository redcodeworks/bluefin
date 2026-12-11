#!/usr/bin/env bash
# Assemble the content of a binary image in <out> (the final scratch stage copies it to /):
# the binaries, the upstream licenses, SOURCE and BUILDINFO. Nothing is verified here: the
# real check that the binaries run is the ldd and smoke run in dakota:stable in the assemble
# job.
#
#   stage.sh --out DIR --env upstream.env --src SRCDIR
#            --bin <path in SRCDIR>:<path in the image>      (repeat; installed mode 0755)
#            --license <path in SRCDIR>:<name in /LICENSES>  (repeat)
#            --source <text>   (repeat; a line appended to SOURCE, e.g. a statically linked
#                               library: name, url, version, pin)
#            --info <text>     (repeat; a line added to BUILDINFO, e.g. the build targets)
#
# SOURCE: repository URL (what was built from: the fork for extest), upstream URL (the project
# being followed), tag (a label when the repository is a fork), 40-hex commit (the exact
# source of the binaries).
#
# BUILDINFO: rustc, cargo, clang, glibc (or the contents of $BUILDINFO_TOOLCHAIN_FILE when
# set: the versions recorded inside a BuildStream sandbox), the extra --info lines and the
# shared libraries each staged file needs (readelf NEEDED) (so a consumer can check its image
# has them).
set -euo pipefail

# Directory of this script; the parser of the upstream.env pin file lives next to it.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=upstream-env.sh
source "${here}/upstream-env.sh"

# Command line: scalar options once, list options repeated.
out="" envfile="" src=""
bins=() licenses=() infos=() sources=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --out)
            out=$2
            shift 2
            ;;
        --env)
            envfile=$2
            shift 2
            ;;
        --src)
            src=$2
            shift 2
            ;;
        --bin)
            bins+=("$2")
            shift 2
            ;;
        --license)
            licenses+=("$2")
            shift 2
            ;;
        --info)
            infos+=("$2")
            shift 2
            ;;
        --source)
            sources+=("$2")
            shift 2
            ;;
        *)
            echo "stage.sh: unknown argument $1" >&2
            exit 2
            ;;
    esac
done

[[ -n "${out}" && -n "${envfile}" && -n "${src}" ]] || {
    echo "stage.sh: --out, --env and --src are required" >&2
    exit 2
}
[[ ${#bins[@]} -gt 0 && ${#licenses[@]} -gt 0 ]] || {
    echo "stage.sh: at least one --bin and one --license are required" >&2
    exit 2
}

# Sets UPSTREAM_REPO, UPSTREAM_WATCH, UPSTREAM_TAG and UPSTREAM_COMMIT (or fails).
upstream_env_load "${envfile}"

# Binaries: each argument is "<path in SRCDIR>:<path in the image>"; "${pair%%:*}" is the part
# before the first colon, "${pair#*:}" the part after it.
staged=()
for pair in "${bins[@]}"; do
    from="${src}/${pair%%:*}" to="${pair#*:}"
    [[ -f "${from}" ]] || {
        echo "stage.sh: build output missing: ${from}" >&2
        exit 1
    }
    install -D -m 0755 "${from}" "${out}/${to}"
    staged+=("${to}")
done

# License files, same "<from>:<to>" form; they go to /LICENSES.
for pair in "${licenses[@]}"; do
    from="${src}/${pair%%:*}" to="${pair#*:}"
    [[ -s "${from}" ]] || {
        echo "stage.sh: license file missing or empty: ${from}" >&2
        exit 1
    }
    install -D -m 0644 "${from}" "${out}/LICENSES/${to}"
done

# no build date here: SOURCE is part of the image content, which must be the same for the same inputs (the date of a build is its registry tag)
{
    echo "repository=https://github.com/${UPSTREAM_REPO}"
    echo "upstream=https://github.com/${UPSTREAM_WATCH}"
    echo "tag=${UPSTREAM_TAG}"
    echo "commit=${UPSTREAM_COMMIT}"
    for line in "${sources[@]}"; do
        echo "${line}"
    done
} > "${out}/SOURCE"

# tool CMD [ARGS...]: the first line of CMD's output, or "not installed" when CMD is missing.
tool() {
    if command -v "$1" > /dev/null; then
        "$@" 2>&1 | head -n1
    else
        echo "not installed"
    fi
}

# BUILDINFO: tool versions, the extra --info lines, and what each staged file needs.
{
    if [[ -n "${BUILDINFO_TOOLCHAIN_FILE:-}" ]]; then
        # the tool versions the BuildStream sandbox really used (the element recorded them); the host tools below are the CI runner's and would be wrong
        cat "${BUILDINFO_TOOLCHAIN_FILE}"
    else
        echo "rustc: $(tool rustc --version)"
        echo "cargo: $(tool cargo --version)"
        echo "clang: $(tool clang --version)"
        echo "glibc: $(tool ldd --version)"
        if command -v rpm > /dev/null; then
            echo "glibc package: $(rpm -q glibc 2>&1 | head -n1)"
        fi
    fi

    for info in "${infos[@]}"; do
        echo "${info}"
    done

    for to in "${staged[@]}"; do
        echo "needs ${to}:"
        # the shared libraries the file asks for (static ELF data), recorded only; the sed
        # keeps the name inside "Shared library: [name]" and indents it by two spaces
        readelf -d "${out}/${to}" | sed -n 's/.*(NEEDED)[[:space:]]*Shared library: \[\(.*\)\]/  \1/p' | sort -u
    done
} > "${out}/BUILDINFO"

echo "staged: ${staged[*]}"
