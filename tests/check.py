"""Fast checks for the pull request lane (no image build): run as `python3 -I tests/check.py` from the repo root."""
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import tomllib

import yaml

root = pathlib.Path(__file__).resolve().parent.parent
errors = []


def fail(msg):
    errors.append(msg)
    print("FAIL:", msg)


# workflow YAML parses
for f in sorted((root / ".github/workflows").glob("*.y*ml")):
    try:
        yaml.safe_load(f.read_text())
        print("ok yaml:", f.name)
    except yaml.YAMLError as e:
        fail(f"{f.name}: {e}")

# the sign job must not inherit the implicit success() over its transitive needs (`promote` is skipped on every testing push)
_jobs = yaml.safe_load((root / ".github/workflows/build.yml").read_text())["jobs"]
_cond = str(_jobs["sign"].get("if", ""))
if "!cancelled()" not in _cond or "needs.build.result" not in _cond:
    fail(f"build.yml: the sign job's `if` must contain !cancelled() and needs.build.result, got {_cond!r}")
else:
    print("ok sign condition:", _cond)

# scripts compile
for f in sorted((root / "scripts").glob("*.py")) + sorted((root / "tests").glob("*.py")):
    try:
        compile(f.read_text(), str(f), "exec")
        print("ok compile:", f.name)
    except SyntaxError as e:
        fail(str(e))

# add-policy-rule.py adds a sigstoreSigned rule before the catch-all
repo = "ghcr.io/redcodeworks/dakota-layers"
with tempfile.TemporaryDirectory() as tmp:
    out = pathlib.Path(tmp) / "policy.json"
    subprocess.run([sys.executable, "-I", str(root / "scripts/add-policy-rule.py"),
                    str(root / "tests/fixtures/policy.json"), str(out), "/etc/pki/containers/test.pub", repo], check=True)
    scopes = json.loads(out.read_text())["transports"]["docker"]
    keys = list(scopes)
    rule = scopes.get(repo, [{}])[0]
    if rule.get("type") != "sigstoreSigned" or rule.get("keyPath") != "/etc/pki/containers/test.pub":
        fail(f"no sigstoreSigned rule for {repo}: {rule}")
    elif keys.index(repo) > keys.index(""):
        fail(f"rule is not before the catch-all: {keys}")
    elif "ghcr.io/example/other" not in scopes:
        fail("the rest of the policy changed")
    else:
        print("ok policy rule:", rule)

# kargs.d drop-ins: real bootc format, `kargs = [..]`
files = sorted((root / "kargs.d").glob("*.toml"))
if not files:
    fail("no kargs.d/*.toml")
for f in files:
    try:
        d = tomllib.loads(f.read_text())
    except tomllib.TOMLDecodeError as e:
        fail(f"{f.name}: {e}")
        continue
    k = d.get("kargs")
    if not isinstance(k, list) or not k or not all(isinstance(x, str) for x in k) or set(d) - {"kargs", "match-architectures"}:
        fail(f"{f.name}: expected top-level `kargs = [\"a=b\"]` (not `[kargs] append`), got {d}")
    elif any(re.search(r"\s", x) for x in k):
        fail(f"{f.name}: a karg contains whitespace: {k}")
    else:
        print("ok kargs:", f.name, k)

# sysctl.d drop-ins: `key = value` lines (comments and blanks allowed), no key twice within a file
files = sorted((root / "sysctl.d").glob("*.conf"))
if not files:
    fail("no sysctl.d/*.conf")
seen = {}
for f in files:
    keys = []
    for n, line in enumerate(f.read_text().splitlines(), 1):
        line = line.strip()
        if not line or line[0] in "#;":
            continue
        m = re.fullmatch(r"([a-z0-9_]+(?:\.[a-z0-9_-]+)+)\s*=\s*(\S.*)", line)
        if not m:
            fail(f"{f.name}:{n}: not `key = value`: {line!r}")
            continue
        keys.append(m.group(1))
        if m.group(1) in seen and seen[m.group(1)] != f.name:
            fail(f"{f.name}:{n}: key {m.group(1)} also set in {seen[m.group(1)]}")
        seen[m.group(1)] = f.name
    dup = sorted({k for k in keys if keys.count(k) > 1})
    if dup:
        fail(f"{f.name}: keys listed twice: {dup}")
    elif keys:
        print("ok sysctl:", f.name, len(keys), "keys")

# limits.d drop-ins: `<domain> <type> <item> <value>` lines
for f in sorted((root / "limits.d").glob("*.conf")):
    for n, line in enumerate(f.read_text().splitlines(), 1):
        line = line.strip()
        if line and not line.startswith("#") and not re.fullmatch(r"\S+\s+(soft|hard|-)\s+\w+\s+\S+", line):
            fail(f"{f.name}:{n}: not a limits.conf line: {line!r}")
    print("ok limits:", f.name)

# the octarine-bins pin: tag for humans, digest binds; the public key is committed
cf = (root / "Containerfile").read_text()
tag = re.search(r"^ARG BINS_TAG=(\S+)$", cf, re.M)
dig = re.search(r"^ARG BINS_DIGEST=(\S+)$", cf, re.M)
img = re.search(r"^ARG BINS_IMAGE=(\S+)$", cf, re.M)
if not (tag and dig and re.fullmatch(r"sha256:[0-9a-f]{64}", dig.group(1))):
    fail("Containerfile: BINS_TAG or BINS_DIGEST missing or malformed")
elif not img or img.group(1) != "ghcr.io/redcodeworks/octarine-bins:${BINS_TAG}@${BINS_DIGEST}":
    fail(f"Containerfile: BINS_IMAGE must be tag@digest of ghcr.io/redcodeworks/octarine-bins, got {img and img.group(1)}")
else:
    print("ok bins pin:", tag.group(1), dig.group(1)[:19])
if "BEGIN PUBLIC KEY" not in (root / "keys/octarine-bins.pub").read_text():
    fail("keys/octarine-bins.pub is not a public key")
for f in sorted((root / "scripts").glob("*.sh")) + sorted((root / "scx/libexec").glob("*")):
    r = subprocess.run(["bash", "-n", str(f)], capture_output=True, text=True)
    if r.returncode:
        fail(f"bash -n {f.name}: {r.stderr.strip()}")
    else:
        print("ok bash -n:", f.name)

# the base image
m = re.search(r"^ARG BASE=(\S+)$", (root / "Containerfile").read_text(), re.M)
if not m or m.group(1) != "ghcr.io/projectbluefin/dakota:stable":
    fail(f"Containerfile base is not ghcr.io/projectbluefin/dakota:stable: {m and m.group(1)}")
else:
    print("ok base:", m.group(1))

sys.exit(1 if errors else 0)
