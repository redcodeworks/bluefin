"""Fast checks for the pull request lane (no image build): run as `python3 -I tests/check.py` from the repo root."""
import json
import os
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

# scheduled rebuild skips when Dakota's stable is unchanged (Kevin, 2026-12-09): the check job resolves the base digest, the build uses it and labels it
_bwf = (root / ".github/workflows/build.yml").read_text()
_bc = str(_jobs["build"].get("if", ""))
_ck = _jobs.get("check", {})
_ckrun = "\n".join(str(st.get("run", "")) for st in _ck.get("steps", []))
_cf = (root / "Containerfile").read_text()
for _what, _ok in (
    ("a check job that outputs skip and base_digest", {"skip", "base_digest"} <= set(_ck.get("outputs", {}))),
    ("the skip decision only on the schedule event", '"${EVENT}" = schedule' in _ckrun),
    ("the base-digest label read from latest", "io.redcodeworks.bluefin.base-digest" in _ckrun and ":latest" in _ckrun),
    ("a missing label means build", '-z "${have}"' in _ckrun),
    ("the build job needs check and honors skip", "check" in str(_jobs["build"].get("needs")) and "needs.check.outputs.skip != 'true'" in _bc and "needs.check.result" in _bc),
    ("the build using BASE@digest and BASE_DIGEST", '--build-arg BASE="${BASE_IMAGE}@${BASE_DIGEST}"' in _bwf and '--build-arg BASE_DIGEST=' in _bwf),
    ("the Containerfile label base-digest from ARG BASE_DIGEST", "ARG BASE_DIGEST=" in _cf and 'io.redcodeworks.bluefin.base-digest="${BASE_DIGEST}"' in _cf),
    ("the sign job still requiring a non-empty digest", "needs.build.outputs.digest != ''" in str(_jobs["sign"].get("if", ""))),
    ("the promotion still comparing the revision label", 'io.redcodeworks.bluefin.revision' in str(_jobs["promote"])),
):
    if not _ok:
        fail(f"build.yml/Containerfile: skip-unchanged-base logic is missing {_what}")
print("ok skip-unchanged-base logic")

# bins/builder-only pushes to testing skip the image build, but the workflow must START on every push (the main ruleset requires `Build and push image` and `Sign image` on the testing tip)
_bt = yaml.safe_load((root / ".github/workflows/build.yml").read_text())
_bon = _bt.get("on", _bt.get(True))
if set(_bon.get("push", {})) != {"branches"} or sorted(_bon["push"]["branches"]) != ["main", "testing"]:
    fail(f"build.yml: the push trigger must be exactly `branches: [main, testing]`, with no paths or paths-ignore filter (required checks would stay pending), got {_bon.get('push')}")
_rng = [st for st in _jobs["check"].get("steps", []) if st.get("id") == "range"]
if len(_rng) != 1:
    fail("build.yml: the check job needs one step with id `range` that decides bins_only")
else:
    _rr = _rng[0]["run"]
    for _what, _ok in (
        ("bins_only as an output of the check job", "bins_only" in _jobs["check"].get("outputs", {})),
        ("full history for the diff", any(st.get("with", {}).get("fetch-depth") == 0 for st in _jobs["check"]["steps"])),
        ("only a push to testing may skip", '[ "${EVENT}" != push ] || [ "${REF}" != refs/heads/testing ]' in _rr),
        ("build on a new branch or missing before", "^0+$" in _rr and "git cat-file -e" in _rr),
        ("the whole pushed range diffed", 'git diff --name-only "${BEFORE}" "${SHA}"' in _rr),
        ("the allow-list of files that cannot change the image, and nothing else", "^(bins/|tests/|CLAUDE\\.md$|README\\.md$|\\.github/workflows/bins\\.yml$|\\.github/dependabot\\.yml$)" in _rr),
        ("build when the range changes no file", "changes no file" in _rr),
    ):
        if not _ok:
            fail(f"build.yml: the bins-only decision lacks {_what}")
if "needs.check.outputs.bins_only != 'true'" not in _bc:
    fail("build.yml: the build job's `if` must skip when needs.check.outputs.bins_only is true")
if "needs.build.result == 'success'" not in str(_jobs["sign"].get("if", "")):
    fail("build.yml: sign must be skipped when build is skipped (needs.build.result == 'success')")
if _jobs["build"].get("name") != "Build and push image" or _jobs["sign"].get("name") != "Sign image":
    fail("build.yml: the job names `Build and push image` and `Sign image` are required checks and must not change")
for _ev in ("schedule", "workflow_dispatch"):
    if _ev not in _bon:
        fail(f"build.yml: the {_ev} trigger must stay (always builds)")
# nothing that can change the image may be in the skip allow-list: no COPY/ADD or bind mount of docs or tests, and the build and sign jobs do not run the tests
_cfsrc = (root / "Containerfile").read_text()
for _l in _cfsrc.splitlines():
    if re.match(r"\s*(COPY|ADD)\b", _l) and "--from" not in _l and re.search(r"(^|\s)(\.|tests/?|CLAUDE\.md|README\.md|bins/?)(\s|$)", _l.split(None, 1)[1]):
        fail(f"Containerfile: {_l.strip()!r} copies a path the image-skip allow-list treats as irrelevant")
for _j in ("build", "sign"):
    if re.search(r"tests/|check\.py|CLAUDE\.md|README\.md", str(_jobs[_j])):
        fail(f"build.yml: job {_j} uses tests/, CLAUDE.md or README.md, which the image-skip allow-list treats as irrelevant")
# run the real `range` step on a scratch repository: what skips and what builds
with tempfile.TemporaryDirectory() as _td:
    _g = lambda *a: subprocess.run(["git", "-C", _td, "-c", "user.email=t@t", "-c", "user.name=t", *a], capture_output=True, text=True, check=True).stdout.strip()
    _g("init", "-q")
    _sf = pathlib.Path(tempfile.mkdtemp()) / "range.sh"
    _sf.write_text(_rr)

    def _commit(files):
        for _n in files:
            _fp = pathlib.Path(_td) / _n
            _fp.parent.mkdir(parents=True, exist_ok=True)
            _fp.write_text(_fp.read_text() + "x" if _fp.exists() else "x")
        _g("add", "-A")
        _g("commit", "-q", "-m", "c")
        return _g("rev-parse", "HEAD")

    def _decide(before, sha, event="push", ref="refs/heads/testing"):
        _o = pathlib.Path(tempfile.mkdtemp()) / "out"
        _o.write_text("")
        subprocess.run(["bash", str(_sf)], cwd=_td, capture_output=True, text=True,
                       env={"PATH": "/usr/bin:/bin", "GITHUB_OUTPUT": str(_o), "GITHUB_STEP_SUMMARY": "/dev/null", "EVENT": event, "REF": ref, "BEFORE": before, "SHA": sha})
        return [l for l in _o.read_text().split() if l.startswith("bins_only=")][-1]

    _base = _commit(["Containerfile", "bins/a", "tests/check.py", "CLAUDE.md", "README.md", "system_files/etc/x", "scripts/s", ".github/workflows/bins.yml", ".github/dependabot.yml"])
    for _name, _files, _want in (
        ("bins only", ["bins/a"], "true"), ("docs only", ["CLAUDE.md", "README.md"], "true"), ("tests only", ["tests/check.py", "tests/fixtures/f.conf"], "true"),
        ("bins plus CLAUDE.md plus tests", ["bins/a", "bins/pcp/x", "CLAUDE.md", "tests/check.py"], "true"), ("bins workflow", [".github/workflows/bins.yml"], "true"), ("dependabot.yml", [".github/dependabot.yml"], "true"), ("a look-alike dependabot.yml.bak", [".github/dependabot.yml.bak"], "false"),
        ("docs plus system_files", ["CLAUDE.md", "system_files/etc/x"], "false"), ("docs plus Containerfile", ["README.md", "Containerfile"], "false"),
        ("scripts only", ["scripts/s"], "false"), ("build.yml", [".github/workflows/build.yml"], "false"), ("test.yml", [".github/workflows/test.yml"], "false"),
        ("require-testing-branch.yml", [".github/workflows/require-testing-branch.yml"], "false"), ("cosign.pub", ["cosign.pub"], "false"),
        ("a new unknown file", ["docs/new.md"], "false"), ("a look-alike CLAUDE.md.bak", ["CLAUDE.md.bak"], "false"), ("a look-alike tests-extra/", ["tests-extra/a"], "false"),
    ):
        _head = _commit(_files)
        _got = _decide(_base, _head)
        if _got != f"bins_only={_want}":
            fail(f"build.yml range step: {_name} gave {_got}, expected bins_only={_want}")
        _base = _head
    # a merge-style range of two commits (docs, then an image file) builds, the same two in the other order too
    _b0 = _base
    _commit(["CLAUDE.md"]); _h2 = _commit(["system_files/etc/x"])
    if _decide(_b0, _h2) != "bins_only=false":
        fail("build.yml range step: a range with an image file in an earlier or later commit must build")
    _h3 = _commit(["tests/check.py"])
    for _case, _args in (("all-zero before", ("0" * 40, _h3)), ("garbage before", ("nonsense", _h3)), ("empty diff", (_h3, _h3)),
                         ("schedule", (_h3, _h3, "schedule", "refs/heads/main")), ("dispatch", (_b0, _h3, "workflow_dispatch", "refs/heads/testing")),
                         ("push to main", (_b0, _h3, "push", "refs/heads/main"))):
        if _decide(*_args) != "bins_only=false":
            fail(f"build.yml range step: {_case} must build")
    print("ok range step on a scratch repository: skip and build cases")
print("ok bins-only skip: push trigger unfiltered, job-level if, check names unchanged")

# version identity labels and permanent tags (Kevin, 2026-12-11)
_pr = str(_jobs["promote"].get("steps"))
_psh = "\n".join(str(st.get("run", "")) for st in _jobs["build"]["steps"])
_bld = next(st for st in _jobs["build"]["steps"] if st.get("name") == "Build")
_pushrun = next(st for st in _jobs["build"]["steps"] if st.get("id") == "push")["run"]
_rbl = root / "scripts/read-base-labels.sh"
for _what, _ok in (
    ("Containerfile ARG BASE_REF, BASE_VERSION, BASE_REVISION, BUILD_CREATED defaulting to unknown", all(f"ARG {_a}=unknown" in _cf for _a in ("BASE_REF", "BASE_VERSION", "BASE_REVISION", "BUILD_CREATED"))),
    ("the bins digest taken from the global BINS_DIGEST ARG (redeclared without a default in the final stage)", re.search(r"^FROM base\n(?:.*\n)*?ARG BINS_DIGEST$", _cf, re.M) is not None and 'io.redcodeworks.bluefin.bins-digest="${BINS_DIGEST}"' in _cf),
    ("labels base-ref, base-version, base-revision", all(f'io.redcodeworks.bluefin.{_n}="${{{_v}}}"' in _cf for _n, _v in (("base-ref", "BASE_REF"), ("base-version", "BASE_VERSION"), ("base-revision", "BASE_REVISION")))),
    ("our own image.created and image.revision, and no image.version label (inherited on purpose: it is what bootc status shows)",
     'org.opencontainers.image.created="${BUILD_CREATED}"' in _cf and 'org.opencontainers.image.revision="${GIT_SHA}"' in _cf and "org.opencontainers.image.version" not in _cf),
    ("the check job validating the base labels with scripts/read-base-labels.sh on BASE@digest and exporting them", "scripts/read-base-labels.sh" in _ckrun and "${BASE_IMAGE}@${base_digest}" in _ckrun and {"base_version", "base_revision"} <= set(_ck.get("outputs", {}))),
    ("the build passing the base labels and the build time", all(_x in _bld["run"] for _x in ("--build-arg BASE_REF=", "--build-arg BASE_VERSION=", "--build-arg BASE_REVISION=", "--build-arg BUILD_CREATED="))),
    ("the push step tagging testing-<day>-<sha7> and <day>-<sha7> from the revision label", 'testing-${day}-${sha7}' in _pushrun and 'latest ${day} ${day}-${sha7}' in _pushrun and "io.redcodeworks.bluefin.revision" in _pushrun),
    ("the promote step copying and verifying <day>-<sha7>", '${day}-${rev:0:7}' in _pr and "for tag in ${tags}" in _pr),
    ("no tag deletion or pruning", not re.search(r"skopeo delete|podman rmi|gh api[^\n]*-X DELETE|delete-package|ghcr.*DELETE", _bwf)),
):
    if not _ok:
        fail(f"Containerfile/build.yml: the version identity labels or permanent tags lack {_what}")
