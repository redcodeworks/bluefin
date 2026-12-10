#!/usr/bin/env bash
# Fill (or refresh) the `ref:` list of the `cargo` source of an element: runs `bst source track <element>.bst` inside the bst2 container, the same way local-build.sh runs bst,
# and shows what changed in the element file. Run it when a component's pin (its git source) changes, then commit the element.
#
#   bins/bst/track.sh <element>        e.g. extest, scx
# Environment: PODMAN (default `podman`), BST2_IMAGE. Needs network (the junction, the git sources and static.crates.io). `bst source track` also (re)tracks nothing else: the git sources
# carry a pinned ref and no `track:` branch, so only the crate list changes; the diff below must show only the `ref:` of the cargo source.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
el="${1:?element name, e.g. extest or scx}"
[[ "${el}" =~ ^[a-z0-9_-]+$ && -f "${here}/elements/${el}.bst" ]] || { echo "track.sh: no element bins/bst/elements/${el}.bst" >&2; exit 1; }
podman_cmd="${PODMAN:-podman}"
image="${BST2_IMAGE:-registry.gitlab.com/freedesktop-sdk/infrastructure/freedesktop-sdk-docker-images/bst2}"
cache="${BST_TRACK_CACHE:-${HOME}/.cache/dakota-layers-bst-track}"
mkdir -p "${cache}"
# shellcheck disable=SC2086  # PODMAN may be `sudo podman`
${podman_cmd} run --rm --privileged --device /dev/fuse --network=host \
    -v "${here}:/src:rw" -v "${cache}:/root/.cache/buildstream:rw" -w /src \
    "${image}" bash -c 'set -euo pipefail; bst --no-interactive source track "$1.bst"' -- "${el}"
if [[ "${podman_cmd}" == sudo* ]]; then sudo chown -R "$(id -u):$(id -g)" "${here}"; fi
file="${here}/elements/${el}.bst"
# crates of a git dependency that the cargo source cannot vendor (it would download the crates.io release of the same name and version): the element names them in a marker line
# `# git-crates: <name> <name>`; their entries are removed from the tracked ref (a git source stages the real code, see the element)
gitcrates=$(sed -n 's/^# git-crates: //p' "${file}")
if [[ -n "${gitcrates}" ]]; then
    python3 -I - "${file}" ${gitcrates} <<'PY'
import re, sys
path, names = sys.argv[1], set(sys.argv[2:])
out, skip = [], False
for line in open(path).read().split("\n"):
    m = re.match(r"^(\s*)- name: (\S+)\s*$", line)
    if m:
        skip = m.group(2) in names
        indent = m.group(1)
    elif skip and not re.match(r"^" + re.escape(indent) + r"  \S", line):
        skip = False
    if not skip:
        out.append(line)
open(path, "w").write("\n".join(out))
PY
fi
n=$(grep -cE '^\s*- name: ' "${file}" || true)
echo "${el}.bst: ${n} crates in the cargo ref"
git -C "${here}" diff --stat -- "elements/${el}.bst" || true
git -C "${here}" diff -U0 -- "elements/${el}.bst" | grep -E '^[+-]' | grep -vE '^(\+\+\+|---)' | grep -vE '^[+-]\s*(- name:|version:|sha:|ref:)' || true
[[ "${n}" -gt 0 ]] || { echo "track.sh: the element has no crates after tracking" >&2; exit 1; }
