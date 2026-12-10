#!/usr/bin/env bash
# Build the pcp component with BuildStream against Dakota's runtime and post-process it into the component output. THE one command, used by CI (bins.yml) and for a local replay:
#
#   bins/bst/local-build.sh <component> <work dir> <out dir>      (component: a name marked `bst` in bins/components.tsv, today pcp)
#
# <component> bins/bst/elements/<component>.bst is built, bins/<component>/postprocess.sh and upstream.env turn it into the output. One project, one element and one post-processing per component.
# <work dir>  scratch: `cache/` is BuildStream's cache (about 3 GB after a build; reuse it to skip the pulls), `checkout/` gets the artifact tree
# <out dir>   the component output: root/, LICENSES/, SOURCE, BUILDINFO, FILES (what the rest of bins expects); the file list is printed at the end
# Environment: PODMAN (default `podman`; CI uses `sudo podman`), BST2_IMAGE (default the freedesktop-sdk bst2 image, 1.88 GB), STAGE_SH, ALLOW_LIST, MAX_GLIBC (passed to postprocess.sh).
# What it does: podman run --privileged --device /dev/fuse (the way Dakota's own Justfile runs bst) with bins/bst as the project: `bst build pcp.bst` (pulls the prebuilt artifacts
# of Dakota's freedesktop-sdk from the public caches and compiles only PCP), `bst artifact checkout --deps none`, then bins/<component>/postprocess.sh on the host.
# Needs network (the caches, the junction and source git repositories) and the host tools bash, readelf, objdump, strip, find, realpath.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
comp="${1:?component}"
work="${2:?work dir}"
out="${3:?out dir}"
[[ "${comp}" =~ ^[a-z0-9_-]+$ && -f "${here}/elements/${comp}.bst" && -x "${here}/../${comp}/postprocess.sh" ]] || { echo "local-build.sh: no element bins/bst/elements/${comp}.bst or executable bins/${comp}/postprocess.sh" >&2; exit 1; }
podman_cmd="${PODMAN:-podman}"
image="${BST2_IMAGE:-registry.gitlab.com/freedesktop-sdk/infrastructure/freedesktop-sdk-docker-images/bst2}"

mkdir -p "${work}/cache" "${work}/checkout"
work=$(cd "${work}" && pwd)
rm -rf "${work}/checkout/tree" "${out}"
# shellcheck disable=SC2086  # PODMAN may be `sudo podman`
${podman_cmd} run --rm --privileged --device /dev/fuse --network=host \
    -v "${here}:/src:rw" -v "${work}/cache:/root/.cache/buildstream:rw" -v "${work}/checkout:/ckout:rw" -w /src \
    "${image}" bash -c 'set -euo pipefail; bst --no-interactive build "$1.bst"; bst --no-interactive artifact checkout --deps none --directory /ckout/tree "$1.bst"' -- "${comp}"
if [[ "${podman_cmd}" == sudo* ]]; then sudo chown -R "$(id -u):$(id -g)" "${work}/checkout"; fi
[[ -d "${work}/checkout/tree/usr" ]] || { echo "local-build.sh: the artifact checkout has no usr/ (see the bst output above)" >&2; exit 1; }

dakota_ref=$(sed -n 's/^  ref: //p' "${here}/elements/dakota.bst")
EXTRA_INFO="dakota commit ${dakota_ref}, bst2 image ${image}" "${here}/../${comp}/postprocess.sh" "${here}/../${comp}/upstream.env" "${work}/checkout/tree" "${out}"
echo "component output in ${out}: $(wc -l < "${out}/FILES") files in FILES"