if not _rbl.is_file() or not os.access(_rbl, os.X_OK):
    fail("scripts/read-base-labels.sh must exist and be executable")
else:
    _stubsrc = '#!/usr/bin/env bash\nr="${@: -1}"; r="${r#docker://}"; n="${r%%@*}"; if [[ "$r" == *@* && "${n##*/}" == *:* ]]; then echo "Docker references with both a tag and a digest are currently not supported" >&2; exit 1; fi\ncase "$*" in *image.version*) echo "$STUB_VERSION";; *image.revision*) echo "$STUB_REVISION";; esac\n'
    # the real script against a stub skopeo that prints a chosen label value
    with tempfile.TemporaryDirectory() as _sd:
        _stub = pathlib.Path(_sd) / "skopeo"
        _stub.write_text(_stubsrc)
        _stub.chmod(0o755)
        _good = "a1d710dc4462bb57483be21404d64c51c9961b43"
        for _v, _r, _want in (("20261210", _good, 0), ("", _good, 1), ("<no value>", _good, 1), ("20261210", "", 1), ("20261210", "abc", 1), ("v1", _good, 1)):
            _res = subprocess.run(["bash", str(_rbl), "ghcr.io/x/y:stable"], capture_output=True, text=True, env={"PATH": f"{_sd}:/usr/bin:/bin", "STUB_VERSION": _v, "STUB_REVISION": _r})
            if _res.returncode != _want or (_want == 0 and _res.stdout.split() != ["version=" + _v, "revision=" + _r]) or (_want == 1 and "::error::" not in _res.stdout):
                fail(f"read-base-labels.sh with version '{_v}' revision '{_r}': exit {_res.returncode}, output {_res.stdout!r}")
    _dg = "@sha256:" + "a" * 64
    with tempfile.TemporaryDirectory() as _sd:
        _stub = pathlib.Path(_sd) / "skopeo"
        _stub.write_text(_stubsrc)
        _stub.chmod(0o755)
        for _ref in ("ghcr.io/x/y:stable" + _dg, "ghcr.io/x/y" + _dg, "ghcr.io/x/y:stable", "localhost:5000/x/y" + _dg, "localhost:5000/x/y:stable" + _dg):
            _res = subprocess.run(["bash", str(_rbl), _ref], capture_output=True, text=True, env={"PATH": f"{_sd}:/usr/bin:/bin", "STUB_VERSION": "20261210", "STUB_REVISION": _good})
            if _res.returncode != 0 or _res.stdout.split() != ["version=20261210", "revision=" + _good]:
                fail(f"read-base-labels.sh with reference {_ref}: exit {_res.returncode}, {_res.stdout!r} {_res.stderr!r}")
print("ok version identity labels, permanent tags, read-base-labels.sh")

# the pinned dakota-bins is checked against the base of every image build, and the Dakota commit pin is compared with :stable on the schedule
_cs = root / "scripts/check-bins-on-base.sh"
if not _cs.is_file() or not os.access(_cs, os.X_OK):
    fail("scripts/check-bins-on-base.sh must exist and be executable")
else:
    _r = subprocess.run(["bash", "-n", str(_cs)], capture_output=True, text=True)
    if _r.returncode:
        fail(f"bash -n scripts/check-bins-on-base.sh: {_r.stderr.strip()}")
    _bsteps = [st.get("name", "") for st in _jobs["build"]["steps"]]
    _ci = [i for i, n in enumerate(_bsteps) if n.startswith("Check the pinned dakota-bins against the base")]
    _bi = _bsteps.index("Build")
    _pi = _bsteps.index("Push") if "Push" in _bsteps else len(_bsteps)
    if len(_ci) != 1 or not _ci[0] < _bi < _pi:
        fail("build.yml: the build job needs one step `Check the pinned dakota-bins against the base ...` before `Build` and the push")
    else:
        _crun = _jobs["build"]["steps"][_ci[0]]["run"]
        if "scripts/check-bins-on-base.sh" not in _crun or "BASE_DIGEST" not in _crun or "BINS_DIGEST" not in _crun or "dakota-bins@" not in _crun:
            fail("build.yml: the compat step must run scripts/check-bins-on-base.sh on BASE_IMAGE@BASE_DIGEST and the pinned BINS_DIGEST")
    _sh = _cs.read_text()
    for _need in ("type=image,source=", "rw=false", "grep -q ELF", "|| true", "not found", "pminfo", "PCP_CONF", "--version", "gamemoded", "bins/bst/elements/dakota.bst", "rebuild the bins"):
        if _need not in _sh:
            fail(f"scripts/check-bins-on-base.sh lacks {_need}")
    _dr = _jobs.get("drift", {})
    if str(_dr.get("if", "")).strip() != "github.event_name == 'schedule'" or "needs" in _dr:
        fail("build.yml: the drift job must run on the schedule only and have no `needs`")
    for _j in ("check", "promote", "build", "sign"):
        if "drift" in str(_jobs[_j].get("needs", "")):
            fail(f"build.yml: job {_j} must not need the drift job (a drift must not block the build)")
    _dsr = "\n".join(str(st.get("run", "")) for st in _dr.get("steps", []))
    if "org.opencontainers.image.revision" not in _dsr or "bins/bst/elements/dakota.bst" not in _dsr or "exit 1" not in _dsr:
        fail("build.yml: the drift job must compare the dakota.bst ref with the :stable revision label and fail on a difference")
    # the worker on a scratch tree: ELF files and data files, a pass and a `not found`
    with tempfile.TemporaryDirectory() as _td:
        _t = pathlib.Path(_td)
        (_t / "x/root/bin").mkdir(parents=True)
        (_t / "x/LICENSES").mkdir()
        (_t / "x/root/data").mkdir()
        (_t / "x/root/data/help.dir").write_text("not an ELF file\n")
        (_t / "x/LICENSES/lic").write_text("lic\n")
        subprocess.run(["cp", "/bin/true", str(_t / "x/root/bin/ok")], check=True)
        _ok = subprocess.run(["bash", str(_cs), "--inside", str(_t)], capture_output=True, text=True)
        if _ok.returncode != 0 or "no 'not found'" not in _ok.stdout:
            fail(f"scripts/check-bins-on-base.sh --inside on a good scratch tree must pass, got {_ok.returncode}: {_ok.stdout} {_ok.stderr}")
        if subprocess.run(["which", "gcc"], capture_output=True).returncode == 0:
            (_t / "dep.c").write_text("int dep(void){return 1;}\n")
            (_t / "use.c").write_text("int dep(void);\nint use(void){return dep();}\n")
            subprocess.run(["gcc", "-shared", "-fPIC", "-o", str(_t / "libdepx.so.1"), "-Wl,-soname,libdepx.so.1", str(_t / "dep.c")], check=True)
            subprocess.run(["gcc", "-shared", "-fPIC", "-o", str(_t / "x/root/bin/libuse.so"), str(_t / "use.c"), str(_t / "libdepx.so.1")], check=True)
            (_t / "libdepx.so.1").unlink()
            _bad = subprocess.run(["bash", str(_cs), "--inside", str(_t)], capture_output=True, text=True)
            if _bad.returncode == 0 or "not found" not in _bad.stdout + _bad.stderr:
                fail(f"scripts/check-bins-on-base.sh --inside must fail on a file with a missing library, got {_bad.returncode}: {_bad.stdout}")
    print("ok base compat: script, step order, drift job independent and schedule-only, scratch ELF tree")

# every verify after a registry write goes through scripts/retry-verify.sh (ghcr.io read-after-write lag), the signing itself is never retried
_rv = root / "scripts/retry-verify.sh"
if not _rv.is_file() or not os.access(_rv, os.X_OK):
    fail("scripts/retry-verify.sh must exist and be executable")
else:
    _rvt = _rv.read_text()
    for _need in ("VERIFY_ATTEMPTS:-6", "VERIFY_SLEEP:-10", "exit 0", "exit 1", "still failing after"):
        if _need not in _rvt:
            fail(f"scripts/retry-verify.sh lacks {_need}")
    _sigrun = "\n".join(str(st.get("run", "")) for st in _jobs["sign"]["steps"])
    _prun = "\n".join(str(st.get("run", "")) for st in _jobs["promote"]["steps"])
    if "retry-verify.sh cosign verify --key cosign.pub \"${IMAGE}@${DIGEST}\"" not in _sigrun:
        fail("build.yml: the verify after `cosign sign` must run through scripts/retry-verify.sh")
    if "retry-verify.sh cosign verify --key cosign.pub \"${IMAGE}:${tag}\"" not in _prun:
        fail("build.yml: the verify through the copied tags must run through scripts/retry-verify.sh")
    if re.search(r"retry-verify\.sh\s+cosign sign|for .*; do[^\n]*cosign sign", _sigrun):
        fail("build.yml: the signing itself must never be retried")
    with tempfile.TemporaryDirectory() as _td:
        _bin = pathlib.Path(_td) / "bin"
        _bin.mkdir()
        _cnt = pathlib.Path(_td) / "count"
        _stub = _bin / "cosign"
        _stub.write_text(f'#!/bin/sh\nn=$(cat {_cnt} 2>/dev/null || echo 0); n=$((n+1)); echo $n > {_cnt}\nif [ "$n" -le "$FAILS" ]; then echo "Error: no signatures found"; exit 10; fi\necho ok\n')
        _stub.chmod(0o755)
        _env = {"PATH": f"{_bin}:/usr/bin:/bin", "VERIFY_SLEEP": "0"}
        for _fails, _want in (("2", 0), ("5", 0), ("6", 1), ("1000", 1)):
            _cnt.write_text("0")
            _r = subprocess.run([str(_rv), "cosign", "verify", "x"], capture_output=True, text=True, env={**_env, "FAILS": _fails})
            if _r.returncode != _want:
                fail(f"scripts/retry-verify.sh with a stub failing {_fails} times: expected exit {_want}, got {_r.returncode}: {_r.stdout} {_r.stderr}")
            if _want == 1 and ("no signatures found" not in _r.stderr or _cnt.read_text().strip() != "6"):
                fail(f"scripts/retry-verify.sh must try exactly 6 times and print the last error when all fail, got {_cnt.read_text().strip()} tries: {_r.stderr}")
    print("ok sign/promote verify retry: wrapper used, stub passes after 2 failures, always-failing stub fails after 6")

# bins.yml: jobs behind a possibly skipped job need an explicit condition (same trap as the sign job above)
_bins = yaml.safe_load((root / ".github/workflows/bins.yml").read_text())["jobs"]
for _job, _need in (("build", "needs.plan.result"), ("assemble", "needs.build.result"), ("sign", "needs.assemble.result")):
    _c = str(_bins[_job].get("if", ""))
    if "!cancelled()" not in _c or _need not in _c:
        fail(f"bins.yml: job {_job} needs `!cancelled()` and `{_need}` in its `if`, got {_c!r}")
    else:
        print(f"ok bins.yml {_job} condition")
if str(_bins["bins"].get("if", "")).strip() != "always()":
    fail("bins.yml: the aggregate job `bins` must run with `if: always()`")

# no builds on dev branches (Kevin, 2026-12-09): the image workflows have no pull_request trigger; their push paths stay filtered
def _triggers(name):
    _d = yaml.safe_load((root / ".github/workflows" / name).read_text())
    return _d.get("on", _d.get(True))


for _wf in ("bins.yml", "build.yml"):
    for _ev in ("pull_request", "pull_request_target"):
        if _ev in _triggers(_wf):
            fail(f"{_wf}: no {_ev} trigger (builds run on testing, not on dev branches)")
for _wf, _paths in (("bins.yml", ["bins/**", ".github/workflows/bins.yml"]),):
    _on = _triggers(_wf)
    if sorted(_on["push"].get("paths", [])) != sorted(_paths):
        fail(f"{_wf}: push paths must be {_paths}, got {_on['push'].get('paths')}")
    if "workflow_dispatch" not in _on:
        fail(f"{_wf}: workflow_dispatch is missing")
