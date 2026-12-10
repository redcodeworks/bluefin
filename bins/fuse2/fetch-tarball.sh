#!/usr/bin/env bash
# Download the pinned release tarball and unpack it, FAILING unless its sha256 is the pinned one.
#
#   fetch-tarball.sh <tarball.env> <dest-dir>
#
# tarball.env: KEY=VALUE lines (TARBALL_URL, TARBALL_SHA256), `#` comments and blank lines allowed, parsed and never sourced.
# TARBALL_FILE (a local path, for the tests) replaces the download; the checksum is still enforced.
set -euo pipefail
envfile="${1:?tarball.env}"
dest="${2:?destination directory}"
url="" sha=""
while IFS= read -r line || [[ -n "${line}" ]]; do
    line=${line%%#*}
    [[ -n "${line//[[:space:]]/}" ]] || continue
    case "${line}" in
        TARBALL_URL=*) url=${line#TARBALL_URL=} ;;
        TARBALL_SHA256=*) sha=${line#TARBALL_SHA256=} ;;
        *) echo "tarball.env: unexpected line '${line}'" >&2; exit 1 ;;
    esac
done < "${envfile}"
[[ "${url}" =~ ^https://[A-Za-z0-9./_-]+$ ]] || { echo "tarball.env: bad TARBALL_URL '${url}'" >&2; exit 1; }
[[ "${sha}" =~ ^[0-9a-f]{64}$ ]] || { echo "tarball.env: TARBALL_SHA256 must be 64 lowercase hex characters" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
if [[ -n "${TARBALL_FILE:-}" ]]; then cp "${TARBALL_FILE}" "${tmp}/src.tar.gz"; else curl --fail --silent --show-error --location --retry 3 -o "${tmp}/src.tar.gz" "${url}"; fi
got=$(sha256sum "${tmp}/src.tar.gz" | cut -d' ' -f1)
if [[ "${got}" != "${sha}" ]]; then
    echo "::error::${url} has sha256 ${got}, tarball.env pins ${sha} (a replaced tarball? check before changing the pin)" >&2
    exit 1
fi
mkdir -p "${dest}"
tar -xzf "${tmp}/src.tar.gz" -C "${dest}" --strip-components=1
echo "source: ${url} sha256 ${got} -> ${dest}"
