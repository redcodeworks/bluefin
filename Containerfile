# Derived Bluefin Dakota image: only adds files (no packages: Dakota has no rpm/dnf and may have no shell).
ARG BASE=ghcr.io/projectbluefin/dakota:stable

# The sched_ext schedulers come from ghcr.io/redcodeworks/octarine-bins, a files-only image built and signed with its OWN key
# (keys/octarine-bins.pub) by the octarine-bins repository. Pinned by DIGEST; the tag only tells humans which build it is. CI verifies
# the pinned digest with cosign on every run, so a hand-edited digest cannot ship unverified. Same pin as octarine-os.
ARG BINS_TAG=20261118-1516ef7
ARG BINS_DIGEST=sha256:2013643ae88f20d86c4599f955f4f978025519124e6217e14acc367bff032994
ARG BINS_IMAGE=ghcr.io/redcodeworks/octarine-bins:${BINS_TAG}@${BINS_DIGEST}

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
COPY scripts/install-scx.sh scripts/gen-schedulers.sh /scripts/
RUN --mount=type=bind,from=binaries,target=/binaries \
    DESTDIR=/out /scripts/install-scx.sh && DESTDIR=/out /scripts/gen-schedulers.sh

FROM base
ARG GIT_SHA=unknown
COPY kargs.d/ /usr/lib/bootc/kargs.d/
COPY sysctl.d/ /usr/lib/sysctl.d/
COPY limits.d/ /etc/security/limits.d/
COPY --from=scx /out/ /
COPY cosign.pub /etc/pki/containers/redcodeworks-dakota-layers.pub
COPY registries.d/redcodeworks-dakota-layers.yaml /etc/containers/registries.d/redcodeworks-dakota-layers.yaml
COPY --from=policy /out/policy.json /etc/containers/policy.json
LABEL org.opencontainers.image.source="https://github.com/redcodeworks/dakota-layers" \
      org.opencontainers.image.description="Kevin's local layer on Bluefin Dakota" \
      io.redcodeworks.dakota-layers.revision="${GIT_SHA}"