for _wf in ("build.yml", "test.yml"):
    for _ev, _cfg in _triggers(_wf).items():
        if isinstance(_cfg, dict) and ("paths" in _cfg or "paths-ignore" in _cfg):
            fail(f"{_wf}: {_ev} must have no paths or paths-ignore filter (it must run on every push or pull request)")
for _wf in ("test.yml", "require-testing-branch.yml"):
    if "pull_request" not in _triggers(_wf):
        fail(f"{_wf}: must keep its pull_request trigger")
_t = (root / ".github/workflows/test.yml").read_text()
if re.search(r"podman\s+build|docker\s+build|buildx", _t):
    fail("test.yml must not build images (no builds on dev branches)")
_rt = (root / ".github/workflows/require-testing-branch.yml").read_text()
if re.search(r"skopeo|cosign", _rt):
    fail("require-testing-branch.yml must only check the head branch and repo (no skopeo or cosign step; the ruleset requires the build checks)")
if "HEAD_REF" not in _rt or '"testing"' not in _rt:
    fail("require-testing-branch.yml must keep the head-ref check for testing")
_bn = [j.get("name") for j in yaml.safe_load((root / ".github/workflows/build.yml").read_text())["jobs"].values()]
for _need in ("Build and push image", "Sign image"):
    if _need not in _bn:
        fail(f"build.yml must keep the job name {_need!r} (the main ruleset requires it)")
print("ok path filters")

# the Ubuntu builder is retired (Kevin, 2026-12-10): nothing of it may remain
for _gone in ("builder", ".github/workflows/builder.yml", "bins/builder.env", "bins/toolchain-packages.txt", "bins/Containerfile", "bins/lib/fetch-source.sh"):
    if (root / _gone).exists():
        fail(f"{_gone} must not exist any more (the bins are built by BuildStream; the Ubuntu builder is retired)")
_ref = [str(p.relative_to(root)) for p in root.rglob("*") if p.is_file() and ".git" not in p.parts and p.name not in ("check.py", "CLAUDE.md")
        and re.search(r"dakota-builder|builder\.env|toolchain-packages|BUILDER_BASE|bins/Containerfile\b(?!\.image)", p.read_text(errors="ignore"))]
if _ref:
    fail(f"the retired builder is still referenced in {_ref}")

# bins/: every component of components.tsv is built by BuildStream: element, post-processing script, upstream pin; one stack element; scripts parse
_comps = [l.split("\t")[0].strip() for l in (root / "bins/components.tsv").read_text().splitlines() if l.strip() and not l.startswith("#")]
_bst_comps = list(_comps)
if not _comps:
    fail("bins/components.tsv lists no component")
if any("\t" in l for l in (root / "bins/components.tsv").read_text().splitlines() if l.strip() and not l.startswith("#")):
    fail("bins/components.tsv: one name per line, no builder column (every component is built by BuildStream)")
_allbst = yaml.safe_load((root / "bins/bst/elements/all.bst").read_text())
if _allbst.get("kind") != "stack" or sorted(_allbst.get("depends", [])) != sorted(f"{_c}.bst" for _c in _comps):
    fail(f"bins/bst/elements/all.bst must be a stack depending on exactly the components of components.tsv {_comps}, got {_allbst}")
for _c in _comps:
    if not (root / "bins/bst/elements" / f"{_c}.bst").is_file() or not (root / "bins" / _c / "upstream.env").is_file() or not os.access(root / "bins" / _c / "postprocess.sh", os.X_OK):
        fail(f"bins: component {_c} needs bins/bst/elements/{_c}.bst, bins/{_c}/upstream.env and an executable bins/{_c}/postprocess.sh")
_elements = {}
for _c in _bst_comps:
    _elements[_c] = yaml.safe_load((root / "bins/bst/elements" / f"{_c}.bst").read_text())
    if _elements[_c].get("kind") != "manual":
        fail(f"bins/bst/elements/{_c}.bst: kind manual expected")
    for _sh in ("postprocess.sh",):
        if not (root / "bins" / _c / _sh).is_file():
            fail(f"bins/{_c}/{_sh} is missing")
    if (root / "bins" / _c / "build.sh").exists():
        fail(f"bins/{_c}/build.sh: the Ubuntu recipe is replaced by BuildStream, not kept next to it")
def _cmds(_el):
    return "\n".join(str(x) for k in ("configure-commands", "build-commands", "install-commands") for x in _el["config"].get(k, []))
if "gamemode" not in _bst_comps:
    fail("bins/components.tsv must list gamemode in bins/components.tsv")
else:
    _ge = dict(l.split("=", 1) for l in (root / "bins/gamemode/upstream.env").read_text().splitlines() if re.match(r"[A-Z_]+=", l))
    if _ge.get("UPSTREAM_REPO") != "FeralInteractive/gamemode" or not re.fullmatch(r"[0-9a-f]{40}", _ge.get("UPSTREAM_COMMIT", "")) or not _ge.get("UPSTREAM_TAG"):
        fail(f"bins/gamemode/upstream.env: expected FeralInteractive/gamemode, a tag and a 40-hex commit, got {_ge}")
    _gel = _elements["gamemode"]
    if _gel["sources"][0].get("ref") != _ge["UPSTREAM_COMMIT"] or _gel["sources"][0]["url"] != "github:FeralInteractive/gamemode.git":
        fail("bins/bst/elements/gamemode.bst: the source must be FeralInteractive/gamemode at the commit of bins/gamemode/upstream.env")
    for _need in ("-Dwith-examples=false", "-Dwith-sd-bus-provider=systemd", "-Dwith-privileged-group=gamemode", "meson install", "gamemode-record"):
        if _need not in _cmds(_gel):
            fail(f"bins/bst/elements/gamemode.bst lacks {_need}")
    if "force-fallback" in _cmds(_gel) or "inih:default_library" in _cmds(_gel):
        fail("bins/bst/elements/gamemode.bst: inih is Dakota's own library now (no static wrap build)")
    _gp = (root / "bins/gamemode/postprocess.sh").read_text()
    for _need in ("usr/bin/gamemoded", "usr/libexec/cpugovctl", "usr/libexec/procsysctl", "-perm /6000", "MAX_GLIBC", "RPATH", "gamemode.ini"):
        if _need not in _gp:
            fail(f"bins/gamemode/postprocess.sh lacks {_need}")
    print("ok gamemode component:", _ge.get("UPSTREAM_TAG"), _ge.get("UPSTREAM_COMMIT", "")[:12])
# fuse2: libfuse 2.9.9 shared libraries only (AppImages need libfuse.so.2; Dakota has libfuse3 and fusermount3 only), release tarball pinned by sha256
if "fuse2" not in _bst_comps:
    fail("bins/components.tsv must list fuse2 in bins/components.tsv")
else:
    _fe = dict(l.split("=", 1) for l in (root / "bins/fuse2/upstream.env").read_text().splitlines() if re.match(r"[A-Z_]+=", l))
    if _fe.get("UPSTREAM_REPO") != "libfuse/libfuse" or not re.fullmatch(r"[0-9a-f]{40}", _fe.get("UPSTREAM_COMMIT", "")) or not _fe.get("UPSTREAM_TAG", "").startswith("fuse-2."):
        fail(f"bins/fuse2/upstream.env: expected libfuse/libfuse, a fuse-2.x tag and a 40-hex commit, got {_fe}")
    _fel = _elements["fuse2"]
    _fsrc = _fel["sources"][0]
    _furl = _fsrc.get("url", "")
    if _fsrc.get("kind") != "tar" or not re.fullmatch(r"github:libfuse/libfuse/releases/download/fuse-2\.[0-9.]+/fuse-2\.[0-9.]+\.tar\.gz", _furl) \
            or not re.fullmatch(r"[0-9a-f]{64}", str(_fsrc.get("ref", ""))):
        fail(f"bins/bst/elements/fuse2.bst: the source must be a tar of a libfuse 2.x release with a 64-hex sha256 as ref, got {_fsrc}")
    if _fe.get("UPSTREAM_TAG", "").removeprefix("fuse-") not in _furl:
        fail("bins/fuse2: the tarball version in bins/bst/elements/fuse2.bst differs from the tag in upstream.env")
    for _need in ("--disable-util", "--disable-example", "--disable-static", "--libdir=/usr/lib/x86_64-linux-gnu", "COPYING.LIB"):
        if _need not in _cmds(_fel):
            fail(f"bins/bst/elements/fuse2.bst lacks {_need}")
    if re.search(r"--enable-util|--enable-example|chmod\s+[0-7]*[4-7][0-7]{3}|chmod\s+\S*u\+s", _cmds(_fel)):
        fail("bins/bst/elements/fuse2.bst must not build the helpers or set a setuid bit")
    _fb = (root / "bins/fuse2/postprocess.sh").read_text()
    for _need in ("objdump -T", "Library soname", "-perm /6000", "RPATH"):
        if _need not in _fb:
            fail(f"bins/fuse2/postprocess.sh lacks {_need}")
    # no setuid helper, mount.fuse, udev or init file may be listed in the shipped allow-list
    _fa = re.search(r"^files=\((.*)\)$", _fb, re.M)
    if not _fa or re.search(r"fusermount|mount\.fuse|ulockmgr_server|udev|init\.d|bin/", _fa.group(1)):
        fail("bins/fuse2/postprocess.sh: the allow-list must hold the two shared libraries only")
    print("ok fuse2 component:", _fe.get("UPSTREAM_TAG"), str(_fsrc.get("ref", ""))[:12])
# the Rust components: scx and extest, crates vendored by the `cargo` source (ref filled by bins/bst/track.sh), built offline
_pj_plugins = yaml.safe_load((root / "bins/bst/project.conf").read_text()).get("plugins", [])
if not any(p.get("origin") == "pip" and "cargo" in p.get("sources", []) and "git" in p.get("sources", []) for p in _pj_plugins):
    fail("bins/bst/project.conf: the pip plugin entry must provide the git and cargo sources")
for _c in ("scx", "extest"):
    if _c not in _bst_comps:
        fail(f"bins/components.tsv must list {_c} in bins/components.tsv")
        continue
    _rel = _elements[_c]
    _ru = dict(l.split("=", 1) for l in (root / "bins" / _c / "upstream.env").read_text().splitlines() if re.match(r"[A-Z_]+=", l))
    _srcs = _rel["sources"]
    if [s_["kind"] for s_ in _srcs] != ["git", "cargo"] or _srcs[0].get("ref") != _ru.get("UPSTREAM_COMMIT") or not isinstance(_srcs[1].get("ref"), list):
        fail(f"bins/bst/elements/{_c}.bst: sources must be the git source at the commit of upstream.env followed by a cargo source with a ref list")
    _rc = _cmds(_rel)
    if "cargo build --release --frozen --offline" not in _rc:
        fail(f"bins/bst/elements/{_c}.bst: cargo must run --frozen --offline against the vendored crates")
    _rdeps = "\n".join(_rel.get("build-depends", []))
    if "components/rust.bst" not in _rdeps:
        fail(f"bins/bst/elements/{_c}.bst must build-depend on Dakota's freedesktop-sdk rust")
if "scx" in _bst_comps:
    _tsv = [l.split("\t")[0] for l in (root / "bins/scx/schedulers.tsv").read_text().splitlines() if l.strip() and not l.startswith("#")]
    _scxv = _elements["scx"].get("variables", {}).get("schedulers", "").split()
    if _tsv != _scxv or not _tsv:
        fail(f"bins/bst/elements/scx.bst: the `schedulers` variable {_scxv} must equal bins/scx/schedulers.tsv {_tsv}")
    for _need in ("clang --print-targets", "-target bpf -mcpu=v4", "-disable-ldsx", "-disable-gotox", "BPF_CLANG=clang", "scx-record"):
        if _need not in _cmds(_elements["scx"]):
            fail(f"bins/bst/elements/scx.bst lacks {_need}")
    if "scheduler" not in (root / "bins/scx/postprocess.sh").read_text() or "schedulers.tsv" not in (root / "bins/scx/postprocess.sh").read_text():
        fail("bins/scx/postprocess.sh must write schedulers.tsv")
if "extest" in _bst_comps:
    for _need in ("--target x86_64-unknown-linux-gnu", "lib64/libextest.so", "lib/x86_64-linux-gnu/libextest.so"):
        if _need not in _cmds(_elements["extest"]):
            fail(f"bins/bst/elements/extest.bst lacks {_need}")
