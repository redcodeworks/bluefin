#!/usr/bin/env bash
# Fill (or refresh) the `ref:` list of the `cargo` source of an element: runs
# `bst source track <element>.bst` inside the bst2 container, the same way local-build.sh
# runs bst, and shows what changed in the element file. Run it when a component's pin (its git
# source) changes, then commit the element.
#
#   bins/bst/track.sh <element>        e.g. extest, scx
#
# Environment: PODMAN (default `podman`), BST2_IMAGE. Needs network (the junction, the git
# sources and static.crates.io). `bst source track` also (re)tracks nothing else: the git
# sources carry a pinned ref and no `track:` branch, so only the crate list changes; the diff
# below must show only the `ref:` of the cargo source.
set -euo pipefail

# Directory of this script (bins/bst), independent of the caller's working directory.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# The element name; it must be a plain name with an element file next to this script.
el="${1:?element name, e.g. extest or scx}"
[[ "${el}" =~ ^[a-z0-9_-]+$ && -f "${here}/elements/${el}.bst" ]] || {
    echo "track.sh: no element bins/bst/elements/${el}.bst" >&2
    exit 1
}

podman_cmd="${PODMAN:-podman}"
image="${BST2_IMAGE:-registry.gitlab.com/freedesktop-sdk/infrastructure/freedesktop-sdk-docker-images/bst2@sha256:5fd24ecf09e1f9131e47bbdecb27e34681d78927bab024f10a7cb63cf884a139}"
cache="${BST_TRACK_CACHE:-${HOME}/.cache/bluefin-bst-track}"
mkdir -p "${cache}"

# Track inside the container: bins/bst is mounted read-write, so the element file is updated
# in place.
# shellcheck disable=SC2086  # PODMAN may be `sudo podman`
${podman_cmd} run --rm --privileged --device /dev/fuse --network=host \
    -v "${here}:/src:rw" -v "${cache}:/root/.cache/buildstream:rw" -w /src \
    "${image}" bash -c 'set -euo pipefail; bst --no-interactive source track "$1.bst"' -- "${el}"

# With `sudo podman` the rewritten files belong to root: hand them back to the calling user.
if [[ "${podman_cmd}" == sudo* ]]; then
    sudo chown -R "$(id -u):$(id -g)" "${here}"
fi

# Report: the number of crates in the ref list, then the diff of the element file.
file="${here}/elements/${el}.bst"
n=$(grep -cE '^\s*- name: ' "${file}" || true)
echo "${el}.bst: ${n} crates in the cargo ref"
git -C "${here}" diff --stat -- "elements/${el}.bst" || true

# Changed lines only, minus the diff headers and the per-crate lines (name, version, sha, ref),
# so anything unexpected stands out.
git -C "${here}" diff -U0 -- "elements/${el}.bst" |
    grep -E '^[+-]' |
    grep -vE '^(\+\+\+|---)' |
    grep -vE '^[+-]\s*(- name:|version:|sha:|ref:)' || true

[[ "${n}" -gt 0 ]] || {
    echo "track.sh: the element has no crates after tracking" >&2
    exit 1
}
