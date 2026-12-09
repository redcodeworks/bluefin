#!/usr/bin/env bash
# Fail when an ELF file under <dir> needs a GLIBC_ symbol version above <max> (objdump -T). Usage: check-glibc.sh <dir> <max, e.g. 2.44>
set -euo pipefail
dir="${1:?directory}"
max="${2:?max glibc version}"
n=0
while IFS= read -r -d '' f; do
    head -c4 "${f}" | grep -q 'ELF' || continue
    top=$(objdump -T "${f}" 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -n1 || true)
    n=$((n + 1))
    if [[ -n "${top}" && "$(printf '%s\n%s\n' "${top}" "${max}" | sort -V | tail -n1)" != "${max}" ]]; then
        echo "check-glibc.sh: ${f} needs GLIBC_${top}, above ${max}" >&2
        exit 1
    fi
    echo "glibc: ${f#"${dir}"/} needs at most GLIBC_${top:-none}"
done < <(find "${dir}" -type f -print0)
[[ ${n} -gt 0 ]] || { echo "check-glibc.sh: no ELF file under ${dir}" >&2; exit 1; }