if not (root / "bins/bst/track.sh").is_file() or (root / "bins/bst/gen-cargo-refs.py").exists():
    fail("bins/bst/track.sh must exist (and the cargo2 generator gen-cargo-refs.py must not: the cargo source tracks itself)")
print("ok rust components: cargo source after git, offline build, schedulers list, track.sh")
# pcp: Performance Co-Pilot 7.2.3, C-only core, built with BuildStream against Dakota's own runtime (bins/bst), pinned by tag AND commit (no source tarball exists),
# allow-list in allow.txt, nothing below /var shipped
if "pcp" not in _comps or "pcp" not in _bst_comps:
    fail("bins/components.tsv must list pcp in bins/components.tsv")
else:
    _pe = dict(l.split("=", 1) for l in (root / "bins/pcp/upstream.env").read_text().splitlines() if re.match(r"[A-Z_]+=", l))
    if _pe.get("UPSTREAM_REPO") != "performancecopilot/pcp" or not re.fullmatch(r"7\.\d+\.\d+", _pe.get("UPSTREAM_TAG", "")) or not re.fullmatch(r"[0-9a-f]{40}", _pe.get("UPSTREAM_COMMIT", "")):
        fail(f"bins/pcp/upstream.env: expected performancecopilot/pcp, a 7.x.y tag and a 40-hex commit, got {_pe}")
    if (root / "bins/pcp/build.sh").exists():
        fail("bins/pcp: the Ubuntu recipe (build.sh, Containerfile stage) is replaced by BuildStream, not kept next to it")
    _pj = (root / "bins/bst/project.conf").read_text()
    _pjy = yaml.safe_load(_pj)
    if not any(p.get("origin") == "pip" and p.get("package-name") == "buildstream-plugins" and "git" in p.get("sources", []) for p in _pjy.get("plugins", [])):
        fail("bins/bst/project.conf: the git source plugin must come from the pip package buildstream-plugins (a junction origin cannot load the source of the junction itself)")
    for _need in ("min-version: 2.5", "github: https://github.com/", "https://gbm.gnome.org:11003", "https://cache.projectbluefin.io:11001"):
        if _need not in _pj:
            fail(f"bins/bst/project.conf lacks {_need}")
    _dj = yaml.safe_load((root / "bins/bst/elements/dakota.bst").read_text())
    _dsrc = _dj["sources"][0]
    if _dj["kind"] != "junction" or _dsrc["kind"] != "git" or _dsrc["url"] != "github:projectbluefin/dakota.git" or not re.fullmatch(r"[0-9a-f]{40}", _dsrc["ref"]) \
            or _dj["config"]["options"].get("x86_64_v3") is not True or _dj["config"]["options"].get("gaming") is not False:
        fail(f"bins/bst/elements/dakota.bst: expected a junction to projectbluefin/dakota pinned by a 40-hex commit with x86_64_v3 true and gaming false, got {_dj}")
    _pel = yaml.safe_load((root / "bins/bst/elements/pcp.bst").read_text())
    if _pel["kind"] != "manual" or _pel["sources"][0].get("ref") != _pe.get("UPSTREAM_COMMIT") or _pel["sources"][0]["url"] != "github:performancecopilot/pcp.git":
        fail("bins/bst/elements/pcp.bst: the source must be performancecopilot/pcp at the commit of bins/pcp/upstream.env")
    _pcmd = "\n".join(str(x) for k in ("configure-commands", "build-commands", "install-commands") for x in _pel["config"][k])
    for _need in ("DIST_ROOT=", "NO_CHOWN=true", "DIST_TMPFILES=", "DIST_MANIFEST=", "install_pcp", "--with-python3=yes", "--with-perl=no", "--with-qt=no", "--with-selinux=no", "--with-systemd=yes",
                  "--with-secure-sockets=yes", "--libdir=/usr/lib/x86_64-linux-gnu", "SYSTEMD_SYSTEMUNITDIR=", "usr/share/dakota-bins/pcp-record", "-e '/^SUBDIRS += qa$/d'", "make -j"):
        if _need not in _pcmd:
            fail(f"bins/bst/elements/pcp.bst lacks {_need}")
    if "SUBDIRS=" in _pcmd or "ac_cv_lib_inih" in _pcmd:
        fail("bins/bst/elements/pcp.bst: SUBDIRS must not go on the make command line, and the system inih is used (no ac_cv_lib_inih override)")
    for _dep in ("components/openssl.bst", "components/cyrus-sasl.bst", "components/inih.bst", "components/systemd-libs.bst", "components/python3.bst"):
        if f"dakota.bst:freedesktop-sdk.bst:{_dep}" not in _pel["depends"]:
            fail(f"bins/bst/elements/pcp.bst must depend on {_dep} of Dakota's freedesktop-sdk")
    if "dakota.bst:freedesktop-sdk.bst:components/python3-setuptools.bst" not in _pel["build-depends"]:
        fail("bins/bst/elements/pcp.bst must build-depend on python3-setuptools (the Python bindings are built by setup.py)")
    if any("python" in _k[1] and _k[0] != "no" and "site-packages" not in _k[1] for _k in [tuple(l.split("#", 1)[0].split()[:2]) for l in (root / "bins/pcp/allow.txt").read_text().splitlines() if l.split("#", 1)[0].strip()]):
        fail("bins/pcp/allow.txt: no Python tool may be listed (only the modules below usr/lib/python3.14/site-packages)")
    _pp = (root / "bins/pcp/postprocess.sh").read_text()
    for _need in ("MAX_GLIBC", "RPATH", "RUNPATH", "-perm /6000", "sysusers.d/pcp.conf", "tmpfiles.d/pcp.conf", "outside usr/ and etc/", "pcp-record", "strip --strip-unneeded",
                  "pcp-COPYING", "pcp-copyright", "python scripts would ship"):
        if _need not in _pp:
            fail(f"bins/pcp/postprocess.sh lacks {_need}")
    if "inih-LICENSE" in _pp or "./configure" in _pp:
        fail("bins/pcp/postprocess.sh: no configure here (BuildStream builds), and no inih license (the system inih is linked, not vendored)")
    _lb = (root / "bins/bst/local-build.sh").read_text()
    for _need in ("--privileged --device /dev/fuse", "--on-error continue build", "artifact checkout --deps none", "postprocess.sh", "PODMAN"):
        if _need not in _lb:
            fail(f"bins/bst/local-build.sh lacks {_need}")
    _kinds = []
    for _l in (root / "bins/pcp/allow.txt").read_text().splitlines():
        _l = _l.split("#", 1)[0].strip()
        if not _l:
            continue
        _kp = _l.split()
        if len(_kp) != 2 or _kp[0] not in ("req", "opt", "no") or _kp[1].startswith(("var/", "/")):
            fail(f"bins/pcp/allow.txt: bad line {_l!r} (kind req|opt|no, a relative pattern, nothing below var/)")
        _kinds.append(tuple(_kp))
    for _need in ("usr/lib/x86_64-linux-gnu/libpcp.so.4", "usr/libexec/pcp/bin/pmcd", "usr/libexec/pcp/bin/pmlogger", "usr/bin/pminfo", "usr/lib/systemd/system/pmcd.service",
                  "usr/lib/systemd/system/pmlogger.service", "etc/pcp.conf", "usr/bin/pmlogger", "usr/lib/x86_64-linux-gnu/libpcp_web.so.1",
                  "usr/lib/python3.14/site-packages/pcp/pmapi.py", "usr/lib/python3.14/site-packages/cpmapi.cpython-314-x86_64-linux-gnu.so"):
        if ("req", _need) not in _kinds:
            fail(f"bins/pcp/allow.txt must require {_need}")
    for _unwanted in ("pmie", "pmproxy"):
        if ("no", f"*/{_unwanted}*") not in _kinds:
            fail(f"bins/pcp/allow.txt must exclude {_unwanted}")
    _noset = {k[1] for k in _kinds if k[0] == "no"}
    _pytools = "buddyinfo dmcache dstat free geolocate iostat ipcs meminfo mpstat netstat nfsiostat numastat pidstat ps rocestat slabinfo ss tapestat uptime verify zoneinfo".split()
    for _t in _pytools:
        if f"usr/libexec/pcp/bin/pcp-{_t}" not in _noset:
            fail(f"bins/pcp/allow.txt: the Python tool pcp-{_t} must be excluded with an exact `no` line")
    for _need in ("usr/bin/pmiostat", "usr/libexec/pcp/bin/pcp-lvmcache", "etc/pcp/dstat/*", "etc/pcp/pmrep/*", "etc/pcp/pmlogrewrite/nfsclient_migrate.conf", "*.opt-1.pyc", "*.pyo"):
        if _need not in _noset:
            fail(f"bins/pcp/allow.txt must exclude {_need}")
    if any(n.startswith("usr/libexec/pcp/bin/pcp-") and "*" in n for n in _noset):
        fail("bins/pcp/allow.txt: no pcp-* glob (pcp-atop and pcp-htop are ELF tools that must keep shipping)")
    if any(k[0] != "no" and (k[1].endswith(".pyo") or "opt-1" in k[1]) for k in _kinds):
        fail("bins/pcp/allow.txt: only the plain .cpython-314.pyc files may ship, no .opt-1.pyc or .pyo")
    _bw = (root / ".github/workflows/bins.yml").read_text()
    if "check-conf-progs.sh" not in _bw or "LD_LIBRARY_PATH" not in _bw or "/t/pcp/root" not in _bw:
        fail("bins.yml: the assemble job must ldd the pcp files, check the pcp.conf programs and run pminfo in dakota:stable")
    _ldd_loops = re.findall(r"for f in [^;]*; do (.*?); done\"\)", _bw)
    if len(_ldd_loops) < 2 or any("ldd" in _lp and "|| true" not in _lp for _lp in _ldd_loops):
        fail("bins.yml: every ldd loop must end ldd with `|| true` (ldd exits 1 on a non-ELF file and set -e would abort the step before the `not found` grep)")
    if not any("head -c4" in _lp and "grep -q ELF" in _lp for _lp in _ldd_loops if "pmdas" not in _lp) and not any("grep -q ELF" in _lp for _lp in _ldd_loops):
        fail("bins.yml: the pcp ldd loop must skip non-ELF files (the pmdas directories hold data files)")
    _bjobs = yaml.safe_load(_bw)["jobs"]
    if "strategy" in _bjobs["build"] or "matrix" in _bw or "--target" in _bw or re.search(r"dakota-builder|builder\.env|bins/Containerfile\b(?!\.image)", _bw):
        fail("bins.yml: ONE build job (no matrix, no podman build, no builder): bst build of the stack element for all components in one session")
    _bbs = "\n".join(str(st.get("run", "")) for st in _bjobs["build"]["steps"])
    if 'bins/bst/local-build.sh all' not in _bbs or "bins-trees" not in _bw:
        fail("bins.yml: the build job must run bins/bst/local-build.sh all and upload one artifact bins-trees")
    for _v in ('cosign verify --key bins/dakota-bins.pub "${IMAGE}@${DIGEST}"', 'cosign verify --key bins/dakota-bins.pub "${IMAGE}:testing"', 'cosign verify --key bins/dakota-bins.pub "${IMAGE}:latest"'):
        if f"scripts/retry-verify.sh {_v}" not in _bw:
            fail(f"bins.yml: the verify after a write must go through scripts/retry-verify.sh: {_v}")
    _cp = root / "bins/pcp/check-conf-progs.sh"
    _good = subprocess.run([str(_cp), str(root / "tests/fixtures/pcp-conf-ok.conf")], capture_output=True, text=True)
    _bad = subprocess.run([str(_cp), str(root / "tests/fixtures/pcp-conf-bad.conf")], capture_output=True, text=True)
    if _good.returncode != 0 or _bad.returncode == 0 or "PCP_WHICH_PROG" not in _bad.stdout:
        fail(f"bins/pcp/check-conf-progs.sh: expected pass on pcp-conf-ok.conf and a PCP_WHICH_PROG failure on pcp-conf-bad.conf, got {_good.returncode}/{_bad.returncode} {_bad.stdout!r}")
    print("ok pcp component (BuildStream):", _pe.get("UPSTREAM_TAG"), _pe.get("UPSTREAM_COMMIT", "")[:12], _dsrc["ref"][:8], f"{len(_kinds)} allow-list lines")
