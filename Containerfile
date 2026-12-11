# Derived Bluefin Dakota image: only adds files (no packages: Dakota has no rpm/dnf and may have no shell).
ARG BASE=ghcr.io/projectbluefin/dakota:stable

# The sched_ext schedulers and libextest.so come from ghcr.io/redcodeworks/dakota-bins, a files-only image built in this repo (bins/) and signed with its OWN key
# (bins/dakota-bins.pub). Pinned by DIGEST; the tag only tells humans which build it is. CI verifies the pinned digest with cosign on every run, so a hand-edited digest
# cannot ship unverified. Bump: a bins/ change merges to testing, bins.yml pushes and signs a new :testing, a follow-up PR sets the new tag and digest.
ARG BINS_TAG=20261210-557e162
ARG BINS_DIGEST=sha256:92d891b7dbc77ace25c2d8908439fa2b955ec5767a5725a3904c1738cd803ad7
ARG BINS_IMAGE=ghcr.io/redcodeworks/dakota-bins:${BINS_TAG}@${BINS_DIGEST}

FROM ${BASE} AS base
FROM ${BINS_IMAGE} AS binaries

# Stage that builds the container signature policy with Dakota's own policy.json as input, so no shell is needed in Dakota
FROM docker.io/library/python:3-alpine AS policy
COPY --from=base /etc/containers/policy.json /in/policy.json
COPY scripts/add-policy-rule.py /add-policy-rule.py
COPY cosign.pub /cosign.pub
RUN mkdir /out && python3 /add-policy-rule.py /in/policy.json /out/policy.json \
    /etc/pki/containers/redcodeworks-bluefin.pub ghcr.io/redcodeworks/bluefin

# Stage with a shell (Dakota has none to rely on): installs the schedulers and this repo's scx files into /out and generates the
# registry, the unit drop-ins and the polkit rule. Only the files travel to the Dakota stage. Nothing is enabled or started.
FROM docker.io/library/debian:stable-slim AS scx
COPY scx/ /src/scx/
COPY scripts/install-scx.sh scripts/install-extest.sh scripts/gen-schedulers.sh /scripts/
RUN --mount=type=bind,from=binaries,target=/binaries \
    DESTDIR=/out /scripts/install-scx.sh && DESTDIR=/out /scripts/install-extest.sh && DESTDIR=/out /scripts/gen-schedulers.sh

# Stage that patches copies of Dakota's own /etc files with a script (Dakota has no shell to rely on): the DefaultZone line of firewalld.conf and the YubiKey (pam_u2f) lines of /etc/pam.d/sudo and of polkit-1 (Dakota ships polkit-1 only as the vendor file /usr/lib/pam.d/polkit-1; the patched copy goes to /etc/pam.d/polkit-1, which PAM prefers)
# The input comes from the base image at build time, so a changed upstream file is patched, not overwritten. The script fails the build when its anchor is missing.
FROM docker.io/library/python:3-alpine AS patch
COPY --from=base /etc/firewalld/firewalld.conf /in/firewalld.conf
COPY --from=base /etc/pam.d/sudo /in/pam-sudo
COPY --from=base /usr/lib/pam.d/polkit-1 /in/pam-polkit-1
COPY scripts/patch-etc.py /patch-etc.py
RUN mkdir -p /out/etc/firewalld /out/etc/pam.d \
    && python3 /patch-etc.py firewalld-zone /in/firewalld.conf /out/etc/firewalld/firewalld.conf lax \
    && python3 /patch-etc.py pam-u2f /in/pam-sudo /out/etc/pam.d/sudo sudo \
    && python3 /patch-etc.py pam-u2f /in/pam-polkit-1 /out/etc/pam.d/polkit-1 polkit-1

FROM base
ARG GIT_SHA=unknown
# digest of the base the build resolved (set by CI); the scheduled run compares it with Dakota's current stable to skip needless rebuilds
ARG BASE_DIGEST=unknown
# the base tag we built on and the base's own version and source commit (read from the base by the CI check job, so a Dakota bug report can quote them); the pinned bins digest is the global ARG above
ARG BASE_REF=unknown
ARG BASE_VERSION=unknown
ARG BASE_REVISION=unknown
ARG BINS_DIGEST
# UTC build time of THIS image (set by CI)
ARG BUILD_CREATED=unknown
COPY system_files/ /
COPY --from=scx /out/ /
# the gamemode daemon side (usr/bin/gamemoded, helpers, user unit, D-Bus service, polkit, sysusers.d, example ini) from the signed dakota-bins image, plus license and record
COPY --from=binaries /gamemode/root/ /
COPY --from=binaries /gamemode/LICENSES/ /usr/share/licenses/bluefin-gamemode/
COPY --from=binaries /gamemode/SOURCE /gamemode/BUILDINFO /usr/share/licenses/bluefin-gamemode/
# libfuse 2.9.9 shared libraries only (libfuse.so.2, libulockmgr.so.1) for type 2 AppImages; no fusermount, mount.fuse or setuid helper: Dakota's fusermount3 stays the mount helper
COPY --from=binaries /fuse2/root/ /
COPY --from=binaries /fuse2/LICENSES/ /usr/share/licenses/bluefin-fuse2/
COPY --from=binaries /fuse2/SOURCE /fuse2/BUILDINFO /usr/share/licenses/bluefin-fuse2/
# Performance Co-Pilot 7.2.3 (pmcd, pmlogger, the CLI tools, plain-C PMDAs) built against Dakota's own runtime: real files under /usr and /etc only, the tmpfiles.d and sysusers.d files that
# recreate /var/lib/pcp and /var/log/pcp and the pcp user at boot, and the systemd units. Nothing below /var is copied (a bootc image does not apply /var to an existing system).
COPY --from=binaries /pcp/root/ /
COPY --from=binaries /pcp/LICENSES/ /usr/share/licenses/bluefin-pcp/
COPY --from=binaries /pcp/SOURCE /pcp/BUILDINFO /usr/share/licenses/bluefin-pcp/
COPY --from=patch /out/ /
COPY cosign.pub /etc/pki/containers/redcodeworks-bluefin.pub
COPY --from=policy /out/policy.json /etc/containers/policy.json
LABEL org.opencontainers.image.source="https://github.com/redcodeworks/bluefin" \
      org.opencontainers.image.description="Kevin's local layer on Bluefin Dakota" \
      io.redcodeworks.bluefin.revision="${GIT_SHA}" \
      org.opencontainers.image.created="${BUILD_CREATED}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      io.redcodeworks.bluefin.base-digest="${BASE_DIGEST}" \
      io.redcodeworks.bluefin.base-ref="${BASE_REF}" \
      io.redcodeworks.bluefin.base-version="${BASE_VERSION}" \
      io.redcodeworks.bluefin.base-revision="${BASE_REVISION}" \
      io.redcodeworks.bluefin.bins-digest="${BINS_DIGEST}"
