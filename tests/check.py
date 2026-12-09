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

# the base image
m = re.search(r"^ARG BASE=(\S+)$", (root / "Containerfile").read_text(), re.M)
if not m or m.group(1) != "ghcr.io/projectbluefin/dakota:stable":
    fail(f"Containerfile base is not ghcr.io/projectbluefin/dakota:stable: {m and m.group(1)}")
else:
    print("ok base:", m.group(1))

sys.exit(1 if errors else 0)