for _f in sorted((root / "bins").rglob("*.sh")):
    _r = subprocess.run(["bash", "-n", str(_f)], capture_output=True, text=True)
    if _r.returncode:
        fail(f"bash -n {_f.relative_to(root)}: {_r.stderr.strip()}")
if "BEGIN PUBLIC KEY" not in (root / "bins/dakota-bins.pub").read_text():
    fail("bins/dakota-bins.pub is not a public key")
print("ok bins:", _comps)

# fetch hardening: retry of network errors only, a GitHub mirror for gitlab.gnome.org through the junction alias mapping, a test hook for the podman arguments
_pjc = yaml.safe_load((root / "bins/bst/project.conf").read_text())
if _pjc.get("aliases", {}).get("gnome") != "https://gitlab.gnome.org/GNOME/" or {"name": "github-gnome", "aliases": {"gnome": ["https://github.com/GNOME/"]}} not in _pjc.get("mirrors", []):
    fail("bins/bst/project.conf: the alias gnome (gitlab.gnome.org/GNOME) and its GitHub mirror are required")
if yaml.safe_load((root / "bins/bst/elements/dakota.bst").read_text())["config"].get("aliases") != {"gnome": "gnome"}:
    fail("bins/bst/elements/dakota.bst: the junction must map Dakota's alias gnome to ours (config aliases gnome: gnome), or the mirror never reaches Dakota's sources")
_lbs = (root / "bins/bst/local-build.sh").read_text()
if '"${here}/retry.sh"' not in _lbs or "BST_PODMAN_ARGS" not in _lbs:
    fail("bins/bst/local-build.sh must run podman through retry.sh and pass BST_PODMAN_ARGS to `podman run`")
_rsh = root / "bins/bst/retry.sh"
if not os.access(_rsh, os.X_OK):
    fail("bins/bst/retry.sh must exist and be executable")
else:
    with tempfile.TemporaryDirectory() as _td:
        _cnt = pathlib.Path(_td) / "n"
        _stub = pathlib.Path(_td) / "stub.sh"
        _stub.write_text(f'#!/bin/sh\nn=$(cat {_cnt} 2>/dev/null || echo 0); n=$((n+1)); echo $n > {_cnt}\ncase "$MODE" in\n'
                         f'  503) if [ "$n" -le "$FAILS" ]; then echo "FAILURE failed to fetch: unexpected http resp 503 for https://gitlab.gnome.org/GNOME/gnome-build-meta.git/info/refs"; exit 255; fi; echo built ;;\n'
                         f'  compile) echo "error[E0425]: cannot find value in this scope"; exit 101 ;;\n  lfs) echo "Failed to checkout git ref abc"; exit 255 ;;\nesac\n')
        _stub.chmod(0o755)
        _env = {"PATH": "/usr/bin:/bin", "RETRY_BASE_SLEEP": "0"}
        for _mode, _fails, _want_rc, _want_n in (("503", "2", 0, 3), ("503", "1000", 255, 5), ("compile", "0", 101, 1), ("lfs", "0", 255, 1)):
            _cnt.write_text("0")
            _r = subprocess.run([str(_rsh), str(_stub)], capture_output=True, text=True, env={**_env, "MODE": _mode, "FAILS": _fails})
            if _r.returncode != _want_rc or _cnt.read_text().strip() != str(_want_n):
                fail(f"bins/bst/retry.sh mode {_mode}/{_fails}: expected exit {_want_rc} after {_want_n} run(s), got {_r.returncode} after {_cnt.read_text().strip()}: {_r.stderr}")
            if _mode == "503" and "gitlab.gnome.org" not in _r.stderr:
                fail("bins/bst/retry.sh must print the host of the failing attempt")
    print("ok fetch hardening: retry on network errors only (stubs), mirror and alias mapping, BST_PODMAN_ARGS")

# the BuildStream caches: the sources directory and the artifacts of OUR elements, each with its own restore and save, in the build job only, SHA-pinned, never saved on a PR, never touched by the signing jobs
_bwtext = (root / ".github/workflows/bins.yml").read_text()
_cj = yaml.safe_load(_bwtext)["jobs"]
_cuses = {jn: [st.get("uses", "") for st in j.get("steps", []) if "actions/cache" in st.get("uses", "")] for jn, j in _cj.items()}
if any(_cuses[jn] for jn in _cj if jn != "build"):
    fail(f"bins.yml: only the build job may use actions/cache (the signing jobs never restore it), got {_cuses}")
_cb = [st for st in _cj["build"]["steps"] if "actions/cache" in st.get("uses", "")]
if [st["uses"].split("@")[0] for st in _cb] != ["actions/cache/restore", "actions/cache/restore", "actions/cache/save", "actions/cache/save"] \
        or not all(re.fullmatch(r"actions/cache/(restore|save)@[0-9a-f]{40}( # v[0-9.]+)?", st["uses"]) for st in _cb):
    fail(f"bins.yml: the build job needs restore (sources), restore (artifacts), save (sources), save (artifacts) of actions/cache, each pinned by a full commit SHA, got {[st.get('uses') for st in _cb]}")
else:
    _by_path = {}
    for st in _cb:
        _by_path.setdefault(st["with"]["path"], {})[st["uses"].split("@")[0].split("/")[-1]] = st
    if set(_by_path) != {"/tmp/bstwork/cache/sources", "/tmp/bstartifacts"} or any(set(v) != {"restore", "save"} for v in _by_path.values()):
        fail("bins.yml: the caches are /tmp/bstwork/cache/sources and /tmp/bstartifacts (our artifact store), each with a restore and a save step; the content store of the toolchain is never cached")
    for _path, _pair in _by_path.items():
        _save, _rest = _pair["save"], _pair["restore"]
        _cif = str(_save.get("if", ""))
        for _need in ("always()", "github.event_name != 'pull_request'", "save == 'true'"):
            if _need not in _cif:
                fail(f"bins.yml: the save step for {_path} lacks {_need} in its `if`")
        if "restore-keys" not in _rest["with"]:
            fail(f"bins.yml: the restore of {_path} needs a restore-keys prefix")
    _srcs, _arts = _by_path["/tmp/bstwork/cache/sources"], _by_path["/tmp/bstartifacts"]
    if "cache-hit != 'true'" not in str(_srcs["save"].get("if", "")) or "bins/bst/project.conf" not in _srcs["restore"]["with"]["key"] or "bins/bst/elements/**" not in _srcs["restore"]["with"]["key"]:
        fail("bins.yml: the sources cache is saved only without an exact hit, and keyed by the hash of bins/bst/project.conf and bins/bst/elements/**")
    # the artifacts are a TRUST decision (a restored artifact is not checked against a pin, and the output is signed): saved only by a run on testing, only when something new was built, under 1.5 GiB
    if "github.ref == 'refs/heads/testing'" not in str(_arts["save"].get("if", "")):
        fail("bins.yml: the artifact store is saved only by a run on the testing branch (never a PR, never a feature branch)")
    if "run_id" not in _arts["save"]["with"]["key"] or "run_id" not in _arts["restore"]["with"]["key"] or "fresh_build" not in str(_arts["restore"].get("if", "")):
        fail("bins.yml: the artifact keys must be per run (restore-keys picks the newest) and the restore must honour the fresh_build input")
    _sz = "\n".join(str(st.get("run", "")) for st in _cj["build"]["steps"] if st.get("id") == "bstartsize")
    if "1536" not in _sz or "nothing new was built" not in _sz or "gh cache delete" not in _sz:
        fail("bins.yml: the artifact store size cap (1.5 GiB), the nothing-new skip and the reset hint belong in the `Prepare the artifact store for saving` step")
    if "fresh_build" not in str(_triggers("bins.yml")["workflow_dispatch"]):
        fail("bins.yml: workflow_dispatch needs the fresh_build input (a from-scratch build)")
    if "BST_ARTIFACT_STORE: /tmp/bstartifacts" not in _bwtext:
        fail("bins.yml: the build step must pass BST_ARTIFACT_STORE to local-build.sh")
    if "pull_request" in _triggers("bins.yml"):
        fail("bins.yml: no pull_request trigger")
_lb2 = (root / "bins/bst/local-build.sh").read_text()
if "BST_ARTIFACT_STORE" not in _lb2 or "artifact-server.py" not in _lb2 or "artifact push --deps none --artifact-remote" not in _lb2 or not os.access(root / "bins/bst/artifact-server.py", os.X_OK):
    fail("bins/bst/local-build.sh must start bins/bst/artifact-server.py as a push remote when BST_ARTIFACT_STORE is set")
print("ok bst caches: sources and our artifacts, build job only, SHA-pinned, no save on PRs, artifacts only from testing, size cap, fresh_build input")

# scripts compile
for f in sorted((root / "scripts").glob("*.py")) + sorted((root / "tests").glob("*.py")):
    try:
        compile(f.read_text(), str(f), "exec")
        print("ok compile:", f.name)
    except SyntaxError as e:
        fail(str(e))

# add-policy-rule.py adds a sigstoreSigned rule before the catch-all
repo = "ghcr.io/redcodeworks/bluefin"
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

# system_files/ mirrors / of the image: no old top-level directories, every file lands under /usr or /etc
for _old in ("kargs.d", "sysctl.d", "limits.d", "registries.d"):
    if (root / _old).exists():
        fail(f"top-level {_old}/ must not exist any more: it lives under system_files/")
_sf = [p for p in (root / "system_files").rglob("*") if p.is_file()]
if not _sf:
    fail("system_files/ is empty")
for _p in _sf:
    _rel = _p.relative_to(root / "system_files")
    if _rel.parts[0] not in ("usr", "etc"):
        fail(f"system_files/{_rel}: the destination /{_rel} is not under /usr or /etc")
print("ok system_files:", len(_sf), "files")

# kargs.d drop-ins: real bootc format, `kargs = [..]`
files = sorted((root / "system_files/usr/lib/bootc/kargs.d").glob("*.toml"))
if not files:
    fail("no system_files/usr/lib/bootc/kargs.d/*.toml")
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
files = sorted((root / "system_files/usr/lib/sysctl.d").glob("*.conf"))
if not files:
    fail("no system_files/usr/lib/sysctl.d/*.conf")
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
for f in sorted((root / "system_files/etc/security/limits.d").glob("*.conf")):
    for n, line in enumerate(f.read_text().splitlines(), 1):
        line = line.strip()
        if line and not line.startswith("#") and not re.fullmatch(r"\S+\s+(soft|hard|-)\s+\w+\s+\S+", line):
            fail(f"{f.name}:{n}: not a limits.conf line: {line!r}")
    print("ok limits:", f.name)

# Containerfile stages: every FROM and --from names a stage defined earlier (or an external image), no stage is defined twice
for _cf in sorted([root / "Containerfile"] + list(root.glob("*/Containerfile")) + list(root.glob("*/Containerfile.*"))):
    _stages = []
    _text = _cf.read_text().replace("\\\n", " ")
    for _n, _line in enumerate(_text.splitlines(), 1):
        _l = _line.strip()
        _m = re.match(r"FROM\s+(?:--\S+\s+)*(\S+)(?:\s+AS\s+(\S+))?\s*$", _l, re.I)
        if _m:
            _ref, _name = _m.group(1), _m.group(2)
            if _ref in _stages or (_ref.startswith("${") is False and "/" not in _ref and ":" not in _ref and _ref != "scratch"):
                if _ref not in _stages:
                    fail(f"{_cf.relative_to(root)}:{_n}: FROM {_ref} names no earlier stage")
            if _name:
                if _name in _stages:
                    fail(f"{_cf.relative_to(root)}:{_n}: stage {_name} is defined twice")
                _stages.append(_name)
        for _ref in re.findall(r"--(?:from|mount=[^ ]*from)=(\S+?)(?:,|\s|$)", _l) if _l.split(" ")[0].upper() in ("COPY", "RUN", "ADD") else []:
            if _ref not in _stages and "/" not in _ref and ":" not in _ref:
                fail(f"{_cf.relative_to(root)}:{_n}: --from={_ref} names no earlier stage")
    print("ok containerfile stages:", _cf.relative_to(root), _stages)
    if _cf.name == "Containerfile" and _cf.parent == root:
        for _need in ("base", "binaries", "policy", "scx", "patch"):
            if _need not in _stages:
                fail(f"Containerfile: the stage {_need} is missing")

