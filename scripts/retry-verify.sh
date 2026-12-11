#!/usr/bin/env bash
# Run a read-back check (cosign verify) that follows a registry WRITE, and retry it a few
# times: ghcr.io is not read-after-write consistent, and a `cosign verify` four seconds after
# `cosign sign` pushed the signature said `no signatures found` although the signature was
# fine (run 48644388825, 2026-12-10; minutes later it verified).
#
#   retry-verify.sh <command ...>
#       e.g. retry-verify.sh cosign verify --key cosign.pub "${IMAGE}@${DIGEST}"
#
# VERIFY_ATTEMPTS (default 6) tries, VERIFY_SLEEP (default 10) seconds apart; each attempt is
# printed. Success on any attempt exits 0; when ALL attempts fail the LAST command output is
# printed and the exit status is 1: a wrong or missing signature still fails, it only gets a
# minute to appear. Never use this around the signing itself.
set -uo pipefail

n="${VERIFY_ATTEMPTS:-6}"
pause="${VERIFY_SLEEP:-10}"

# A command is required.
[[ $# -gt 0 ]] || {
    echo "retry-verify.sh: no command" >&2
    exit 2
}

# `out` keeps the output of the latest attempt, shown when every attempt failed.
out=""
for ((i = 1; i <= n; i++)); do
    if out=$("$@" 2>&1); then
        echo "verified on attempt ${i}/${n}"
        exit 0
    fi
    # Show only the last line of the failure, and wait before the next attempt (none after
    # the last one).
    echo "attempt ${i}/${n} failed: $(tail -n1 <<<"${out}")"
    ((i < n)) && sleep "${pause}"
done

echo "${out}" >&2
echo "::error::still failing after ${n} attempts: $*" >&2
exit 1
