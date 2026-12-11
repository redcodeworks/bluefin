#!/usr/bin/env bash
# Run in the `scx` stage of the Containerfile after install-scx.sh: installs libextest.so from
# the signed dakota-bins image (bind-mounted at /binaries) into the tree DESTDIR. Only
# installed: nothing is preloaded or enabled, users point LD_PRELOAD at it themselves.
#
#   /binaries/extest/lib64/libextest.so
#       ->  /usr/lib/extest/lib64/libextest.so
#   /binaries/extest/lib/x86_64-linux-gnu/libextest.so
#       ->  /usr/lib/extest/lib/x86_64-linux-gnu/libextest.so
#           (Dakota's loader $LIB; the same file)
#   /binaries/extest/{LICENSES,SOURCE,BUILDINFO}
#       ->  /usr/share/licenses/dakota-layers-extest/
#           (the MIT text must ship with the library)
#
# Mode 0755, like shared libraries elsewhere on the system.
set -euo pipefail

# Log group (folded in the GitHub Actions build log); the trap closes it however the script
# ends and reports a failure as an "::error::" line.
echo "::group::install-extest.sh"
trap 'rc=$?; echo "::endgroup::"; if (( rc != 0 )); then echo "::error::install-extest.sh failed (exit ${rc})"; fi' EXIT

# BINARIES_ROOT: where the dakota-bins image is mounted; DESTDIR: the output tree (required).
root=${BINARIES_ROOT:-/binaries}
dest=${DESTDIR:?DESTDIR is required}

# err MESSAGE...: print an error to stderr and stop the script.
err() {
	echo "ERROR: $*" >&2
	exit 1
}

# The bins image must list extest as one of its components.
grep -qxF extest "${root}/COMPONENTS" 2>/dev/null || err "${root}/COMPONENTS does not list extest"
ext=${root}/extest

# Install both copies of the library (they must be non-empty).
for f in lib64/libextest.so lib/x86_64-linux-gnu/libextest.so; do
	test -s "${ext}/${f}" || err "${ext}/${f} is missing or empty"
	install -Dm0755 "${ext}/${f}" "${dest}/usr/lib/extest/${f}"
done
cmp "${dest}/usr/lib/extest/lib64/libextest.so" "${dest}/usr/lib/extest/lib/x86_64-linux-gnu/libextest.so" || err "the two libextest.so files differ"

# Licenses, SOURCE and BUILDINFO go to /usr/share/licenses/dakota-layers-extest.
lic=${dest}/usr/share/licenses/dakota-layers-extest
install -d "${lic}"
cp -a "${ext}/LICENSES/." "${lic}/"
install -m0644 "${ext}/SOURCE" "${ext}/BUILDINFO" "${lic}/"
grep -rqF 'MIT License' "${lic}" || err "no MIT text shipped with extest"

echo "Installed libextest.so (lib64 and lib/x86_64-linux-gnu)"