# the dakota-bins pin: tag for humans, digest binds; the public key is bins/dakota-bins.pub; nothing of octarine-bins remains
cf = (root / "Containerfile").read_text()
tag = re.search(r"^ARG BINS_TAG=(\S+)$", cf, re.M)
dig = re.search(r"^ARG BINS_DIGEST=(\S+)$", cf, re.M)
img = re.search(r"^ARG BINS_IMAGE=(\S+)$", cf, re.M)
if not (tag and dig and re.fullmatch(r"sha256:[0-9a-f]{64}", dig.group(1))):
    fail("Containerfile: BINS_TAG or BINS_DIGEST missing or malformed")
elif not img or img.group(1) != "ghcr.io/redcodeworks/dakota-bins:${BINS_TAG}@${BINS_DIGEST}":
    fail(f"Containerfile: BINS_IMAGE must be tag@digest of ghcr.io/redcodeworks/dakota-bins, got {img and img.group(1)}")
else:
    print("ok bins pin:", tag.group(1), dig.group(1)[:19])
if (root / "keys").exists():
    fail("keys/ must not exist any more (octarine-bins is no longer used)")
for _wf in ("build.yml", "test.yml"):
    _t = (root / ".github/workflows" / _wf).read_text()
    if "cosign verify --key bins/dakota-bins.pub" not in _t or "ghcr.io/redcodeworks/dakota-bins@" not in _t:
        fail(f"{_wf}: the BINS_DIGEST of the Containerfile must be verified with bins/dakota-bins.pub")
_hits = [str(p.relative_to(root)) for p in root.rglob("*") if p.is_file() and ".git" not in p.parts and "octarine-bins" in p.read_text(errors="ignore")
         and p.name not in ("check.py", "CLAUDE.md", "README.md") and not str(p.relative_to(root)).startswith("bins/")]
if _hits:
    fail(f"octarine-bins is still referenced in {_hits}")
for _f in sorted((root / "scripts").glob("*.sh")) + sorted((root / "scx/libexec").glob("*")):
    _r = subprocess.run(["bash", "-n", str(_f)], capture_output=True, text=True)
    if _r.returncode:
        fail(f"bash -n {_f.name}: {_r.stderr.strip()}")
    else:
        print("ok bash -n:", _f.name)

# /etc patch script (patch stage): the firewalld DefaultZone patch on the fixture, and its idempotence; the sysctl keys of the personal settings are present once
def _patch(mode, src, kind):
    out = pathlib.Path(tempfile.mkdtemp()) / "out"
    r = subprocess.run([sys.executable, "-I", str(root / "scripts/patch-etc.py"), mode, str(src), str(out), kind], capture_output=True, text=True)
    return r, out

_fw = root / "tests/fixtures/firewalld.conf.base"
_r, _o = _patch("firewalld-zone", _fw, "lax")
if _r.returncode:
    fail(f"patch-etc.py firewalld-zone: {_r.stderr.strip()}")
else:
    _t = _o.read_text()
    _base = _fw.read_text()
    if len(re.findall(r"^DefaultZone=lax$", _t, re.M)) != 1 or _t.replace("DefaultZone=lax", "DefaultZone=FedoraWorkstation") != _base:
        fail("patch-etc.py firewalld-zone: result is not the fixture with only DefaultZone=lax changed")
    _r2, _o2 = _patch("firewalld-zone", _o, "lax")
    if _r2.returncode or _o2.read_text() != _t:
        fail("patch-etc.py firewalld-zone is not idempotent")
    else:
        print("ok patch-etc firewalld-zone: DefaultZone=lax, idempotent")
_nz = pathlib.Path(tempfile.mkdtemp()) / "nozone"
_nz.write_text("# no zone line\nCleanupOnExit=yes\n")
if _patch("firewalld-zone", _nz, "lax")[0].returncode == 0:
    fail("patch-etc.py firewalld-zone must fail when DefaultZone= is absent")
_sc = (root / "system_files/usr/lib/sysctl.d/70-bluefin.conf").read_text()
for _k in ("kernel.kptr_restrict", "vm.max_map_count", "fs.inotify.max_user_instances", "vm.page-cluster"):
    if len(re.findall(rf"^{re.escape(_k)}\s*=", _sc, re.M)) != 1:
        fail(f"sysctl key {_k} must appear exactly once in 70-bluefin.conf")
if not (root / "system_files/usr/lib/firewalld/zones/lax.xml").is_file() or not (root / "system_files/etc/ssh/sshd_config.d/40-hardening.conf").is_file():
    fail("lax.xml or the sshd hardening drop-in is missing")
import xml.dom.minidom
xml.dom.minidom.parse(str(root / "system_files/usr/lib/firewalld/zones/lax.xml"))

# ujust recipes (system_files/usr/share/ublue-os/just/60-custom.just): exactly our recipes, none colliding with Dakota's, scripts parse, no /home paths
_just = root / "system_files/usr/share/ublue-os/just/60-custom.just"
_ours = {"windows-boot-sync", "device-access", "wake-on-lan", "sensors-setup", "gnome-candy", "gamemode-setup", "scheduler", "steamos-session", "cockpit"}
_dakota = {"benchmark", "bios", "bios-info", "bluefin-apps", "bluefin-cli", "changelogs", "check-anticheat", "clean-system", "confirm", "device-info", "devmode", "dx-group",
           "enroll-secure-boot-key", "file-issue", "flutter", "kargs", "manage-virtualization", "mount-drive", "rebase-helper", "report", "reseal-tpm-unlock",
           "secure-boot-status", "setup-virtualization", "update", "verify"}
_dprefix = ("install-dev-", "logs-", "toggle-", "uninstall-dev-apps")
for _n in sorted(_ours):
    if _n in _dakota or _n.startswith(_dprefix):
        fail(f"ujust recipe {_n} collides with a Dakota recipe")
_rj = subprocess.run(["just", "--justfile", str(_just), "--summary"], capture_output=True, text=True)
if _rj.returncode:
    fail(f"just --summary: {_rj.stderr.strip()}")
elif set(_rj.stdout.split()) != _ours or len(_rj.stdout.split()) != len(_ours):
    fail(f"60-custom.just must list exactly {sorted(_ours)}, got {_rj.stdout.split()}")
else:
    print("ok just --summary:", _rj.stdout.strip())
_sh = sorted((root / "system_files/usr/share/bluefin/lib").glob("*.sh"))
if len(_sh) != 9:
    fail(f"expected 9 scripts in system_files/usr/share/bluefin/lib, got {len(_sh)}")
for _f in _sh:
    _r = subprocess.run(["bash", "-n", str(_f)], capture_output=True, text=True)
    if _r.returncode:
        fail(f"bash -n {_f.name}: {_r.stderr.strip()}")
    else:
        print("ok bash -n:", _f.name)
for _f in _sh + [_just] + sorted((root / "system_files/usr/share/bluefin/udev").glob("*.devices")):
    _t = _f.read_text()
    if re.search(r"/home/|\.config/ujust", _t):
        fail(f"{_f.name}: hard-coded /home or ~/.config/ujust path")
_jt = _just.read_text()
if re.search(r"\$HOME|XDG_CONFIG_HOME", _jt):
    fail("60-custom.just must use the absolute /usr/share/bluefin paths")

# pam-u2f patch: on the base fixtures the result equals the staged .local files byte for byte (tests/fixtures/pam-*.expected; polkit-1.base is the real vendor file), idempotent, fails without the anchor
for _kind, _base_f, _exp in (("sudo", "pam-sudo.base", "pam-sudo.expected"), ("polkit-1", "pam-polkit-1.base", "pam-polkit-1.expected")):
    _r, _o = _patch("pam-u2f", root / "tests/fixtures" / _base_f, _kind)
    if _r.returncode:
        fail(f"patch-etc.py pam-u2f {_kind}: {_r.stderr.strip()}")
        continue
    if _o.read_bytes() != (root / "tests/fixtures" / _exp).read_bytes():
        fail(f"patch-etc.py pam-u2f {_kind}: result differs from tests/fixtures/{_exp}")
    _r2, _o2 = _patch("pam-u2f", _o, _kind)
    if _r2.returncode or _o2.read_bytes() != _o.read_bytes():
        fail(f"patch-etc.py pam-u2f {_kind} is not idempotent")
    _bad = pathlib.Path(tempfile.mkdtemp()) / "noanchor"
    _bad.write_text("#%PAM-1.0\nauth required pam_deny.so\n")
    if _patch("pam-u2f", _bad, _kind)[0].returncode == 0:
        fail(f"patch-etc.py pam-u2f {_kind} must fail when the auth include line is missing")
    if _kind == "sudo":
        _bad.write_text("auth include system-auth\n")
        if _patch("pam-u2f", _bad, _kind)[0].returncode == 0:
            fail("patch-etc.py pam-u2f sudo must fail without pam_rootok.so before the anchor")
    print("ok patch-etc pam-u2f:", _kind)
_dr = root / "system_files/usr/lib/systemd/system/polkit-agent-helper@.service.d/10-u2f.conf"
if not _dr.is_file() or "[Service]" not in _dr.read_text():
    fail("polkit-agent-helper@.service.d/10-u2f.conf is missing or has no [Service] section")

# every `COPY --from=base` source must be a path known to exist in Dakota (tests/fixtures/base-paths.txt); a wrong one only fails the testing build
_known = {l.strip() for l in (root / "tests/fixtures/base-paths.txt").read_text().splitlines() if l.strip() and not l.startswith("#")}
_srcs = re.findall(r"^COPY --from=base (\S+) ", (root / "Containerfile").read_text(), re.M)
if not _srcs:
    fail("Containerfile: no COPY --from=base found")
for _s in _srcs:
    if _s not in _known:
        fail(f"Containerfile: COPY --from=base {_s} is not in tests/fixtures/base-paths.txt (verify the path exists in Dakota first)")
print("ok base COPY sources:", _srcs)
if (root / "tests/fixtures/pam-polkit-1.base").stat().st_size != 155:
    fail("tests/fixtures/pam-polkit-1.base must be Dakota's real 155-byte vendor /usr/lib/pam.d/polkit-1")

# gamemode in the main image: the daemon tree is copied from the dakota-bins pin, /etc/gamemode.ini has both hooks, the hook wrapper parses
_cft = (root / "Containerfile").read_text()
if "COPY --from=binaries /gamemode/root/ /" not in _cft:
    fail("Containerfile: the final stage must COPY --from=binaries /gamemode/root/ /")
_fin = _cft[_cft.rindex("\nFROM base"):]
if re.search(r"^RUN\b", _fin, re.M):
    fail("the final Dakota stage must have no RUN")
import configparser
_gi = configparser.ConfigParser(interpolation=None, strict=False)
_gi.read(root / "system_files/etc/gamemode.ini")
_thr = _gi.get("general", "igpu_power_threshold", fallback=None)
if _thr is not None and (float(_thr) < 10000):
    fail(f"gamemode.ini igpu_power_threshold={_thr}: 1.8.2 rejects negative values (and falls back to 1), and only values >= 10000 switch the iGPU/RAPL probe off")
_hooks = [_gi.get("custom", k, fallback="") for k in ("start", "end")]
_gts = _gi.get("custom", "script_timeout", fallback="")
if _gts != "20":
    fail(f"gamemode.ini script_timeout must be 20 (the scheduler switch needs it), got {_gts!r}")
if _hooks != ["/usr/libexec/bluefin/gamemode-hook start", "/usr/libexec/bluefin/gamemode-hook end"]:
    fail(f"gamemode.ini [custom] start/end hooks wrong: {_hooks}")
for _n in ("gamemode-profile", "gamemode-hook", "gamemode-lib.sh"):
    _gp = root / "system_files/usr/libexec/bluefin" / _n
    if not _gp.stat().st_mode & 0o111:
        fail(f"{_n} must be executable")
    _r = subprocess.run(["bash", "-n", str(_gp)], capture_output=True, text=True)
    if _r.returncode:
        fail(f"bash -n {_n}: {_r.stderr.strip()}")
_r = subprocess.run(["bash", str(root / "tests/scheduler-hooks.sh")], capture_output=True, text=True)
if _r.returncode:
    fail(f"tests/scheduler-hooks.sh failed:\n{_r.stdout}{_r.stderr}")
else:
    print("ok scheduler hook behavior:", len([l for l in _r.stdout.splitlines() if l.startswith("ok ")]), "scenarios")
print("ok gamemode install: copy, hooks, wrapper")

