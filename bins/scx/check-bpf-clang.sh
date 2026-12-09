#!/usr/bin/env bash
# Hard assertion for the BPF clang of the scx stage (BPF_CLANG): it must run on this builder, list the bpf target and accept the options scx passes.
#   check-bpf-clang.sh <clang>
set -euo pipefail
clang="${1:?clang}"
"${clang}" --version | head -2
"${clang}" --print-targets | grep -qiE '^[[:space:]]+bpf\b' || { echo "check-bpf-clang.sh: ${clang} has no bpf target:" >&2; "${clang}" --print-targets >&2; exit 1; }
real=$(readlink -f "${clang}")
top=$(objdump -T "${real}" 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -n1 || true)
echo "clang needs at most GLIBC_${top:-none}; builder glibc: $(ldd --version | head -1)"
ver=$("${clang}" --version | sed -n 's/.*version \([0-9]*\)\..*/\1/p' | head -1)
t=$(mktemp -d)
trap 'rm -rf "${t}"' EXIT
: > "${t}/e.c"
opts=(-mllvm -disable-ldsx)
[[ "${ver}" -lt 22 ]] || opts+=(-mllvm -disable-gotox)
"${clang}" -target bpf -mcpu=v4 "${opts[@]}" -c "${t}/e.c" -o "${t}/e.o" || { echo "check-bpf-clang.sh: ${clang} rejects ${opts[*]} for -target bpf -mcpu=v4" >&2; exit 1; }
echo "ok: ${clang} (clang ${ver}) has bpf and accepts ${opts[*]}"
