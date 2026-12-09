# CLAUDE.md

Project memory for Claude sessions in this repo (`redcodeworks/dakota-layers`, public). The repo's agent (`dakota-layers-project` in the hub) is the
only writer; keep this file factual and current, and put nothing secret in it. `README.md` is the human front page: no internals there.

## What this is
Kevin's local layer on Bluefin Dakota: a derived bootc image `FROM ghcr.io/projectbluefin/dakota:stable` that only ADDS FILES (no packages: Dakota
is GNOME OS / BuildStream based, has no rpm or dnf, and may have no shell, so the Dakota stage of the Containerfile has no `RUN`). Published as
`ghcr.io/redcodeworks/dakota-layers` (`testing`, `latest`, date tags), cosign-signed. nox (Kevin's machine) boots it.

## Layout
- `Containerfile`: stages `base` (Dakota), `binaries` (the octarine-bins pin `BINS_*`, by digest), `policy` (python:3-alpine builds the signature policy),
  `scx` (debian:stable-slim with bash: installs the schedulers and generates registry, drop-ins and polkit rule into `/out`), final Dakota stage with only `COPY`.
- `kargs.d/`: bootc kernel-argument drop-ins (`20-amd.toml`: `iommu=pt`, `amdgpu.ppfeaturemask=0xfff7ffff`; `99-nox-test.toml`: canary `nox.layer_test=1`).
- `sysctl.d/70-dakota-layers.conf` (BBR, tcp_mtu_probing, IPv6 temp addresses, overcommit 1, sysrq 1) and `limits.d/memlock.conf` (wheel, about 2 GiB).
  Deliberately not set: `kernel.yama.ptrace_scope` (no Yama in Dakota's kernel), `fs.inotify.max_user_watches` (Dakota's is higher).
- `scx/`: `scx@.service`, `libexec/scx-*` helpers (installed to `/usr/libexec/dakota-layers/`), the preset (disable) and the polkit rule template; ported from octarine-os.
  Image paths: `/usr/bin/scx_*`, `/usr/share/dakota-layers/{schedulers.tsv,schedulers.d}`, `/usr/share/polkit-1/rules.d/50-dakota-layers-scx.rules`,
  `/usr/share/licenses/dakota-layers-scx/`; state later in `/var/lib/dakota-layers`, `/run/dakota-layers`.
- `scripts/`: `add-policy-rule.py` (adds the `sigstoreSigned` rule for this repo's own registry path to Dakota's `policy.json`), `install-scx.sh`, `gen-schedulers.sh`.
- `registries.d/`: sigstore attachments for `ghcr.io/redcodeworks`. `cosign.pub`: public key of the main image. `keys/octarine-bins.pub`: octarine-bins' public key.
- `bins/`: the dakota-bins build (see below). `builder/Containerfile`: the dakota-builder image (below). `tests/check.py` (fast checks, `python3 -I tests/check.py`), `tests/check_scx_tree.py` (checks of a tree of scx files,
  constant `DAKOTA_GLIBC_MAX = (2, 44)`), `tests/fixtures/`.

## Git flow
- Feature branches (`feat/`, `fix/`) go by pull request into `testing`; a push to `testing` builds, pushes and signs `:testing`; a promotion PR from `testing` into `main`
  promotes the signed image to `latest`. Rulesets: `testing` needs checks `test` and `secrets`; `main` needs the PR, squash/merge as set by the hub, checks `require-testing-branch`,
  `test`, `secrets` and the build check, no bypass. The agent never pushes to `testing` or `main`, never merges, never force-pushes.
- Queued work is ONE STACK (hub playbook rules 7 and 8): one branch and one PR per layer, appended with `POST /repos/redcodeworks/dakota-layers/stacks/{n}/add`
  (header `X-GitHub-Api-Version: 2026-03-10`); never a second independent PR next to an open stack. GitHub rebases upper branches after a lower layer merges: `git fetch`
  and reset to `origin/<branch>` before touching a stack branch. The hub merges dev branches and stacks and opens or amends the promotion PR with `scripts/promote.sh`; Kevin merges promotion PRs.
- PR titles are one line, at most 140 characters; detail goes in the body. The agent ends its turn at the push; the hub's `ci-watch` relays failures.

## Workflows (`.github/workflows/`)
- `test.yml` (PRs into testing and main): jobs `test` (tests/check.py, cosign verify of the octarine-bins pin, build of the `scx` stage and `check_scx_tree.py`) and `secrets` (gitleaks).
- `require-testing-branch.yml` (PRs into main): job `require-testing-branch`: the head must be `testing` of this repo AND `:testing` must carry the revision label equal to the PR head SHA
  and verify with `cosign.pub` (fails at once with "testing build of <sha> is not finished or not signed yet"; re-run the check after the testing build is done).
- `build.yml`: push to `testing` builds, pushes `testing` and `testing-<date>` and signs (job `Sign image`, environment `signing`); push to `main` (the merged promotion) promotes the
  signed testing image whose revision label is the testing head to `latest` and the date tag, and rebuilds only if there is none; the daily 10:05 UTC schedule (main) and dispatch rebuild
  and sign. Jobs `promote`, `build` (`Build and push image`), `sign`. Lesson: a job behind a skipped upstream job needs `!cancelled() && needs.<job>.result == 'success'`; tests/check.py asserts it for `sign`.
- `bins.yml`: the dakota-bins pipeline (below).

## Signing
`cosign.pub` is committed; the private key is the `SIGNING_SECRET` secret of the `signing` environment (limited to main and testing); `BINS_SIGNING_SECRET` is the key of dakota-bins.
Flags: `cosign sign -y --new-bundle-format=false --use-signing-config=false --key env://COSIGN_PRIVATE_KEY` (old bundle format so bootc verifies). The image's own repository gets a `sigstoreSigned`
rule in `/etc/containers/policy.json` through `scripts/add-policy-rule.py` (keep that stage working). `cosign.key` and any `*.key` are git-ignored: NEVER read, print, copy or commit a key, and never change the `signing`
environment or secrets (the hub does).

## Verified facts
- bootc honours `kargs.d` of a derived image on Dakota's composefs backend (`nox.layer_test=1` appeared in `/proc/cmdline` on 2026-12-09). The real file format is top-level `kargs = ["a=b"]`, NOT `[kargs] append`.
  `99-nox-test.toml` is a canary: keep it.
- The base tag is `dakota:stable`; there is no `:latest` upstream. After a switch the origin stays `ostree-unverified-image:`; `bootc switch` refuses the same fs-verity target.
- Dakota: no rpm/dnf, glibc 2.44 (Dakota 20261207), composefs, `lockdown=integrity` in the image kargs, freedesktop-sdk 26.08 as base runtime.
- Dakota had cubic congestion control, `CONFIG_TCP_CONG_BBR=m`, sysrq 16, overcommit 0 before this layer.
- The freedesktop SDK image `ghcr.io/flathub-infra/flatpak-github-actions:freedesktop-26.08` works as a build root: its `/` is the SDK 26.08; `flatpak run` (bwrap) is refused in `podman build`, `flatpak install` works.

## Unverified (only a boot or a CI run proves it)
BBR autoload when sysctl sets it (module); the schedulers loading on Dakota's kernel (`CONFIG_SCHED_CLASS_EXT`, `/sys/kernel/sched_ext`, API version, `/usr/lib/modules/<release>/config` for libbpf);
memlock through the PAM stack of graphical sessions; whether `/usr/bin/{unshare,mount,env,sh}` exist as `scx-run` expects; the dakota-bins build pieces listed in PR #12 (whether the SDK's clang can build scx's BPF code).

## bins/ (dakota-bins)
Separate signed files-only image `ghcr.io/redcodeworks/dakota-bins` (own key: public `bins/dakota-bins.pub`, secret `BINS_SIGNING_SECRET`), same layout as octarine-bins (`/COMPONENTS`, `/scx`, `/extest`, LICENSES,
SOURCE, BUILDINFO), so `scripts/install-scx.sh` works on both. Components v1: scx and extest (not Ghostty, not gamemode yet). extest is x86_64 only: `libextest.so` at `/extest/lib64/` and the same file at `/extest/lib/x86_64-linux-gnu/` (Dakota's loader `$LIB`); 32-bit was dropped on 2026-12-09 because Steam's client is 64-bit, so the i386 SDK extensions are not installed. `bins/Containerfile` has one stage per component on the SDK builder
(pinned by digest in `bins/builder.env`, with `MAX_GLIBC=2.44`); `bins/Containerfile.image` is the final FROM scratch image; `bins/lib/*.sh`, `bins/<component>/{build.sh,upstream.env}` come from octarine-bins.
Pipeline in `bins.yml`: `plan` (matrix from `components.tsv`, skip when the `inputs-<hash>` tag is the signed `testing`), `build` matrix (one job per component, artifacts), `assemble` (checks, push on testing),
`sign`, `promote` (main retags `latest`), aggregate `bins` (`if: always()`, not in any ruleset). PRs build and assemble without push or sign. The package is private after the first push: Kevin makes it public.
The main image still consumes octarine-bins; swapping its pin to dakota-bins is a later layer once a first `:testing` dakota-bins exists.

**Why not the SDK's clang:** the freedesktop SDK clang (extension llvm22/llvm23) has NO BPF target (`clang --print-targets` lists amdgpu, arm, mips, nvptx, wasm, x86, no bpf), and scx's build needs one. The `scx` stage therefore installs a pinned official LLVM release tarball (`LLVM_VERSION`, `LLVM_URL`, `LLVM_SHA256` in `bins/builder.env`, script `bins/lib/install-llvm-bpf.sh`, sha256 verified before extracting, into `/opt/llvm-bpf`), sets `BPF_CLANG` and asserts with `bins/scx/check-bpf-clang.sh` (bpf target, `-mllvm -disable-ldsx`, `-disable-gotox` for clang >= 22). It is a build tool only, nothing of LLVM ships. scx's flags are written for clang 22+, so keep LLVM_VERSION >= 22 (tests/check.py asserts it). Bump: take a release of llvm/llvm-project, its `LLVM-<version>-Linux-X64.tar.xz` asset and the digest from `gh api repos/llvm/llvm-project/releases/tags/llvmorg-<version>`. Moving this install into the dakota-builder image is a later layer.

## builder/ (dakota-builder)
`ghcr.io/redcodeworks/dakota-builder`: the digest-pinned freedesktop SDK 26.08 base (`BUILDER` in `bins/builder.env`) plus the extensions rust-stable and llvm23 (the i386 ones were dropped on 2026-12-09 with 32-bit), installed ONCE
with `flatpak install` (the `//26.08` refs float, so doing it in every job would break "builds only when pins change"); the exact refs and commits are in `/usr/share/dakota-builder/extensions.txt` and an OCI label.
`.github/workflows/builder.yml`: PRs build without push; testing pushes that change `builder/**` or `bins/builder.env` push `<date>-<sha>`, then `sign` (environment `signing`, `BINS_SIGNING_SECRET`,
`bins/dakota-bins.pub`) signs and moves `:testing`; dispatch always builds; no cron. The matrix builds of `bins/Containerfile` still install the extensions themselves: switching them to this image by digest
(plus a cosign verify in CI) is a later layer once a first `:testing` exists. Private package after the first push until Kevin makes it public.
