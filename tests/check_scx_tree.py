"""Checks of the sched_ext files, run as `python3 -I tests/check_scx_tree.py <tree>`.

<tree> is a directory laid out like the image root: the output of the `scx` stage of the Containerfile (pull request lane), or the
same paths copied out of the built image with `podman create` + `podman cp` (build lane). Exit status 1 on any failure.
"""
import os
import pathlib
import re
import subprocess
import sys

# The glibc of the Dakota base this was written against (Dakota 20261207 ships 2.44). A binary needing a newer GLIBC_ symbol
# version would not start on it. Raise it only after checking the new base; this is the one place the number lives.
DAKOTA_GLIBC_MAX = (2, 44)

tree = pathlib.Path(sys.argv[1])
errors = []


def fail(msg):
    errors.append(msg)
    print("FAIL:", msg)


def need(rel):
    p = tree / rel.lstrip("/")
    if not p.is_file():
        fail(f"missing in the image: /{rel.lstrip('/')}")
    return p


libexec = tree / "usr/libexec/dakota-layers"
scripts = sorted(p for p in libexec.glob("*") if p.is_file())
if not scripts:
    fail("no files in /usr/libexec/dakota-layers")
for expected in ("scx-lib.sh", "scx-preflight", "scx-wait-idle", "scx-run", "scx-verify"):
    p = need(f"usr/libexec/dakota-layers/{expected}")
    if p.is_file():
        if not os.access(p, os.X_OK):
            fail(f"{p.name} is not executable")
        r = subprocess.run(["bash", "-n", str(p)], capture_output=True, text=True)
        if r.returncode:
            fail(f"bash -n {p.name}: {r.stderr.strip()}")
        else:
            print("ok bash -n:", p.name)

# the registry names the schedulers; each has a binary, a conf and drop-ins
tsv = need("usr/share/dakota-layers/schedulers.tsv")
names = []
if tsv.is_file():
    for line in tsv.read_text().splitlines():
        f = line.split("\t")
        if len(f) != 4 or not re.fullmatch(r"scx_[a-z0-9][a-z0-9_]*", f[0]):
            fail(f"schedulers.tsv: bad line {line!r}")
        else:
            names.append(f[0])
if not names:
    fail("no scheduler in schedulers.tsv")
instances = [n[4:] for n in names]
for inst in instances:
    need(f"usr/share/dakota-layers/schedulers.d/{inst}.conf")
    need(f"usr/lib/systemd/system/scx@{inst}.service.d/10-conflicts.conf")

# the unit parses (sections, key=value lines) and every file it runs exists
unit = need("usr/lib/systemd/system/scx@.service")
if unit.is_file():
    section = None
    keys = {}
    for n, line in enumerate(unit.read_text().splitlines(), 1):
        s = line.strip()
        if not s or s[0] in "#;":
            continue
        if re.fullmatch(r"\[[A-Za-z]+\]", s):
            section = s[1:-1]
        elif section and re.fullmatch(r"[A-Za-z0-9]+=.*", s):
            keys.setdefault((section, s.split("=", 1)[0]), []).append(s.split("=", 1)[1])
        else:
            fail(f"scx@.service:{n}: cannot parse {s!r}")
    for key in ("ExecCondition", "ExecStartPre", "ExecStart", "ExecStartPost"):
        vals = keys.get(("Service", key))
        if not vals:
            fail(f"scx@.service has no {key}=")
            continue
        for v in vals:
            path = v.lstrip("-@:+!").split()[0]
            if not (tree / path.lstrip("/")).is_file():
                fail(f"scx@.service {key}= runs {path}, which is not in the image")
            elif not path.startswith("/usr/libexec/dakota-layers/"):
                fail(f"scx@.service {key}= runs {path}, expected /usr/libexec/dakota-layers/")
    if not errors:
        print("ok unit: scx@.service parses and its Exec files exist")

preset = need("usr/lib/systemd/system-preset/00-dakota-layers-scx.preset")
if preset.is_file():
    lines = [l.strip() for l in preset.read_text().splitlines() if l.strip() and not l.startswith("#")]
    if lines != ["disable scx@*.service"]:
        fail(f"preset must be exactly `disable scx@*.service`, got {lines}")
    else:
        print("ok preset: disable scx@*.service")

rule = need("usr/share/polkit-1/rules.d/50-dakota-layers-scx.rules")
if rule.is_file():
    text = rule.read_text()
    if "@INSTANCES@" in text:
        fail("the polkit rule still has @INSTANCES@")
    m = re.search(r"/\^scx@\((.*?)\)\\\.service\$/", text)
    if not m:
        fail("the polkit rule has no scx@(...) unit match")
    elif sorted(m.group(1).split("|")) != sorted(instances):
        fail(f"polkit instances {m.group(1)} differ from the registry {instances}")
    else:
        print("ok polkit rule: instances", instances)

# glibc symbol versions of every scheduler binary stay at or below Dakota's
for n in names:
    b = need(f"usr/bin/{n}")
    if not b.is_file():
        continue
    if not os.access(b, os.X_OK):
        fail(f"{n} is not executable")
    r = subprocess.run(["objdump", "-T", str(b)], capture_output=True, text=True)
    if r.returncode:
        fail(f"objdump -T {n}: {r.stderr.strip()}")
        continue
    vers = {tuple(int(x) for x in v.split(".")) for v in re.findall(r"GLIBC_(\d+(?:\.\d+)+)", r.stdout)}
    top = max(vers, default=(0,))
    if top > DAKOTA_GLIBC_MAX:
        fail(f"{n} needs GLIBC_{'.'.join(map(str, top))}, Dakota has {'.'.join(map(str, DAKOTA_GLIBC_MAX))}")
    else:
        print(f"ok glibc: {n} needs at most GLIBC_{'.'.join(map(str, top))}")

sys.exit(1 if errors else 0)
