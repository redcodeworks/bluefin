#!/usr/bin/env bash
# Build the dakota-bins components with BuildStream against Dakota's own runtime and
# post-process them into the component outputs. THE one command, used by CI (bins.yml)
# and for a local replay:
#
#   bins/bst/local-build.sh <component|all> <work dir> <out dir>
#
# <component>  one name of bins/components.tsv: bins/bst/elements/<component>.bst is
#              built, bins/<component>/postprocess.sh turns it into <out dir>
#              (root/, LICENSES, SOURCE, ...)
# all          every component of bins/components.tsv in ONE bst session (the stack
#              element all.bst); the outputs go to <out dir>/<component>/ (what bins.yml
#              tars and assemble.sh reads)
# <work dir>   scratch: `cache/` is BuildStream's cache (a few GB; reuse it to skip the
#              pulls), `checkout/<component>/` gets the artifact trees
#
# Environment:
#   PODMAN                          default `podman`; CI uses `sudo podman`
#   BST_ARTIFACT_STORE              host directory of a local artifact server (see below)
#   BST_PODMAN_ARGS                 extra `podman run` arguments
#   RETRY_ATTEMPTS, RETRY_BASE_SLEEP  see retry.sh
#   BST2_IMAGE                      default the freedesktop-sdk bst2 image PINNED BY DIGEST (BuildStream 2.8.2, 1.88 GB); bump: CLAUDE.md "Bumping pins by hand"
#   STAGE_SH, MAX_GLIBC             passed on to the postprocess scripts
#
# What it does: podman run --privileged --device /dev/fuse --network=host (the way Dakota's
# own Justfile runs bst) with bins/bst as the project: `bst --on-error continue build`
# (builds everything it can and names EVERY failed element; pulls the prebuilt artifacts
# of Dakota's freedesktop-sdk from the public caches and compiles only our components),
# then `bst artifact checkout --deps none` per component, then
# bins/<component>/postprocess.sh on the host (needs readelf, objdump, strip, find,
# realpath). Needs network.
set -euo pipefail

# Directory of this script (bins/bst), independent of the caller's working directory.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# Arguments (each one is required) and the settings taken from the environment.
target="${1:?component name or all}"
work="${2:?work dir}"
out="${3:?out dir}"
podman_cmd="${PODMAN:-podman}"
image="${BST2_IMAGE:-registry.gitlab.com/freedesktop-sdk/infrastructure/freedesktop-sdk-docker-images/bst2@sha256:5fd24ecf09e1f9131e47bbdecb27e34681d78927bab024f10a7cb63cf884a139}"

