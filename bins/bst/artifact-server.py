#!/usr/bin/env python3
"""A local BuildStream artifact server (CAS + remote asset, push enabled) for the CI artifact cache of our OWN elements.

    artifact-server.py <storage dir> <host:port>

The bst2 image ships BuildStream's server code (buildstream._cas.casserver.create_server) but no `bst-artifact-server` command, so this is the few lines the command would be. It runs
inside the same container as `bst build` (bins/bst/local-build.sh starts it when BST_ARTIFACT_STORE is set) and listens on localhost only, without TLS: nothing but the build talks to it.
bins/bst/local-build.sh pushes only OUR five elements to it with `bst artifact push --deps none` (`bst build` would push every artifact it PULLED too: 115 toolchain artifacts, 8 GB, measured), so the storage directory stays at about 112 MB.
"""
import sys
import time

from buildstream._cas.casserver import create_server

repo, addr = sys.argv[1], sys.argv[2]
with create_server(repo, enable_push=True, quota=None, index_only=False) as server:
    if not server.add_insecure_port(addr):
        sys.exit(f"artifact-server.py: cannot bind {addr}")
    server.start()
    print(f"artifact-server.py: serving {repo} on {addr}", flush=True)
    while True:
        time.sleep(3600)
