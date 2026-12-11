#!/usr/bin/env bash
# Read and validate the two labels of the Dakota base that a bug report to Dakota needs: org.opencontainers.image.version (Dakota's own version, what `bootc status` shows)
# and org.opencontainers.image.revision (Dakota's source commit). Usage: scripts/read-base-labels.sh <image reference, ideally BASE@sha256:...>
# Prints `version=<v>` and `revision=<40 hex>` on stdout (ready to append to $GITHUB_OUTPUT); exits 1 with an `::error::` line when a label is empty or does not look sane,
# so a build never ships `unknown`. Test it on its own with a bare reference (no docker:// prefix): scripts/read-base-labels.sh ghcr.io/projectbluefin/dakota:stable
set -euo pipefail
ref="${1:?usage: read-base-labels.sh <image reference>}"
# skopeo refuses a reference with both a tag and a digest (`name:tag@sha256:...`): drop the tag, keep the digest. Only a tag in the last path component counts, so a registry host:port stays.
if [[ "${ref}" == *@sha256:* ]]; then
  name="${ref%%@*}"; digest="${ref#*@}"
  if [[ "${name}" == */* && "${name##*/}" == *:* ]]; then name="${name%:*}"; fi
  ref="${name}@${digest}"
fi
label() { skopeo inspect --format "{{ index .Labels \"$1\" }}" "docker://${ref}"; }
version=$(label org.opencontainers.image.version)
revision=$(label org.opencontainers.image.revision)
[[ "${version}" =~ ^[0-9]+([.][0-9]+)*$ ]] || { echo "::error::${ref} has no usable org.opencontainers.image.version label (got '${version}'; expected digits like 20261210)"; exit 1; }
[[ "${revision}" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::${ref} has no usable org.opencontainers.image.revision label (got '${revision}'; expected 40 hex characters)"; exit 1; }
echo "version=${version}"
echo "revision=${revision}"
