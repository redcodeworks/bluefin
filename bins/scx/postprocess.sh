#!/usr/bin/env bash
# Post-process the BuildStream artifact of bins/bst/elements/scx.bst into the component output of dakota-bins:
#
#   postprocess.sh <upstream.env> <artifact tree> <out dir>      (the scheduler list is schedulers.tsv next to this script, or $SCHEDULERS_TSV)
#
# Output (unchanged from the Ubuntu recipe): bin/<scheduler>, LICENSES/scx-LICENSE and <scheduler>-LICENSE (where the scheduler's directory has one), SOURCE, BUILDINFO and
# schedulers.tsv: one line per scheduler, FOUR tab separated fields, no header, in the order of the source file:  name  binary path  minimum kernel  description
# (minimum kernel may be empty; the other fields never are). Adding a scheduler is a line in schedulers.tsv plus the name in the `schedulers` variable of the element
# (tests/check.py compares the two). Checks: every binary is an ELF with no RPATH/RUNPATH and GLIBC_ at most MAX_GLIBC (Dakota 20261207 has 2.44), no setuid; stripped.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
envfile="${1:?upstream.env}"
dest="${2:?artifact tree}"
out="${3:?out dir}"
list="${SCHEDULERS_TSV:-${here}/schedulers.tsv}"
stage="${STAGE_SH:-${here}/../lib/stage.sh}"
max_glibc="${MAX_GLIBC:-2.44}"
dest=$(cd "${dest}" && pwd)
rec=usr/share/dakota-bins/scx-record

mapfile -t rows < <(grep -vE '^[[:space:]]*(#|$)' "${list}" || true)
[[ ${#rows[@]} -gt 0 ]] || { echo "postprocess.sh: no scheduler in ${list}" >&2; exit 1; }
[[ -s "${dest}/${rec}/scx-LICENSE" ]] || { echo "postprocess.sh: ${rec}/scx-LICENSE is missing (the element did not record it)" >&2; exit 1; }
command -v strip > /dev/null || { echo "postprocess.sh: strip is not installed" >&2; exit 1; }

names=() args=() manifest=()
for row in "${rows[@]}"; do
    fields=$(awk -F'\t' '{print NF}' <<<"${row}")
    [[ "${fields}" == 3 ]] || { echo "postprocess.sh: '${row}' must have exactly three tab separated fields (name, minimum kernel, description)" >&2; exit 1; }
    n=$(awk -F'\t' '{print $1}' <<<"${row}")
    kernel=$(awk -F'\t' '{print $2}' <<<"${row}")
    desc=$(awk -F'\t' '{print $3}' <<<"${row}")
    [[ "${n}" =~ ^[a-z0-9_]+$ ]] || { echo "postprocess.sh: bad scheduler name '${n}'" >&2; exit 1; }
    [[ " ${names[*]:-} " != *" ${n} "* ]] || { echo "postprocess.sh: duplicate scheduler: ${n}" >&2; exit 1; }
    [[ -z "${kernel}" || "${kernel}" =~ ^[0-9]+\.[0-9]+$ ]] || { echo "postprocess.sh: ${n}: minimum kernel must be MAJOR.MINOR or empty (got '${kernel}')" >&2; exit 1; }
    [[ -n "${desc}" && "${desc}" != " "* && "${desc}" != *" " && ${#desc} -le 120 ]] || { echo "postprocess.sh: ${n}: the description must be one non-empty line of at most 120 characters" >&2; exit 1; }
    f="usr/bin/${n}"
    [[ -f "${dest}/${f}" ]] || { echo "postprocess.sh: the build produced no ${f}" >&2; (cd "${dest}" && find . -type f | sort) >&2; exit 1; }
    chmod u+w "${dest}/${f}"
    strip --strip-unneeded "${dest}/${f}"
    if readelf -d "${dest}/${f}" | grep -qE '\((RPATH|RUNPATH)\)'; then echo "postprocess.sh: ${f} has an RPATH or RUNPATH" >&2; exit 1; fi
    top=$(objdump -T "${dest}/${f}" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -uV | tail -n1 || true)
    echo "${f}: highest GLIBC_${top:-none}; needs: $(readelf -d "${dest}/${f}" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | tr '\n' ' ')"
    if [[ -n "${top}" && "$(printf '%s\n%s\n' "${top}" "${max_glibc}" | sort -V | tail -n1)" != "${max_glibc}" ]]; then
        echo "postprocess.sh: ${f} needs GLIBC_${top}, above the allowed ${max_glibc}" >&2; exit 1
    fi
    names+=("${n}")
    args+=(--bin "${f}:bin/${n}")
    if [[ -s "${dest}/${rec}/${n}-LICENSE" ]]; then
        args+=(--license "${rec}/${n}-LICENSE:${n}-LICENSE")
    else
        echo "postprocess.sh: ${n} has no LICENSE of its own; the repository LICENSE covers it"
    fi
    manifest+=("$(printf '%s\t%s\t%s\t%s' "${n}" "bin/${n}" "${kernel}" "${desc}")")
done
# the build must not have produced a scheduler that is not listed
extra=$(cd "${dest}/usr/bin" && ls | grep -vxF -f <(printf '%s\n' "${names[@]}") || true)
[[ -z "${extra}" ]] || { echo "postprocess.sh: usr/bin holds files that are not in ${list}: ${extra}" >&2; exit 1; }
if find "${dest}/usr/bin" -perm /6000 | grep -q .; then echo "postprocess.sh: a setuid or setgid file in the tree" >&2; exit 1; fi

mkdir -p "${out}"
"${stage}" --out "${out}" --env "${envfile}" --src "${dest}" --license "${rec}/scx-LICENSE:scx-LICENSE" "${args[@]}" \
    --info "schedulers: ${names[*]}" \
    --info "built: cargo --release --frozen --offline with BuildStream against Dakota's freedesktop-sdk, crates vendored by the cargo source" \
    --info "the glibc line above is the host that ran this post-processing; the files link the glibc of the Dakota junction pin (${EXTRA_INFO:-no pin info given})"
printf '%s\n' "${manifest[@]}" > "${out}/schedulers.tsv"
echo "schedulers.tsv: ${#manifest[@]} schedulers"
echo "output files:"; (cd "${out}" && find . -type f | sort)
