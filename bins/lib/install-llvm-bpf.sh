#!/usr/bin/env bash
# Download the pinned official LLVM release into /opt/llvm-bpf: the clang that compiles scx's BPF programs (build tool only, nothing of it is shipped).
#
#   install-llvm-bpf.sh <url> <sha256> [dest, default /opt/llvm-bpf]
#
# The sha256 is verified BEFORE anything is extracted; a mismatch fails the build. Static archives are left out of the extraction to save space.
set -euo pipefail
url="${1:?url}"
sha="${2:?sha256}"
dest="${3:-/opt/llvm-bpf}"
[[ "${url}" == https://github.com/llvm/llvm-project/releases/download/* ]] || { echo "install-llvm-bpf.sh: not a GitHub release URL of llvm-project: ${url}" >&2; exit 1; }
[[ "${sha}" =~ ^[0-9a-f]{64}$ ]] || { echo "install-llvm-bpf.sh: bad sha256 '${sha}'" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
f="${tmp}/llvm.tar.xz"
if command -v curl > /dev/null; then
    curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -o "${f}" "${url}"
elif command -v python3 > /dev/null; then
    python3 -I -c 'import sys,urllib.request; urllib.request.urlretrieve(sys.argv[1], sys.argv[2])' "${url}" "${f}"
else
    echo "install-llvm-bpf.sh: neither curl nor python3 is available to download ${url}" >&2
    exit 1
fi
echo "${sha}  ${f}" | sha256sum -c - || { echo "install-llvm-bpf.sh: checksum mismatch for ${url}: refusing to extract" >&2; exit 1; }
mkdir -p "${dest}"
tar -xJf "${f}" -C "${dest}" --strip-components=1 --exclude='*.a'
echo "installed LLVM from ${url} into ${dest}"
