#!/usr/bin/env bash
# Run a command and retry it when it failed because of a NETWORK or HTTP error, never
# otherwise:
#
#   bins/bst/retry.sh <command ...>
#
# A cold CI runner has no git cache, so BuildStream fetches the sources of the junctions live
# (gitlab.gnome.org answered HTTP 503 for the gnome-build-meta junction, run 48663883663, and
# the bins build died two seconds in). The command's output is shown as it comes and kept;
# when it fails and the output contains a network error (below), the command is run again
# after 20, 40, 80, 160 s (RETRY_ATTEMPTS, default 5; RETRY_BASE_SLEEP, default 20 s, doubled
# each time; both are overridable so the self-test in tests/check.py can be fast). Each retry
# prints the attempt and the host(s) named in the error lines. Any other failure (a compile
# error, an allow-list failure) is NOT retried: the command's own exit status and output
# stand. After the last attempt the exit status of the last run is returned, so a persistent
# failure stays red.
#
# Network errors recognized: unexpected http resp 5xx, HTTP 5xx, Failed to connect, Could not
# resolve host, Connection reset / timed out / refused, Operation timed out, SSL/TLS connect
# errors. `Failed to checkout git ref` is deliberately not on the list: it only counts
# together with one of these.
set -uo pipefail

# A command is required.
[[ $# -gt 0 ]] || {
    echo "retry.sh: no command" >&2
    exit 2
}

attempts="${RETRY_ATTEMPTS:-5}"
sleep_s="${RETRY_BASE_SLEEP:-20}"

# Extended regular expression (grep -E) of the output lines that count as a network error.
pattern='unexpected http resp 5[0-9][0-9]|HTTP/[0-9.]+ 5[0-9][0-9]|HTTP (error )?5[0-9][0-9]|Failed to connect|Could not resolve host|Connection (reset|timed out|refused)|Operation timed out|(SSL|TLS) connect(ion)? error|gnutls_handshake|Temporary failure in name resolution'

# The combined output of each run is kept in a temporary file, removed when the script ends.
log=$(mktemp)
trap 'rm -f "${log}"' EXIT

for ((i = 1; i <= attempts; i++)); do
    # Run the command, show its output live and keep a copy; PIPESTATUS[0] is the exit
    # status of the command itself, not of tee.
    "$@" 2>&1 | tee "${log}"
    rc=${PIPESTATUS[0]}
    [[ "${rc}" -ne 0 ]] || exit 0

    # A failure without a network error is final.
    if ! grep -qE "${pattern}" "${log}"; then
        echo "retry.sh: attempt ${i}/${attempts} failed with exit ${rc} and no network error in the output: not retrying" >&2
        exit "${rc}"
    fi

    # Name the host(s) from the error lines (scheme://host[:port]) for the message.
    hosts=$(grep -E "${pattern}" "${log}" | grep -oE 'https?://[A-Za-z0-9._-]+(:[0-9]+)?' | sort -u | tr '\n' ' ')
    echo "retry.sh: attempt ${i}/${attempts} failed with a network error (exit ${rc}); host(s): ${hosts:-unknown}" >&2

    # Wait before the next attempt, doubling the pause each time (none after the last one).
    if ((i < attempts)); then
        echo "retry.sh: retrying in ${sleep_s} s" >&2
        sleep "${sleep_s}"
        sleep_s=$((sleep_s * 2))
    fi
done

echo "retry.sh: still failing with a network error after ${attempts} attempts (last exit ${rc})" >&2
exit "${rc}"
