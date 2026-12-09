# Derived Bluefin Dakota image: only adds files (no packages: Dakota has no rpm/dnf and may have no shell).
ARG BASE=ghcr.io/projectbluefin/dakota:stable

FROM ${BASE} AS base

# Stage that builds the container signature policy with Dakota's own policy.json as input, so no shell is needed in Dakota
FROM docker.io/library/python:3-alpine AS policy
COPY --from=base /etc/containers/policy.json /in/policy.json
COPY scripts/add-policy-rule.py /add-policy-rule.py
COPY cosign.pub /cosign.pub
RUN mkdir /out && python3 /add-policy-rule.py /in/policy.json /out/policy.json \
    /etc/pki/containers/redcodeworks-dakota-layers.pub ghcr.io/redcodeworks/dakota-layers

FROM base
ARG GIT_SHA=unknown
COPY kargs.d/ /usr/lib/bootc/kargs.d/
COPY sysctl.d/ /usr/lib/sysctl.d/
COPY limits.d/ /etc/security/limits.d/
COPY cosign.pub /etc/pki/containers/redcodeworks-dakota-layers.pub
COPY registries.d/redcodeworks-dakota-layers.yaml /etc/containers/registries.d/redcodeworks-dakota-layers.yaml
COPY --from=policy /out/policy.json /etc/containers/policy.json
LABEL org.opencontainers.image.source="https://github.com/redcodeworks/dakota-layers" \
      org.opencontainers.image.description="Kevin's local layer on Bluefin Dakota" \
      io.redcodeworks.dakota-layers.revision="${GIT_SHA}"
