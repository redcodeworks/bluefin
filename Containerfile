# Throwaway test: does a derived Dakota image honour /usr/lib/bootc/kargs.d on the composefs backend?
# COPY only, no RUN: Dakota has no package manager and may have no shell in the image.
FROM ghcr.io/projectbluefin/dakota:latest
COPY kargs.d/99-nox-test.toml /usr/lib/bootc/kargs.d/99-nox-test.toml
