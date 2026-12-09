#!/usr/bin/env bash
# Build the gamemode DAEMON side from the pinned source (already checked out by lib/fetch-source.sh) and stage the image content:
#
#   build.sh <upstream.env> <source dir> <out dir>
#
# meson installs into a DESTDIR tree inside the source dir; an explicit allow-list then selects the daemon side into <out>/root (mode kept), and stage.sh adds the
# binaries' own copy, LICENSES, SOURCE and BUILDINFO. Client side (libgamemode*, gamemode_client.h, pkg-config files, gamemoderun, gamemodelist, man pages, the
# pam limits file, examples) is NOT shipped: games and the client libraries live in the distrobox.
# Upstream 1.8.2 installs four privileged helpers (cpugovctl, gpuclockctl, cpucorectl, procsysctl) into libexecdir, not six; gamemoded runs them through pkexec.
# inih (the daemon's ini parser) is built STATICALLY from upstream's hash-pinned wrap (subprojects/inih.wrap), so the daemon needs no libinih at runtime.
# The example gamemode.ini is installed upstream only with -Dwith-examples=true, so it is copied from the source tree (example/gamemode.ini).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
envfile="${1:?upstream.env}"
srcdir="${2:?source dir}"
out="${3:?out dir}"
stage="${STAGE_SH:-${here}/../lib/stage.sh}"

dest="${srcdir}/_dest"
cd "${srcdir}"
meson setup _build \
    --prefix=/usr --libdir=lib/x86_64-linux-gnu --buildtype=release \
    -Dwith-examples=false -Dwith-util=true -Dwith-sd-bus-provider=systemd \
    -Dwith-pam-renicing=false -Dwith-systemd-user-unit=true -Dwith-systemd-group=true \
    -Dwith-systemd-user-unit-dir=/usr/lib/systemd/user -Dwith-systemd-group-dir=/usr/lib/sysusers.d \
    -Dwith-dbus-service-dir=/usr/share/dbus-1/services -Dwith-privileged-group=gamemode \
    --force-fallback-for=inih -Dinih:default_library=static
meson compile -C _build
DESTDIR="${dest}" meson install -C _build --no-rebuild

# the allow-list (paths below the install tree); anything missing fails the build
binaries=(
    usr/bin/gamemoded
    usr/libexec/cpugovctl
    usr/libexec/gpuclockctl
    usr/libexec/cpucorectl
    usr/libexec/procsysctl
)
data=(
    usr/lib/systemd/user/gamemoded.service
    usr/lib/sysusers.d/gamemode.conf
    usr/share/dbus-1/services/com.feralinteractive.GameMode.service
    usr/share/polkit-1/actions/com.feralinteractive.GameMode.policy
    usr/share/polkit-1/rules.d/gamemode.rules
)
for f in "${binaries[@]}" "${data[@]}"; do
    [[ -f "${dest}/${f}" ]] || { echo "build.sh: expected install file missing: ${f}" >&2; echo "installed:" >&2; (cd "${dest}" && find . -type f | sort) >&2; exit 1; }
done
[[ -s example/gamemode.ini ]] || { echo "build.sh: example/gamemode.ini missing" >&2; exit 1; }

mkdir -p "${out}"
for f in "${data[@]}"; do install -D -m 0644 "${dest}/${f}" "${out}/root/${f}"; done
install -D -m 0644 example/gamemode.ini "${out}/root/usr/share/gamemode/gamemode.ini"
bin_args=()
for f in "${binaries[@]}"; do bin_args+=(--bin "_dest/${f}:root/${f}"); done
"${stage}" --out "${out}" --env "${envfile}" --src "${srcdir}" "${bin_args[@]}" \
    --license LICENSE.txt:gamemode-LICENSE.txt \
    --license subprojects/inih-r54/LICENSE.txt:gamemode-inih-LICENSE.txt \
    --info 'built: meson release, daemon side only (usr/bin/gamemoded, usr/libexec helpers, systemd user unit, D-Bus service, polkit policy and rules, sysusers.d, example gamemode.ini); inih r54 linked statically from the upstream wrap'

# FILES: manifest of everything under root/, one path per line, all under usr/
(cd "${out}/root" && find . -type f | sed 's#^\./##' | LC_ALL=C sort) > "${out}/FILES"
if grep -qv '^usr/' "${out}/FILES"; then echo "build.sh: a file outside usr/ in the tree:" >&2; grep -v '^usr/' "${out}/FILES" >&2; exit 1; fi
expected=$(printf '%s\n' "${binaries[@]}" "${data[@]}" usr/share/gamemode/gamemode.ini | LC_ALL=C sort)
[[ "$(cat "${out}/FILES")" == "${expected}" ]] || { echo "build.sh: the tree differs from the allow-list:" >&2; cat "${out}/FILES" >&2; exit 1; }
echo "FILES:"; cat "${out}/FILES"
