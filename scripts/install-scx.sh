#!/usr/bin/env bash
# Run in the `scx` stage of the Containerfile (a normal distro container with bash): installs
# the sched_ext schedulers from the signed files-only dakota-bins image (bind-mounted at
# /binaries, pinned by digest in the Containerfile) and this repo's own scx files (/src/scx)
# into the tree DESTDIR, which the final stage copies over Dakota. Only the `scx` component of
# the binaries image is used (its layout is the one bins/Containerfile.image builds:
# /COMPONENTS, /scx, /extest); the other components are ignored.
#
#   /binaries/scx/bin/scx_*, schedulers.tsv
#       ->  /usr/bin, /usr/share/dakota-layers/schedulers.tsv
#   /binaries/scx/{LICENSES,SOURCE,BUILDINFO}
#       ->  /usr/share/licenses/dakota-layers-scx/
#           (the GPL-2.0 text must ship with the binaries)
#   /src/scx/libexec/*                    ->  /usr/libexec/dakota-layers/
#   /src/scx/scx@.service                 ->  /usr/lib/systemd/system/
#   /src/scx/00-dakota-layers-scx.preset  ->  /usr/lib/systemd/system-preset/
#
# Nothing is enabled or started. gen-schedulers.sh runs next (registry, unit drop-ins, polkit
# rule).
set -euo pipefail

# Log group (folded in the GitHub Actions build log); the trap closes it however the script
# ends and reports a failure as an "::error::" line.
echo "::group::install-scx.sh"
trap 'rc=$?; echo "::endgroup::"; if (( rc != 0 )); then echo "::error::install-scx.sh failed (exit ${rc})"; fi' EXIT

# BINARIES_ROOT: where the dakota-bins image is mounted; SCX_SRC: this repo's scx files;
# DESTDIR: the output tree (required).
root=${BINARIES_ROOT:-/binaries}
src=${SCX_SRC:-/src/scx}
dest=${DESTDIR:?DESTDIR is required}

# err MESSAGE...: print an error to stderr and stop the script.
err() {
	echo "ERROR: $*" >&2
	exit 1
}

# The bins image must list scx as one of its components and carry the scheduler manifest.
grep -qxF scx "${root}/COMPONENTS" 2>/dev/null || err "${root}/COMPONENTS does not list scx (not an assembled dakota-bins image?)"
scx=${root}/scx
test -s "${scx}/schedulers.tsv" || err "${scx}/schedulers.tsv is missing or empty"

# manifest and files must agree both ways; awk and cut, not `read` with a tab IFS (the minimum-kernel field is empty and `read` would collapse it)
# The awk program sets bad=1 for any line that does not have four fields, has an empty name, or whose
# second field is not "bin/<name>", and exits with that status at the end.
awk -F'\t' 'NF != 4 || $1 == "" || $2 != "bin/" $1 { bad = 1 } END { exit bad }' "${scx}/schedulers.tsv" ||
	err "schedulers.tsv lines must be name, bin/name, minimum kernel, description (tab separated)"

# Every listed scheduler must exist in bin/ and is installed with mode 0755.
listed=$(cut -f1 "${scx}/schedulers.tsv")
for n in ${listed}; do
	test -f "${scx}/bin/${n}" || err "${n} is listed in schedulers.tsv but missing from bin/"
	install -Dm0755 "${scx}/bin/${n}" "${dest}/usr/bin/${n}"
done

# ... and every file in bin/ must be listed (whole-line match against the list of names).
for f in "${scx}"/bin/*; do
	grep -qxF "$(basename "${f}")" <<<"${listed}" || err "${f} is not listed in schedulers.tsv"
done
install -Dm0644 "${scx}/schedulers.tsv" "${dest}/usr/share/dakota-layers/schedulers.tsv"

# Licenses, SOURCE and BUILDINFO go to /usr/share/licenses/dakota-layers-scx.
lic=${dest}/usr/share/licenses/dakota-layers-scx
install -d "${lic}"
cp -a "${scx}/LICENSES/." "${lic}/"
install -m0644 "${scx}/SOURCE" "${scx}/BUILDINFO" "${lic}/"
grep -rqF 'GNU GENERAL PUBLIC LICENSE' "${lic}" || err "no GPL text shipped with scx"

# This repo's own files: helper scripts, the template unit and the preset.
for f in "${src}"/libexec/*; do
	install -Dm0755 "${f}" "${dest}/usr/libexec/dakota-layers/$(basename "${f}")"
done
install -Dm0644 "${src}/scx@.service" "${dest}/usr/lib/systemd/system/scx@.service"
install -Dm0644 "${src}/00-dakota-layers-scx.preset" "${dest}/usr/lib/systemd/system-preset/00-dakota-layers-scx.preset"

echo "Installed the sched_ext schedulers: $(tr '\n' ' ' <<<"${listed}")"
