#!/usr/bin/env bash
# The `assemble` stage of src/Containerfile: put the built components together into the
# content of the published image.
#
#   assemble.sh [--allow-empty] <dir> <components.tsv>
#
# <dir> holds one directory per component (scx, extest, ghostty), each with LICENSES/, SOURCE
# and BUILDINFO from stage.sh.
#
# Each component directory stays as it is (the image installer reads them). On top,
# /LICENSES/ is the union of the license directories, /SOURCE and /BUILDINFO are the
# components' files one after the other, each under a [name] heading, and /COMPONENTS lists
# the component names, one per line (what the installer expects to find:
# build_files/install-binaries.sh).
#
# --allow-empty is for the images that carry no component yet (dx/, gx/): zero components give
# an empty /COMPONENTS and empty SOURCE and BUILDINFO. Without the flag (the base image, src/)
# an empty list is an error.
set -euo pipefail

# Optional first argument, then the component directory and the list of components.
allow_empty=0
if [[ "${1:-}" == --allow-empty ]]; then
    allow_empty=1
    shift
fi
dir="${1:?directory}"
tsv="${2:?components.tsv}"

# Read the component names: first tab-separated column, lines starting with # skipped.
comps=()
while IFS=$'\t' read -r name _; do
    [[ -n "${name}" && "${name}" != \#* ]] && comps+=("${name}")
done < "${tsv}"
[[ ${#comps[@]} -gt 0 || "${allow_empty}" == 1 ]] || {
    echo "assemble.sh: no component in ${tsv}" >&2
    exit 1
}

# Every listed component must carry the three files stage.sh writes. The
# `${comps[@]+"${comps[@]}"}` form expands an EMPTY array without an "unbound variable"
# error under `set -u`.
for c in ${comps[@]+"${comps[@]}"}; do
    for f in LICENSES SOURCE BUILDINFO; do
        [[ -e "${dir}/${c}/${f}" ]] || {
            echo "assemble.sh: ${dir}/${c}/${f} is missing" >&2
            exit 1
        }
    done
done

# Every directory in <dir> must be a listed component (no stray leftovers).
for d in "${dir}"/*/; do
    [[ -d "${d}" ]] || continue # no component directory at all (--allow-empty): the glob stays literal
    [[ " ${comps[*]} " == *" $(basename "${d}") "* ]] || {
        echo "assemble.sh: ${d} is not listed in ${tsv}" >&2
        exit 1
    }
done

# /LICENSES: the union of the components' license directories.
mkdir -p "${dir}/LICENSES"
for c in ${comps[@]+"${comps[@]}"}; do
    cp -a "${dir}/${c}/LICENSES/." "${dir}/LICENSES/"
done

# /SOURCE and /BUILDINFO: each component's file under a [name] heading, one after the other.
for f in SOURCE BUILDINFO; do
    : > "${dir}/${f}"
    for c in ${comps[@]+"${comps[@]}"}; do
        {
            echo "[${c}]"
            cat "${dir}/${c}/${f}"
            echo
        } >> "${dir}/${f}"
    done
done

# /COMPONENTS: the names, one per line (empty file for an empty list).
if [[ ${#comps[@]} -gt 0 ]]; then
    printf '%s\n' "${comps[@]}" > "${dir}/COMPONENTS"
else
    : > "${dir}/COMPONENTS"
fi

echo "assembled: ${comps[*]:-<no component>}"
