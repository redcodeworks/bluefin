#!/usr/bin/env bash
# Does the PINNED dakota-bins image still run on the base the image is being built on? The
# checks the bins assemble job made once, when the bins image was built, repeated against the
# base of THIS build (Dakota's :stable moves on its own, and a soname bump such as
# libsasl2.so.2 -> .so.3 breaks a pinned binary without any signal).
#
#   check-bins-on-base.sh <base image ref> <dakota-bins image ref>
#       run from the repository root (build.yml); needs podman
#   check-bins-on-base.sh --inside <bins tree> [<check-conf-progs.sh>]
#       the worker, run INSIDE the base container (also used by tests/check.py on a scratch
#       tree)
#
# The bins image is mounted read-only at /t of a container of the base
# (`podman run --mount type=image,source=...,destination=/t,rw=false`). Checks, all inside the
# base:
#   - every ELF file of the tree (found by the ELF magic, data files and scripts are skipped:
#     ldd exits 1 on them) is ldd'ed; any `not found` fails (LD_LIBRARY_PATH holds the
#     pcp library directory, as in bins.yml, because the pcp tools find libpcp next to them)
#   - pcp (when the pinned image has it): check-conf-progs.sh on the staged pcp.conf (every
#     PCP_*_PROG path exists in the base) and `pminfo -V` with PCP_CONF
#   - pcp Python 3 bindings (when the tree has usr/lib/python3*/site-packages/pcp):
#     `import cpmapi; from pcp import pmapi` with PYTHONPATH on that directory (what
#     Cockpit's bridge does)
#   - scx: the first scx_* --version; gamemode: gamemoded --version
# Components the pinned image does not have (an older bins image) are skipped with a note.
set -uo pipefail

# ---- worker mode: runs inside the base container, against the mounted bins tree
if [[ "${1:-}" == --inside ]]; then
    tree="${2:?bins tree}"
    confprogs="${3:-}"
    bad=0

    # The pcp tools find libpcp next to them, so its directory goes on the library path.
    pcplib="${tree}/pcp/root/usr/lib/x86_64-linux-gnu"
    [[ -d "${pcplib}" ]] && export LD_LIBRARY_PATH="${pcplib}"

    # ldd every ELF file (license directories skipped). Reading the first four bytes and
    # grepping for "ELF" recognizes the magic; ldd's own failures are collected in `out`
    # (|| true) and only the text `not found` counts.
    out=""
    n=0
    while IFS= read -r f; do
        head -c4 "${f}" 2> /dev/null | grep -q ELF || continue
        n=$((n + 1))
        out+="== ${f}"$'\n'"$(ldd "${f}" 2>&1 || true)"$'\n'
    done < <(find "${tree}" -type f -not -path "${tree}/*/LICENSES/*" | LC_ALL=C sort)

    if grep -q 'not found' <<<"${out}"; then
        # Show the offending lines with three lines of context before each.
        echo "${out}" | grep -B3 'not found' || true
        echo "::error::the pinned dakota-bins has files that need shared libraries this base does not have (see 'not found' above)"
        bad=1
    else
        echo "ldd: ${n} ELF files, no 'not found'"
    fi

    # pcp: program paths of pcp.conf, pminfo, and the Python bindings.
    if [[ -f "${tree}/pcp/root/etc/pcp.conf" ]]; then
        if [[ -n "${confprogs}" && -x "${confprogs}" ]]; then
            "${confprogs}" "${tree}/pcp/root/etc/pcp.conf" || {
                echo "::error::a program named in the pinned pcp.conf is missing in this base"
                bad=1
            }
        else
            echo "::notice::no check-conf-progs.sh given: the pcp.conf programs are not checked"
        fi

        PCP_CONF="${tree}/pcp/root/etc/pcp.conf" "${tree}/pcp/root/usr/bin/pminfo" -V || {
            echo "::error::pminfo -V does not run on this base"
            bad=1
        }

        # The staged python3.N/site-packages directory (the first one, when there are several).
        pysp=$(ls -d "${tree}"/pcp/root/usr/lib/python3*/site-packages 2> /dev/null | head -n1 || true)
        if [[ -n "${pysp}" && -d "${pysp}/pcp" ]]; then
            # pmapi.py loads libpcp with ctypes.util.find_library("pcp"), which reads the ld.so cache. On the booted image ldconfig.service rebuilds that cache once per
            # boot (verified in the base: always-ldconfig.conf), here the tree is only mounted, so the lookup falls back to the staged library (the cache is not touched).
            pcpso=$(ls "${pcplib}"/libpcp.so.* 2> /dev/null | sort -V | tail -n1 || true)
            PYTHONPATH="${pysp}" PCPSO="${pcpso}" python3 -c 'import os, ctypes.util as u; f = u.find_library; u.find_library = lambda n: f(n) or (os.environ["PCPSO"] if n == "pcp" else None); import cpmapi; from pcp import pmapi' || {
                echo "::error::the pcp Python bindings do not import on this base (python3 version or libpcp)"
                bad=1
            }
        else
            echo "::notice::the pinned pcp has no Python bindings: skipped"
        fi
    else
        echo "::notice::the pinned dakota-bins has no pcp: skipped"
    fi

    # scx: run the first scheduler binary with --version.
    first=$(ls "${tree}"/scx/bin/scx_* 2> /dev/null | head -n1 || true)
    if [[ -n "${first}" ]]; then
        "${first}" --version || {
            echo "::error::${first} --version does not run on this base"
            bad=1
        }
    else
        echo "::notice::no scx scheduler in the pinned dakota-bins: skipped"
    fi

    # gamemode: run the daemon with --version.
    if [[ -x "${tree}/gamemode/root/usr/bin/gamemoded" ]]; then
        "${tree}/gamemode/root/usr/bin/gamemoded" --version || {
            echo "::error::gamemoded --version does not run on this base"
            bad=1
        }
    else
        echo "::notice::no gamemoded in the pinned dakota-bins: skipped"
    fi

    exit "${bad}"
