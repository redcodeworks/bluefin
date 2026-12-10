#!/usr/bin/env bash
# Check that the programs the staged pcp.conf names (PCP_AWK_PROG, PCP_SORT_PROG, PCP_PS_PROG, PCP_WHICH_PROG ...) exist on THIS system; run inside dakota:stable by bins.yml.
#
#   check-conf-progs.sh <pcp.conf>
#
# PCP records the absolute paths of the build host's tools; the scripts of pmcd and pmlogger call them. Skipped: the compiler and make (only used to build PMDAs), Python and Perl
# (not built), and the GUI confirm program. An empty value is skipped as well.
set -uo pipefail
conf="${1:?pcp.conf}"
bad=0 n=0
while IFS= read -r line; do
    [[ "${line}" =~ ^(PCP_[A-Z_]+_PROG)=(.*)$ ]] || continue
    name=${BASH_REMATCH[1]} val=${BASH_REMATCH[2]}
    case "${name}" in PCP_CC_PROG | PCP_MAKE_PROG | PCP_PYTHON_PROG | PCP_PERL_PROG | PCP_XCONFIRM_PROG) continue ;; esac
    val=${val#[\"\']}; val=${val%[\"\']}
    prog=${val%% *}
    [[ -n "${prog}" ]] || continue
    n=$((n + 1))
    if [[ "${prog}" == /* ]]; then
        [[ -x "${prog}" ]] || { echo "pcp.conf: ${name}=${prog} does not exist or is not executable here"; bad=1; continue; }
    else
        command -v "${prog}" > /dev/null || { echo "pcp.conf: ${name}=${prog} is not on the PATH here"; bad=1; continue; }
    fi
    echo "ok ${name}=${prog}"
done < "${conf}"
[[ ${n} -gt 0 ]] || { echo "pcp.conf: no PCP_*_PROG line found in ${conf}"; exit 1; }
exit ${bad}
