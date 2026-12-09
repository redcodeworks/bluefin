#!/usr/bin/env python3
"""Patch a copy of one of Dakota's own /etc files (the image has no shell, so this runs in the `patch` build stage).

  patch-etc.py firewalld-zone IN OUT ZONE   replace the DefaultZone= line of firewalld.conf

It is idempotent and exits non-zero (the build fails) when the expected line is missing: a silent no-op would ship a
machine without the change.
"""
import re
import sys


def die(msg):
    sys.exit(f"patch-etc.py: {msg}")


def firewalld_zone(text, zone):
    if not re.fullmatch(r"[A-Za-z0-9_-]+", zone):
        die(f"bad zone name {zone!r}")
    lines = text.split("\n")
    hits = [i for i, l in enumerate(lines) if re.match(r"DefaultZone\s*=", l)]
    if len(hits) != 1:
        die(f"expected exactly one DefaultZone= line, found {len(hits)}")
    lines[hits[0]] = f"DefaultZone={zone}"
    return "\n".join(lines)


def main(argv):
    if len(argv) != 5:
        die(__doc__)
    mode, src, dst, arg = argv[1:]
    text = open(src, encoding="utf-8").read()
    if mode == "firewalld-zone":
        out = firewalld_zone(text, arg)
    else:
        die(f"unknown mode {mode!r}")
    with open(dst, "w", encoding="utf-8") as f:
        f.write(out)


if __name__ == "__main__":
    main(sys.argv)