fi

# ---- driver mode: start the worker inside a container of the base image
base="${1:?base image ref}"
bins="${2:?dakota-bins image ref}"
podman_cmd="${PODMAN:-podman}"
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# check-conf-progs.sh is optional: an empty value means "not available".
confprogs="${here}/../bins/pcp/check-conf-progs.sh"
[[ -x "${confprogs}" ]] || confprogs=""

# Make sure both images are in local storage (pull quietly when they are not).
for img in "${base}" "${bins}"; do
    ${podman_cmd} image exists "${img}" || ${podman_cmd} pull -q "${img}" > /dev/null
done

echo "checking ${bins} against ${base}"

# podman arguments: the bins image mounted read-only at /t, this script (and the conf-progs
# check) bind-mounted read-only into the container.
args=(--rm --mount "type=image,source=${bins},destination=/t,rw=false" -v "${here}/check-bins-on-base.sh:/check.sh:ro")
[[ -n "${confprogs}" ]] && args+=(-v "${confprogs}:/confprogs.sh:ro")

# "${confprogs:+/confprogs.sh}" expands to the in-container path only when confprogs is set.
if ${podman_cmd} run "${args[@]}" "${base}" bash /check.sh --inside /t "${confprogs:+/confprogs.sh}"; then
    echo "ok: the pinned dakota-bins runs on this base"
    exit 0
fi

# Failure: say what to do (the message goes to stderr, as an Actions error annotation).
cat >&2 <<MSG
::error::the pinned dakota-bins (${bins}) does not run on the base ${base}.
What to do: rebuild the bins against the new Dakota. Set \`ref:\` in bins/bst/elements/dakota.bst to the commit behind Dakota's :stable (the image label
org.opencontainers.image.revision, or the release notes of the newest stable-YYYYMMDD), let bins.yml build and sign dakota-bins on testing, then bump BINS_TAG and BINS_DIGEST in
the Containerfile in a follow-up PR. Until then the build stops here, so nothing is pushed or signed and the previous :latest stays.
MSG
exit 1
