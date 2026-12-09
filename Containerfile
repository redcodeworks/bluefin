# Derived Bluefin Dakota image: only adds files (no packages: Dakota has no rpm/dnf and may have no shell).
ARG BASE=ghcr.io/projectbluefin/dakota:stable

# The sched_ext schedulers and libextest.so come from ghcr.io/redcodeworks/dakota-bins, a files-only image built in this repo (bins/) and signed with its OWN key
# (bins/dakota-bins.pub). Pinned by DIGEST; the tag only tells humans which build it is. CI verifies the pinned digest with cosign on every run, so a hand-edited digest
# cannot ship unverified. Bump: a bins/ change merges to testing, bins.yml pushes and signs a new :testing, a follow-up PR sets the new tag and digest.
ARG BINS_TAG=20261209-6ed4a38
ARG BINS_DIGEST=sha256:65c833fed62ad5062d531be48b8ed777060feae8dbfb9f480df66bcd785f2e90
ARG BINS_IMAGE=ghcr.io/redcodeworks/dakota-bins:${BINS_TAG}@${BINS_DIGEST}

FROM ${BASE} AS base
FROM ${BINS_IMAGE} AS binaries

# Stage that builds the container signature policy with Dakota's own policy.json as input, so no shell is needed in Dakota
FROM docker.io/library/python:3-alpine AS policy
COPY --from=base /etc/containers/policy.json /in/policy.json
COPY scripts/add-policy-rule.py /add-policy-rule.py
COPY cosign.pub /cosign.pub
RUN mkdir /out && python3 /add-policy-rule.py /in/policy.json /out/policy.json \
    /etc/pki/containers/redcodeworks-dakota-layers.pub ghcr.io/redcodeworks/dakota-layers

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
COPY system_files/ /
COPY --from=scx /out/ /
COPY --from=patch /out/ /
COPY cosign.pub /etc/pki/containers/redcodeworks-dakota-layers.pub
COPY --from=policy /out/policy.json /etc/containers/policy.json
LABEL org.opencontainers.image.source="https://github.com/redcodeworks/dakota-layers" \
      org.opencontainers.image.description="Kevin's local layer on Bluefin Dakota" \
      io.redcodeworks.dakota-layers.revision="${GIT_SHA}"
