#!/usr/bin/env python3
"""Patch a copy of one of Dakota's own /etc files (the image has no shell, so this runs in the `patch` build stage).

  patch-etc.py firewalld-zone IN OUT ZONE   replace the DefaultZone= line of firewalld.conf
  patch-etc.py pam-u2f IN OUT KIND          add the YubiKey lines to a PAM service file (KIND: sudo or polkit-1)

Both are idempotent and exit non-zero (the build fails) when the expected line is missing: a silent no-op would ship a
machine without the change, and a wrong guess could break sudo.
"""
import re
import sys

U2F = "auth       sufficient   pam_u2f.so cue nouserok origin=pam://sudo appid=pam://sudo"
ADDITIONS = {
    "sudo": (
        ["# Local change: YubiKey touch for sudo (same stack as octarine-os).",
         "# Skipped without a tty and for remote logins; users without a registered key fall through to the password."],
        ['auth       [success=2 default=ignore]  pam_exec.so quiet /bin/sh -c [test -z "$PAM_TTY"]',
         'auth       [success=1 default=ignore]  pam_exec.so quiet /bin/sh -c [who | grep -F "$(echo "$PAM_TTY" | sed "s,/dev/,,")" | grep -q "("]',
         U2F],
    ),
    "polkit-1": (
        ["# Local change: YubiKey touch for polkit prompts (same stack as octarine-os)."],
        [U2F],
    ),
}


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


def pam_u2f(text, kind):
    if kind not in ADDITIONS:
        die(f"unknown kind {kind!r}")
    if "pam_u2f.so" in text:
        return text
    comments, auth = ADDITIONS[kind]
    lines = text.split("\n")
    anchor = next((i for i, l in enumerate(lines) if re.match(r"auth\s+include\s+system-auth\b", l)), None)
    if anchor is None:
        die("no `auth include system-auth` line: refusing to guess where the key prompt goes")
    if kind == "sudo" and not any("pam_rootok.so" in l for l in lines[:anchor]):
        die("sudo: no pam_rootok.so line before the anchor: unexpected file layout")
    lines[anchor:anchor] = auth
    top = 0
    while top < len(lines) and lines[top].startswith("#"):
        top += 1
    lines[top:top] = comments
    return "\n".join(lines)


def main(argv):
    if len(argv) != 5:
        die(__doc__)
    mode, src, dst, arg = argv[1:]
    text = open(src, encoding="utf-8").read()
    if mode == "firewalld-zone":
        out = firewalld_zone(text, arg)
    elif mode == "pam-u2f":
        out = pam_u2f(text, arg)
    else:
        die(f"unknown mode {mode!r}")
    with open(dst, "w", encoding="utf-8") as f:
        f.write(out)


if __name__ == "__main__":
    main(sys.argv)