# All component names: first column of components.tsv, comment and blank lines skipped.
mapfile -t all_comps < <(grep -vE '^[[:space:]]*(#|$)' "${here}/../components.tsv" | cut -f1)
[[ ${#all_comps[@]} -gt 0 ]] || {
    echo "local-build.sh: no component in bins/components.tsv" >&2
    exit 1
}

# The components to build: all of them, or the one named on the command line.
if [[ "${target}" == all ]]; then
    comps=("${all_comps[@]}")
else
    comps=("${target}")
fi

# Every component must be listed in components.tsv and have an element and an executable
# post-processing script; the name pattern keeps it safe to use in paths.
for c in "${comps[@]}"; do
    [[ "${c}" =~ ^[a-z0-9_-]+$ && " ${all_comps[*]} " == *" ${c} "* && -f "${here}/elements/${c}.bst" && -x "${here}/../${c}/postprocess.sh" ]] ||
        {
            echo "local-build.sh: ${c} is not a component of bins/components.tsv with bins/bst/elements/${c}.bst and bins/${c}/postprocess.sh" >&2
            exit 1
        }
done

# Start from empty checkout and output directories; the BuildStream cache is kept.
mkdir -p "${work}/cache" "${work}/checkout"
work=$(cd "${work}" && pwd)
rm -rf "${work}/checkout" "${out}"
mkdir -p "${work}/checkout"

# retry.sh re-runs the whole container run when the fetch hit a network or HTTP error (cold
# runners have no git cache and gitlab.gnome.org answered 503); the cache dir keeps what was
# done.
# BST_PODMAN_ARGS (optional, word-split) adds arguments to `podman run`, e.g.
# BST_PODMAN_ARGS="--add-host gitlab.gnome.org:127.0.0.1" to simulate an outage of that host.
#
# BST_ARTIFACT_STORE (optional, a host directory): a local artifact server
# (bins/bst/artifact-server.py, push enabled) runs inside the container with that directory
# as storage. It is given to bst as a PULL-ONLY remote (push: false) next to Dakota's two
# read-only caches, and after the build only the artifacts of OUR components are pushed to it
# with `bst artifact push --deps none`, so an unchanged element is pulled from it instead of
# compiled in a later run (CI restores and saves the directory with actions/cache). Why not
# let `bst build` push: it pushes every artifact it PULLED as well (measured 2026-12-10: 115
# toolchain artifacts, 8 GB, in the first try), and the store must hold our five elements
# only (tens of MB).
store_args=()
if [[ -n "${BST_ARTIFACT_STORE:-}" ]]; then
    mkdir -p "${BST_ARTIFACT_STORE}"
    store_args=(-v "$(cd "${BST_ARTIFACT_STORE}" && pwd):/store:rw" -e BST_STORE=/store)
fi

# git (as root in the container) refuses a repository owned by another user ("dubious
# ownership"); a restored CI cache is owned by the runner user, so every directory is trusted
# here (the container is ephemeral and only holds pinned sources).
#
# The script given to `bash -c` below runs INSIDE the container: it starts the artifact server
# when BST_STORE is set, builds the stack or the single element, pushes our own elements to
# the store, and checks out each artifact tree into /ckout/<component>.
# shellcheck disable=SC2086  # BST_PODMAN_ARGS is meant to be word-split
"${here}/retry.sh" ${podman_cmd} run --rm --privileged --device /dev/fuse --network=host ${BST_PODMAN_ARGS:-} "${store_args[@]}" \
    -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0="*" \
    -v "${here}:/src:rw" -v "${work}/cache:/root/.cache/buildstream:rw" -v "${work}/checkout:/ckout:rw" -w /src \
    "${image}" bash -c 'set -euo pipefail; t="$1"; shift
        conf=()
        if [ -n "${BST_STORE:-}" ]; then
            python3 /src/artifact-server.py /store 127.0.0.1:11002 > /tmp/artifact-server.log 2>&1 &
            for i in $(seq 1 60); do (echo > /dev/tcp/127.0.0.1/11002) 2> /dev/null && break; sleep 1; done
            printf "artifacts:\n  servers:\n  - url: http://127.0.0.1:11002\n    type: all\n" > /tmp/bst-user.conf
            conf=(--config /tmp/bst-user.conf)
        fi
        bst --no-interactive "${conf[@]}" --on-error continue build "${t}.bst"
        if [ -n "${BST_STORE:-}" ]; then
            # push only our own elements (see above); the artifact server is the only push target
            els=(); for c in "$@"; do els+=("${c}.bst"); done
            bst --no-interactive "${conf[@]}" artifact push --deps none --artifact-remote http://127.0.0.1:11002 "${els[@]}"
        fi
        for c in "$@"; do bst --no-interactive "${conf[@]}" artifact checkout --deps none --directory "/ckout/${c}" "${c}.bst"; done' -- "${target}" "${comps[@]}"

# With `sudo podman` the checkout belongs to root: hand it back to the calling user.
if [[ "${podman_cmd}" == sudo* ]]; then
    sudo chown -R "$(id -u):$(id -g)" "${work}/checkout"
fi

# The Dakota commit pinned in the junction element (the line `  ref: <sha>`), recorded in
# BUILDINFO through EXTRA_INFO.
dakota_ref=$(sed -n 's/^  ref: //p' "${here}/elements/dakota.bst")

# Post-process each checked-out artifact tree on the host. For `all` every component gets its
# own sub-directory of <out dir>; for a single component the output goes to <out dir> itself.
for c in "${comps[@]}"; do
    [[ -d "${work}/checkout/${c}" ]] || {
        echo "local-build.sh: the artifact checkout of ${c} is missing (see the bst output above)" >&2
        exit 1
    }

    if [[ "${target}" == all ]]; then
        dest="${out}/${c}"
    else
        dest="${out}"
    fi

    echo "=== post-processing ${c} -> ${dest}"
    EXTRA_INFO="dakota commit ${dakota_ref}, bst2 image ${image}" \
        "${here}/../${c}/postprocess.sh" "${here}/../${c}/upstream.env" "${work}/checkout/${c}" "${dest}"
done

echo "component output(s) in ${out}: ${comps[*]}"