# fuse2 in the main image: libraries, license, SOURCE and BUILDINFO from the pin; nothing else (no helper, no setuid file) is copied from the fuse2 tree
for _l in ("COPY --from=binaries /fuse2/root/ /",
           "COPY --from=binaries /fuse2/LICENSES/ /usr/share/licenses/bluefin-fuse2/",
           "COPY --from=binaries /fuse2/SOURCE /fuse2/BUILDINFO /usr/share/licenses/bluefin-fuse2/"):
    if not re.search("^" + re.escape(_l) + "$", _fin, re.M):
        fail(f"Containerfile: the final stage must contain: {_l}")
for _m in re.findall(r"^COPY --from=binaries (/fuse2/\S+)", _fin, re.M):
    if not re.fullmatch(r"/fuse2/(root/|LICENSES/|SOURCE)", _m):
        fail(f"Containerfile: unexpected fuse2 COPY source {_m}")
if re.search(r"fusermount|mount\.fuse|ulockmgr_server", "\n".join(l for l in _fin.splitlines() if l.startswith(("COPY", "ADD")))):
    fail("Containerfile: no fusermount, mount.fuse or ulockmgr_server may be copied into the image")
if list((root / "system_files").rglob("*fusermount*")) + list((root / "system_files").rglob("mount.fuse*")):
    fail("system_files must not add fusermount or mount.fuse")
print("ok fuse2 install: libraries and licenses only")

# pcp in the main image: the files of the pinned bins tree (real files below /usr and /etc, no /var), license and record, enabled by image-shipped .wants links (a preset alone would not enable it on an
# updated system), no RUN, nothing but the allowed COPY sources
for _l in ("COPY --from=binaries /pcp/root/ /",
           "COPY --from=binaries /pcp/LICENSES/ /usr/share/licenses/bluefin-pcp/",
           "COPY --from=binaries /pcp/SOURCE /pcp/BUILDINFO /usr/share/licenses/bluefin-pcp/"):
    if not re.search("^" + re.escape(_l) + "$", _fin, re.M):
        fail(f"Containerfile: the final stage must contain: {_l}")
for _m in re.findall(r"^COPY --from=binaries (/pcp/\S+)", _fin, re.M):
    if not re.fullmatch(r"/pcp/(root/|LICENSES/|SOURCE)", _m):
        fail(f"Containerfile: unexpected pcp COPY source {_m} (nothing below /var, and only root, LICENSES, SOURCE, BUILDINFO)")
if re.search(r"^COPY .*\s/var(/|\s|$)", _fin, re.M):
    fail("Containerfile: nothing may be copied to /var (bootc does not apply /var from the image; pcp's tmpfiles.d recreates it)")
if not re.search(r"^ARG BINS_TAG=20\d{6}-[0-9a-f]{7}$", _cft, re.M) or not re.search(r"^ARG BINS_DIGEST=sha256:[0-9a-f]{64}$", _cft, re.M):
    fail("Containerfile: BINS_TAG must be <date>-<sha7> and BINS_DIGEST sha256:<64 hex>")
_wants = {"multi-user.target.wants": ("pmcd.service", "pmlogger.service"), "timers.target.wants": ("pmlogger_check.timer", "pmlogger_daily.timer")}
for _d, _us in _wants.items():
    for _u in _us:
        _lnk = root / "system_files/usr/lib/systemd/system" / _d / _u
        if not _lnk.is_symlink() or os.readlink(_lnk) != f"../{_u}":
            fail(f"system_files: {_d}/{_u} must be a symlink to ../{_u} (pcp is enabled by default through image-shipped .wants links)")
if list((root / "system_files").rglob("*pcp*.preset")) or list((root / "system_files").rglob("pcp*")) or (root / "system_files/var").exists():
    fail("system_files: pcp comes from the bins tree; no pcp file, preset or /var in system_files")
print("ok pcp install: pin format, COPY lines, enablement links, nothing below /var")

# runner cleanup is only a fallback: the cleanup action runs only when the disk check says low, and the free space after the build is reported
for _wf in ("bins.yml", "build.yml"):
    _y = yaml.safe_load((root / ".github/workflows" / _wf).read_text())
    for _jn, _job in _y["jobs"].items():
        _steps = _job.get("steps", [])
        _idx = [i for i, st in enumerate(_steps) if str(st.get("uses", "")).startswith("ublue-os/remove-unwanted-software@")]
        if not _idx:
            continue
        _i = _idx[0]
        _d = [k for k, st in enumerate(_steps) if st.get("id") == "disk"]
        if len(_idx) != 1 or str(_steps[_i].get("if", "")).strip() != "steps.disk.outputs.low == 'true'" or not _d or _d[0] >= _i or "low=" not in _steps[_d[0]].get("run", ""):
            fail(f"{_wf} job {_jn}: the cleanup action must run only on `steps.disk.outputs.low == 'true'` after a disk check step (id disk)")
        _post = [st for st in _steps[_i + 1:] if "GITHUB_STEP_SUMMARY" in st.get("run", "") and "::warning::" in st.get("run", "") and "df " in st.get("run", "")]
        if not _post:
            fail(f"{_wf} job {_jn}: no post-build step that reports the free space (summary and ::warning::)")
        else:
            print("ok conditional cleanup:", _wf, _jn)

# no Quadlets in this repo (Kevin, 2026-12-09: the data stack lives in the oss-lakehouse repo), with ONE exception (Kevin, 2026-12-10): the Cockpit web service,
# system_files/usr/share/containers/systemd/cockpit-ws.container (host administration). Any other .container, .pod, .kube, .volume or .network file fails.
_cockpit_q = "system_files/usr/share/containers/systemd/cockpit-ws.container"
_qx = [str(p.relative_to(root)) for p in root.rglob("*") if p.is_file() and ".git" not in p.parts and ".bst" not in p.parts and p.suffix in (".container", ".pod", ".volume", ".network", ".kube")]
_qx += [str(p.relative_to(root)) for p in (root / "system_files").rglob("*") if p.is_file() and "containers/systemd" in p.as_posix()]
_qx = sorted(set(_qx) - {_cockpit_q})
if _qx:
    fail(f"Quadlets live in the oss-lakehouse repo, not here (the only exception is cockpit-ws.container; Kevin 2026-12-10): {_qx}")
else:
    print("ok quadlet guard: only cockpit-ws.container")
if (root / "system_files/usr/share/containers/systemd").is_dir() and sorted(p.name for p in (root / "system_files/usr/share/containers/systemd").iterdir()) != ["cockpit-ws.container"]:
    fail("system_files/usr/share/containers/systemd must hold exactly cockpit-ws.container")

# Cockpit web service (Kevin, 2026-12-10): digest-pinned image, no AutoUpdate (it cannot move a digest pin), the same keys as uCore's, off by default, localhost-only SSH password drop-in
_cq = root / _cockpit_q
if not _cq.is_file():
    fail(f"missing {_cockpit_q}")
else:
    import configparser
    _cp = configparser.ConfigParser(strict=False, interpolation=None, delimiters=("=",))
    _cp.optionxform = str
    _cp.read_string(_cq.read_text())
    _c = _cp["Container"] if _cp.has_section("Container") else {}
    if not re.fullmatch(r"quay\.io/cockpit/ws:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}", _c.get("Image", "")):
        fail("cockpit-ws.container: Image must be quay.io/cockpit/ws:<tag>@sha256:<64 hex>")
    for _k, _v in (("ContainerName", "ws"), ("Environment", "NAME=ws"), ("Volume", "/:/host"), ("PodmanArgs", "--pid host --privileged"), ("Exec", "/container/label-run")):
        if _c.get(_k) != _v:
            fail(f"cockpit-ws.container: [Container] {_k} must be {_v!r}, got {_c.get(_k)!r}")
    if "AutoUpdate" in _c:
        fail("cockpit-ws.container: no AutoUpdate (podman auto-update cannot move a digest pin; bump the digest by pull request)")
    if _cp.get("Unit", "PartOf", fallback="") != "cockpit.service" or _cp.get("Service", "Restart", fallback="") != "always" or _cp.get("Service", "SuccessExitStatus", fallback="") != "143":
        fail("cockpit-ws.container: [Unit] PartOf=cockpit.service, [Service] Restart=always and SuccessExitStatus=143 are required")
    if _cp.has_section("Install"):
        fail("cockpit-ws.container: no [Install] section: the unit is switched by cockpit.service, which is opt-in")
    _cs = root / "system_files/usr/lib/systemd/system/cockpit.service"
    _csp = configparser.ConfigParser(strict=False, interpolation=None, delimiters=("=",))
    _csp.optionxform = str
    _csp.read_string(_cs.read_text())
    if _csp.get("Unit", "Wants", fallback="") != "cockpit-ws.service" or _csp.get("Service", "Type", fallback="") != "oneshot" or _csp.get("Service", "RemainAfterExit", fallback="") != "yes" or _csp.get("Install", "WantedBy", fallback="") != "multi-user.target":
        fail("cockpit.service: Wants=cockpit-ws.service, oneshot, RemainAfterExit=yes, WantedBy=multi-user.target")
    if any("cockpit" in _f.read_text() for _f in (root / "system_files").rglob("*.preset")) or list((root / "system_files").rglob("*cockpit*.preset")):
        fail("Cockpit must not be enabled by a preset: it is opt-in (ujust cockpit enable)")
    _ssh = (root / "system_files/etc/ssh/sshd_config.d/45-cockpit-localhost.conf").read_text()
    _sl = [l.strip() for l in _ssh.splitlines() if l.strip() and not l.strip().startswith("#")]
    if _sl != ["Match Address 127.0.0.1,::1", "PasswordAuthentication yes"]:
        fail(f"45-cockpit-localhost.conf must hold exactly 'Match Address 127.0.0.1,::1' and 'PasswordAuthentication yes', got {_sl}")
    _zone = (root / "system_files/usr/lib/firewalld/zones/lax.xml").read_text()
    if "cockpit" in _zone or "9090" in _zone:
        fail("the lax zone must not open Cockpit (9090) by default")
    print("ok cockpit: digest pin, keys, no AutoUpdate, off by default, localhost-only SSH password drop-in, port closed")
    # the Quadlet generator turns the file into a service (only where a quadlet binary exists; a CI runner without podman skips this)
    _qb = next((c for c in ("/usr/libexec/podman/quadlet", "/usr/lib/podman/quadlet") if pathlib.Path(c).exists()), None)
    if _qb:
        with tempfile.TemporaryDirectory() as _qd:
            (pathlib.Path(_qd) / "cockpit-ws.container").write_text(_cq.read_text())
            _rq = subprocess.run([_qb, "-dryrun"], capture_output=True, text=True, env={"PATH": "/usr/bin:/bin", "QUADLET_UNIT_DIRS": _qd})
        if _rq.returncode or "---cockpit-ws.service---" not in _rq.stdout or "ExecStart=/usr/bin/podman run" not in _rq.stdout or "--privileged" not in _rq.stdout:
            fail(f"quadlet -dryrun of cockpit-ws.container failed (rc {_rq.returncode}): {_rq.stdout[-400:]}{_rq.stderr[-400:]}")
        else:
            print("ok quadlet -dryrun: cockpit-ws.container generates cockpit-ws.service")
    else:
        print("skip quadlet -dryrun: no quadlet binary on this machine")
_r = subprocess.run(["bash", str(root / "tests/cockpit.sh")], capture_output=True, text=True)
if _r.returncode:
    fail(f"tests/cockpit.sh failed:\n{_r.stdout}{_r.stderr}")
else:
    print("ok cockpit recipe:", len([l for l in _r.stdout.splitlines() if l.startswith("ok ")]), "scenario groups")

# the SteamOS session: the two .desktop files, the executable scripts, and the behavior tests (scrubbed env, stubs, no forbidden tool)
def _desktop(path):
    c = configparser.ConfigParser(interpolation=None, strict=False)
    c.optionxform = str
    c.read(root / path)
    return dict(c["Desktop Entry"]) if c.has_section("Desktop Entry") else {}
_ss = _desktop("system_files/usr/share/wayland-sessions/steamos.desktop")
for _k, _v in (("Name", "SteamOS"), ("Exec", "/usr/libexec/bluefin/steamos-session"), ("TryExec", "/usr/libexec/bluefin/steamos-session"),
               ("Type", "Application"), ("DesktopNames", "gamescope")):
    if _ss.get(_k) != _v:
        fail(f"steamos.desktop: {_k} must be {_v!r}, got {_ss.get(_k)!r}")
_se = _desktop("system_files/usr/share/applications/steamos-exit.desktop")
for _k, _v in (("Name", "Exit SteamOS session"), ("Exec", "/usr/libexec/bluefin/steamos-exit"), ("Icon", "application-exit"), ("Terminal", "false"),
               ("Type", "Application"), ("Categories", "Game;System;")):
    if _se.get(_k) != _v:
        fail(f"steamos-exit.desktop: {_k} must be {_v!r}, got {_se.get(_k)!r}")
for _n in ("steamos-session", "steamos-exit"):
    _gp = root / "system_files/usr/libexec/bluefin" / _n
    if not _gp.stat().st_mode & 0o111:
        fail(f"{_n} must be executable")
    _r = subprocess.run(["bash", "-n", str(_gp)], capture_output=True, text=True)
    if _r.returncode:
        fail(f"bash -n {_n}: {_r.stderr.strip()}")
_r = subprocess.run(["bash", str(root / "tests/steamos-session.sh")], capture_output=True, text=True)
if _r.returncode:
    fail(f"tests/steamos-session.sh failed:\n{_r.stdout}{_r.stderr}")
else:
    print("ok steamos session:", len([l for l in _r.stdout.splitlines() if l.startswith("ok ")]), "scenario groups")

# the base image
m = re.search(r"^ARG BASE=(\S+)$", (root / "Containerfile").read_text(), re.M)
if not m or m.group(1) != "ghcr.io/projectbluefin/dakota:stable":
    fail(f"Containerfile base is not ghcr.io/projectbluefin/dakota:stable: {m and m.group(1)}")
else:
    print("ok base:", m.group(1))

# restored caches are owned by the runner user, the container runs as root: git must trust them (run 48678530720), and the restored dirs are handed to root between the restores and the build
_lb = (root / "bins/bst/local-build.sh").read_text()
for _need in ("GIT_CONFIG_COUNT=1", "GIT_CONFIG_KEY_0=safe.directory", 'GIT_CONFIG_VALUE_0="*"'):
    if not re.search(r"-e " + re.escape(_need), _lb):
        fail(f"bins/bst/local-build.sh must pass `-e {_need}` to podman run (git safe.directory for restored caches)")
_bsteps = _cj["build"]["steps"]
_names = [st.get("name", "") for st in _bsteps]
try:
    _i_r1, _i_r2, _i_ch, _i_b = (_names.index(n) for n in ("Restore the BuildStream source cache", "Restore the BuildStream artifacts of our own elements", "Hand the restored caches to root", "Build all components with BuildStream"))
    if not (_i_r1 < _i_ch and _i_r2 < _i_ch < _i_b):
        fail("bins.yml: `Hand the restored caches to root` must come after both restores and before the build")
    _chrun = _bsteps[_i_ch]["run"]
    if "chown -R 0:0" not in _chrun or "/tmp/bstwork/cache/sources" not in _chrun or "/tmp/bstartifacts" not in _chrun:
        fail("bins.yml: the post-restore step must `sudo chown -R 0:0` both /tmp/bstwork/cache/sources and /tmp/bstartifacts")
except ValueError:
    fail("bins.yml: the step `Hand the restored caches to root` is missing")
print("ok cache ownership: safe.directory env and the post-restore chown")

# Dependabot: only the github-actions ecosystem, into testing, one group
_dp = yaml.safe_load((root / ".github/dependabot.yml").read_text())
_upd = _dp.get("updates", [])
if _dp.get("version") != 2 or [u.get("package-ecosystem") for u in _upd] != ["github-actions"]:
    fail(".github/dependabot.yml: version 2 and exactly one update entry, the github-actions ecosystem")
elif _upd[0].get("target-branch") != "testing" or not _upd[0].get("groups"):
    fail(".github/dependabot.yml: target-branch must be testing and a group must exist")
else:
    print("ok dependabot: github-actions only, target testing, grouped")

# the bst2 image is pinned by digest wherever a script defaults to it (it must not float on :latest)
for _sh in ("local-build.sh", "track.sh"):
    _m = re.search(r'image="\$\{BST2_IMAGE:-([^}]*)\}"', (root / "bins/bst" / _sh).read_text())
    if not _m or not re.search(r"/bst2@sha256:[0-9a-f]{64}$", _m.group(1)):
        fail(f"bins/bst/{_sh}: the default bst2 image must carry an @sha256:<64 hex> digest")
print("ok bst2 image pinned by digest")

# bins/bst/install-local.sh: installs a LOCAL build under a prefix (extest only), no network, no podman, no sudo here (SUDO= bypasses it)
_il = root / "bins/bst/install-local.sh"
if not _il.is_file() or not os.access(_il, os.X_OK):
    fail("bins/bst/install-local.sh must exist and be executable")
else:
    _ils = _il.read_text()
    for _need in ("set -euo pipefail", 'SUDO-sudo', "local-build.sh", "--from-out", "--verify", "--remove", "--dry-run", "do_install", "do_remove", "/6000", "not relocatable"):
        if _need not in _ils:
            fail(f"bins/bst/install-local.sh lacks {_need}")
    if "install-local.sh" not in (root / "CLAUDE.md").read_text():
        fail("CLAUDE.md must document bins/bst/install-local.sh")
    with tempfile.TemporaryDirectory() as _t:
        _t = pathlib.Path(_t)
        _o = _t / "out"
        for _f in ("lib64/libextest.so", "lib/x86_64-linux-gnu/libextest.so"):
            (_o / _f).parent.mkdir(parents=True, exist_ok=True)
            (_o / _f).write_bytes(b"\x7fELFfake")
            (_o / _f).chmod(0o755)
        (_o / "LICENSES").mkdir()
        (_o / "LICENSES/extest-LICENSE").write_text("MIT License\n")
        (_o / "SOURCE").write_text("src\n")
        (_o / "BUILDINFO").write_text("info\n")
        _env = {"PATH": "/usr/bin:/bin", "SUDO": "", "HOME": str(_t / "home"), "XDG_CACHE_HOME": str(_t / "cache")}

        def _il_run(*a, env=None):
            return subprocess.run(["bash", str(_il), *a], capture_output=True, text=True, env=env or _env)

        def _il_ok(_what, _r, _want_rc):
            if (_r.returncode == 0) != (_want_rc == 0):
                fail(f"install-local.sh {_what}: exit {_r.returncode}, expected {'0' if _want_rc == 0 else 'non-zero'}: {_r.stdout} {_r.stderr}")
        _pre = _t / "prefix"
        _dest = _pre / "lib/extest"
        # dry run: prints the plan, builds nothing, writes nothing
        _r = _il_run("extest", "--prefix", str(_pre), "--dry-run")
        _il_ok("--dry-run", _r, 0)
        for _need in ("+ ", "local-build.sh", str(_t / "cache/bins-local/extest/work"), f"{_dest}/lib64/libextest.so", f"{_dest}/lib/x86_64-linux-gnu/libextest.so", f"{_dest}/SHA256SUMS", "do_install"):
            if _need not in _r.stdout:
                fail(f"install-local.sh --dry-run output lacks {_need!r}: {_r.stdout}")
        if _pre.exists() or (_t / "cache").exists():
            fail("install-local.sh --dry-run must change nothing")
        # real install from a fake output tree, then verify, tamper, reinstall, remove
        _il_ok("install", _il_run("extest", "--prefix", str(_pre), "--from-out", str(_o)), 0)
        _il_ok("second install (idempotent)", _il_run("extest", "--prefix", str(_pre), "--from-out", str(_o)), 0)
        if sorted(x.name for x in (_pre / "lib").iterdir()) != ["extest"]:
            fail("install-local.sh left a temp or old directory beside the component dir")
        if oct((_dest / "lib64/libextest.so").stat().st_mode & 0o7777) != "0o755" or oct((_dest / "SOURCE").stat().st_mode & 0o7777) != "0o644":
            fail("install-local.sh: modes must be 0755 for the libraries and 0644 for SOURCE")
        if (_dest / "lib64/libextest.so").read_bytes() != b"\x7fELFfake" or not (_dest / "LICENSES/extest-LICENSE").is_file():
            fail("install-local.sh: installed content or LICENSES differ from the output")
        _sums = (_dest / "SHA256SUMS").read_text()
        if "lib64/libextest.so" not in _sums or "SHA256SUMS" in _sums or " /" in _sums:
            fail(f"install-local.sh: SHA256SUMS must list every file with relative paths and not itself: {_sums}")
        _il_ok("--verify", _il_run("extest", "--prefix", str(_pre), "--verify"), 0)
        (_dest / "extra").write_text("x")
        _il_ok("--verify with an extra file", _il_run("extest", "--prefix", str(_pre), "--verify"), 1)
        (_dest / "extra").unlink()
        (_dest / "SOURCE").write_text("changed\n")
        _il_ok("--verify after a modified file", _il_run("extest", "--prefix", str(_pre), "--verify"), 1)
        (_dest / "SOURCE").unlink()
        _il_ok("--verify with a missing file", _il_run("extest", "--prefix", str(_pre), "--verify"), 1)
        _keep = _pre / "lib/other"
        _keep.mkdir()
        _il_ok("--remove", _il_run("extest", "--prefix", str(_pre), "--remove"), 0)
        if _dest.exists() or not _keep.is_dir():
            fail("install-local.sh --remove must delete only <prefix>/lib/<component>")
        # refusals
        _bad = (("an unknown component", ["nosuch", "--prefix", str(_pre)]), ("a name outside the pattern", ["Ex/../x", "--prefix", str(_pre)]),
                ("a component that is not relocatable", ["gamemode", "--prefix", str(_pre)]), ("pcp", ["pcp", "--prefix", str(_pre)]),
                ("prefix /", ["extest", "--prefix", "/", "--from-out", str(_o)]), ("an empty prefix", ["extest", "--prefix", "", "--from-out", str(_o)]),
                ("a relative prefix", ["extest", "--prefix", "rel/x", "--from-out", str(_o)]), ("a prefix with ..", ["extest", "--prefix", f"{_pre}/../x", "--from-out", str(_o)]),
                ("a prefix with whitespace", ["extest", "--prefix", f"{_pre} x", "--from-out", str(_o)]),
                ("--remove with prefix /", ["extest", "--prefix", "/", "--remove"]), ("--remove with a bad component", ["gamemode", "--prefix", str(_pre), "--remove"]))
        for _what, _a in _bad:
            _il_ok(_what, _il_run(*_a), 1)
        if (_t / "x").exists():
            fail("install-local.sh must not write for a refused prefix")
        # --remove never follows a symlinked component dir
        _vic = _t / "victim"
        _vic.mkdir(); (_vic / "keep").write_text("k")
        _dest.symlink_to(_vic)
        _il_ok("--remove of a symlink", _il_run("extest", "--prefix", str(_pre), "--remove"), 1)
        _il_ok("install over a symlink", _il_run("extest", "--prefix", str(_pre), "--from-out", str(_o)), 1)
        if not (_vic / "keep").is_file():
            fail("install-local.sh must not touch the target of a symlinked component dir")
        _dest.unlink()
        # setuid or symlink in the input, and a missing file
        _lib = _o / "lib64/libextest.so"
        _lib.chmod(0o4755)
        _il_ok("a setuid input", _il_run("extest", "--prefix", str(_pre), "--from-out", str(_o)), 1)
        _lib.chmod(0o755)
        (_o / "LICENSES/link").symlink_to("/etc/passwd")
        _il_ok("a symlink in the input", _il_run("extest", "--prefix", str(_pre), "--from-out", str(_o)), 1)
        (_o / "LICENSES/link").unlink()
        (_o / "SOURCE").unlink()
        _il_ok("an input without SOURCE", _il_run("extest", "--prefix", str(_pre), "--from-out", str(_o)), 1)
        if _dest.exists():
            fail("install-local.sh must write nothing when the input is refused")
    _r = subprocess.run(["bash", "-n", str(_il)], capture_output=True, text=True)
    if _r.returncode:
        fail(f"bins/bst/install-local.sh: bash -n: {_r.stderr}")
print("ok bins/bst/install-local.sh: dry run, install, verify, remove, refusals")

sys.exit(1 if errors else 0)

