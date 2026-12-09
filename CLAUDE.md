# CLAUDE.md

Project memory for Claude sessions in this repo (`redcodeworks/dakota-layers`, public). The repo's agent (`dakota-layers-project` in the hub) is the
only writer; keep this file factual and current, and put nothing secret in it. `README.md` is the human front page: no internals there.

## What this is
Kevin's local layer on Bluefin Dakota: a derived bootc image `FROM ghcr.io/projectbluefin/dakota:stable` that only ADDS FILES (no packages: Dakota
is GNOME OS / BuildStream based, has no rpm or dnf, and may have no shell, so the Dakota stage of the Containerfile has no `RUN`). Published as
`ghcr.io/redcodeworks/dakota-layers` (`testing`, `latest`, date tags), cosign-signed. nox (Kevin's machine) boots it.

## Layout
- `Containerfile`: stages `base` (Dakota), `binaries` (the dakota-bins pin `BINS_*`, by digest), `policy` (python:3-alpine builds the signature policy),
  `scx` (debian:stable-slim with bash: installs the schedulers and generates registry, drop-ins and polkit rule into `/out`), the `scx` stage also installs extest (`scripts/install-extest.sh`); final Dakota stage with only `COPY`.
- `system_files/`: everything that lands in the main image as a plain file, mirroring `/` (copied by ONE `COPY system_files/ /` in the Dakota stage, before the scx and policy copies):
  `usr/lib/bootc/kargs.d/` (bootc kernel-argument drop-ins: `20-amd.toml`: `iommu=pt`, `amdgpu.ppfeaturemask=0xfff7ffff`; `99-nox-test.toml`: canary `nox.layer_test=1`),
  `usr/lib/sysctl.d/70-dakota-layers.conf` (BBR, tcp_mtu_probing, IPv6 temp addresses, overcommit 1, sysrq 1), `etc/security/limits.d/memlock.conf` (wheel, about 2 GiB) and
  `etc/containers/registries.d/redcodeworks-dakota-layers.yaml` (sigstore attachments for `ghcr.io/redcodeworks`). Deliberately not set: `kernel.yama.ptrace_scope` (no Yama in Dakota's kernel),
  `fs.inotify.max_user_watches` (Dakota's is higher).
  **To add a karg, sysctl or limits file:** drop it into the matching directory of `system_files/` (no Containerfile change); `tests/check.py` validates the formats and that every file lands under `/usr` or `/etc`.
  Not in `system_files/`: `cosign.pub` (own COPY to `/etc/pki/containers/redcodeworks-dakota-layers.pub`) and `policy.json` (built by the `policy` stage, copied last).
- `scx/`: `scx@.service`, `libexec/scx-*` helpers (installed to `/usr/libexec/dakota-layers/`), the preset (disable) and the polkit rule template; ported from octarine-os.
  Image paths: `/usr/bin/scx_*`, `/usr/share/dakota-layers/{schedulers.tsv,schedulers.d}`, `/usr/share/polkit-1/rules.d/50-dakota-layers-scx.rules`,
  `/usr/share/licenses/dakota-layers-scx/`; state later in `/var/lib/dakota-layers`, `/run/dakota-layers`.
- `scripts/`: `add-policy-rule.py` (adds the `sigstoreSigned` rule for this repo's own registry path to Dakota's `policy.json`), `install-scx.sh`, `gen-schedulers.sh`.
- `cosign.pub`: public key of the main image.
- `bins/`: the dakota-bins build (see below). `builder/Containerfile`: the dakota-builder image (below). `tests/check.py` (fast checks, `python3 -I tests/check.py`), `tests/fixtures/`.

## Git flow
- Feature branches (`feat/`, `fix/`) go by pull request into `testing`; a push to `testing` builds, pushes and signs `:testing`; a promotion PR from `testing` into `main`
  promotes the signed image to `latest`. Rulesets: `testing` needs checks `test` and `secrets`; `main` needs the PR, squash/merge as set by the hub, checks `require-testing-branch`, `Build and push image`, `Sign image`,
  `test`, `secrets` and the build check, no bypass. The agent never pushes to `testing` or `main`, never merges, never force-pushes.
- Queued work is ONE STACK (hub playbook rules 7 and 8): one branch and one PR per layer, appended with `POST /repos/redcodeworks/dakota-layers/stacks/{n}/add`
  (header `X-GitHub-Api-Version: 2026-03-10`); never a second independent PR next to an open stack. GitHub rebases upper branches after a lower layer merges: `git fetch`
  and reset to `origin/<branch>` before touching a stack branch. The hub merges dev branches and stacks and opens or amends the promotion PR with `scripts/promote.sh`; Kevin merges promotion PRs.
- **No builds on dev branches** (Kevin, 2026-12-09): dev branches (PRs into `testing`) get only simple checks (`test.yml`: syntax, format and pin checks, the secret scan); the build runs on `testing`, the promoted image on `main`. `bins.yml`, `builder.yml` and `build.yml` have no `pull_request` trigger (tests/check.py asserts it); reason: every push to a dev branch used to start 10-15 minute builds that piled up. Build failures of the bins and the builder are therefore found on `testing` and fixed there by a follow-up PR.
- PR titles are one line, at most 140 characters; detail goes in the body. The agent ends its turn at the push; the hub's `ci-watch` relays failures.

## Workflows (`.github/workflows/`)
- `test.yml` (PRs into testing and main): jobs `test` (tests/check.py and the cosign verifies of the dakota-bins pin and of the dakota-builder digest; no image build at all, asserted by tests/check.py) and `secrets` (gitleaks).
- `require-testing-branch.yml` (PRs into main): job `require-testing-branch` only checks that the PR head is the `testing` branch of this repo (like octarine-os). The wait for the testing build is the `main` ruleset's job: it requires the push-build checks `Build and push image` and `Sign image` on the head commit (the testing tip), produced by `build.yml`; the earlier gate that read `:testing` itself failed prematurely on every push to testing. `build.yml` must stay unfiltered and keep these two job names (the ruleset requires them; tests/check.py asserts both).
- `build.yml`: push to `testing` builds, pushes `testing` and `testing-<date>` and signs (job `Sign image`, environment `signing`); push to `main` (the merged promotion) promotes the
  signed testing image whose revision label is the testing head to `latest` and the date tag, and rebuilds only if there is none; the daily 10:05 UTC schedule (main) and dispatch rebuild
  and sign. Jobs `promote`, `build` (`Build and push image`), `sign`. Lesson: a job behind a skipped upstream job needs `!cancelled() && needs.<job>.result == 'success'`; tests/check.py asserts it for `sign`.
- `tests/check.py` statically checks every Containerfile (each `FROM` and `--from` names an earlier stage, no stage twice, the root one has base, binaries, policy, scx), after PR #23 lost `FROM ${BASE} AS base` and broke the build.
- The production build in `build.yml` does NOT test what it built (Kevin, 2026-12-09, no one-off tests in the production build): it no longer asserts the kargs, the signature-policy rule, the revision label, the `system_files` contents, extest or the scx tree in the built image; the sources are checked on PRs by `test.yml`/`tests/check.py`. The `Promote image` job still reads the revision label and falls back to a rebuild when it is missing.
- `bins.yml`: the dakota-bins pipeline (below). `builder.yml`: the dakota-builder image. Neither has a `pull_request` trigger.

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
- The freedesktop SDK image (`ghcr.io/flathub-infra/flatpak-github-actions:freedesktop-26.08`) was tried as the bins builder and dropped: `flatpak run` (bwrap) is refused in `podman build`, and its clang (llvm22/llvm23 extensions) has no BPF target.

## Unverified (only a boot or a CI run proves it)
BBR autoload when sysctl sets it (module); the schedulers loading on Dakota's kernel (`CONFIG_SCHED_CLASS_EXT`, `/sys/kernel/sched_ext`, API version, `/usr/lib/modules/<release>/config` for libbpf);
memlock through the PAM stack of graphical sessions; whether `/usr/bin/{unshare,mount,env,sh}` exist as `scx-run` expects; the dakota-bins build pieces listed in PR #12 (clang-22 from Ubuntu universe with the bpf target, scx building, every shared library existing in Dakota).

## bins/ (dakota-bins)
Separate signed files-only image `ghcr.io/redcodeworks/dakota-bins` (own key: public `bins/dakota-bins.pub`, secret `BINS_SIGNING_SECRET`), same layout as octarine-bins (`/COMPONENTS`, `/scx`, `/extest`, LICENSES,
SOURCE, BUILDINFO), so `scripts/install-scx.sh` works on both. Components v1: scx and extest (not Ghostty, not gamemode yet). extest is x86_64 only: `libextest.so` at `/extest/lib64/` and the same file at `/extest/lib/x86_64-linux-gnu/` (Dakota's loader `$LIB`); 32-bit was dropped on 2026-12-09 because Steam's client is 64-bit, so the i386 SDK extensions are not installed. `bins/Containerfile` has one stage per component on the SDK builder
(pinned by digest in `bins/builder.env` (dakota-builder)); `bins/Containerfile.image` is the final FROM scratch image; `bins/lib/*.sh`, `bins/<component>/{build.sh,upstream.env}` come from octarine-bins.
Pipeline in `bins.yml`: `plan` (matrix from `components.tsv`, skip when the `inputs-<hash>` tag is the signed `testing`), `build` matrix (one job per component, artifacts), `assemble` (checks, push on testing),
`sign`, `promote` (main retags `latest`), aggregate `bins` (`if: always()`, not in any ruleset). The pipeline runs on `testing` only (no PR builds). The package is private after the first push: Kevin makes it public.
**Where the main image's binaries come from:** the `BINS_*` pin of the Containerfile is `ghcr.io/redcodeworks/dakota-bins:<tag>@sha256:<digest>` (tag for humans), verified in `build.yml` and `test.yml` with `cosign verify --key bins/dakota-bins.pub` before use. The `scx` stage bind-mounts it and runs `install-scx.sh`, `install-extest.sh` and `gen-schedulers.sh` into `/out`, then one `COPY --from=scx /out/ /`. extest is installed but NOT enabled or preloaded: `/usr/lib/extest/lib64/libextest.so` and `/usr/lib/extest/lib/x86_64-linux-gnu/libextest.so` (mode 0755, the same file; users point `LD_PRELOAD` at `.../$LIB/libextest.so`), licenses and SOURCE in `/usr/share/licenses/dakota-layers-extest/`. The octarine-bins dependency and the `keys/` directory (octarine-bins' public key) were removed on 2026-12-09.
**Bump the pin:** a `bins/` change merges to testing, `bins.yml` pushes and signs a new `dakota-bins:testing`, a follow-up PR sets `BINS_TAG` and `BINS_DIGEST` in the Containerfile to the new `<date>-<sha>` tag and digest (the hub resolves them for the agent); main promotes the resulting image.

**Builder (Ubuntu 26.04 baked into dakota-builder, Kevin 2026-12-09):** every component builds on the published, signed `ghcr.io/redcodeworks/dakota-builder`, pinned by digest as `BUILDER=...:<tag>@sha256:<digest>` in `bins/builder.env` (the tag is for humans; `bins.yml` and `test.yml` verify the digest with `cosign verify --key bins/dakota-bins.pub` before use; the package is public, so pulls need no login). The `toolchain` stage of `bins/Containerfile` is just `FROM ${BUILDER}`: it prints `/usr/share/dakota-builder/packages.txt` (the record only, no assertion). The builder is Ubuntu 26.04 (index digest `BUILDER_BASE` in `builder/base.env`; re-resolve with `skopeo inspect --raw docker://docker.io/library/ubuntu:26.04 | sha256sum`) with the apt packages of `bins/toolchain-packages.txt` (clang-22, llvm-22, libbpf-dev, rustc/cargo, bpftool, cmake, pahole, ...). Why Ubuntu: the freedesktop SDK's clang has NO BPF target (`clang --print-targets` lists amdgpu, arm, mips, nvptx, wasm, x86), and scx documents Ubuntu 26.04+ for source builds (its CI uses clang-22 there). glibc 2.43 is below Dakota's 2.44, so the binaries run on Dakota. apt is NOT hermetic: the digest-pinned base plus the versions recorded in the builder (`packages.txt`) is the contract; no apt snapshot service is used. `BPF_CLANG=clang-22`, asserted by `bins/scx/check-bpf-clang.sh` (bpf target, `-mllvm -disable-ldsx`, `-disable-gotox` for clang >= 22). **What the bins build still asserts:** the BPF clang (`check-bpf-clang.sh`) and, in the `assemble` job, the real-ABI run: `ldd` of every scx binary and `libextest.so`, plus `--version` of one scheduler, inside `ghcr.io/projectbluefin/dakota:stable` (any `not found` fails; it also surfaces glibc symbol mismatches; a BPF load is not possible in a container). **Removed by decision (Kevin, 2026-12-09, no one-off tests):** the rustc >= 1.91 floor, the max-GLIBC check (`check-glibc.sh`, `MAX_GLIBC`), the layout/ELF/`cmp` checks and the installer dry run on the assembled tree (`tests/check_scx_tree.py` is deleted), and the smoke test, ELF-class and unresolved-library checks of `bins/lib/stage.sh` (it only stages files and records BUILDINFO, SOURCE and LICENSES). scx stays at the tag in `bins/scx/upstream.env`. The bins plan hash (`inputs-<hash>`) covers `bins/` except `toolchain-packages.txt`, so a new BUILDER digest rebuilds the bins.
**Bump procedure (two steps in sequence):** (1) change `bins/toolchain-packages.txt` or `builder/base.env`: after the PR merges into testing `builder.yml` builds, pushes and signs a new `dakota-builder:testing`. (2) A follow-up PR sets `BUILDER` in `bins/builder.env` to the new `<date>-<sha>` tag and digest (read both with `skopeo inspect docker://ghcr.io/redcodeworks/dakota-builder:testing`; the hub resolves them for the agent); that rebuilds the bins.

## builder/ (dakota-builder)
`ghcr.io/redcodeworks/dakota-builder`: the same Ubuntu 26.04 base (digest `BUILDER_BASE` in `builder/base.env`) with the same apt toolchain (`bins/toolchain-packages.txt`) baked in, so the toolchain exists once as a published, signed image; the installed package versions
and the rustc, cargo, clang-22 and bpftool versions are in `/usr/share/dakota-builder/packages.txt` and in the label `io.redcodeworks.dakota-builder.packages`. The builder build does not test the toolchain it bakes in; the BPF compile is asserted by `bins/scx/check-bpf-clang.sh` in the bins build.
`.github/workflows/builder.yml`: no PR builds; testing pushes that change `builder/**` (including `builder/base.env`) or `bins/toolchain-packages.txt` push `<date>-<sha>`, then `sign` (environment `signing`, `BINS_SIGNING_SECRET`, `bins/dakota-bins.pub`) signs and moves `:testing`; dispatch always builds; no cron.
The matrix builds of `bins/Containerfile` use this image by digest (see above). Private package after the first push until Kevin makes it public.

## Path filters (Kevin, 2026-12-09)
A workflow runs only when files of its own directory change: `bins.yml` on `bins/**` and itself, `builder.yml` on `builder/**`, `bins/toolchain-packages.txt` and itself (on `push` only: neither has a `pull_request` trigger; `workflow_dispatch` is unfiltered and always builds). The `plan` job and the inputs hash stay as the second safety net. NEVER filter `build.yml` (it must build on every push to testing: the promotion gate and `Promote image` need a `:testing` whose revision label equals the testing head, so a README-only merge would be unpromotable), `test.yml` (`test` and `secrets` are required checks) or `require-testing-branch.yml`; tests/check.py asserts this. Do NOT add `bins` (the aggregate job) or the builder's checks as required checks of a ruleset while these workflows are path-filtered: they would not report on PRs that do not touch their directory; to require them the filter must come out and the plan job does the skipping. The `promote` job of `bins.yml` (push to main): the merge commit of a promotion PR lists the files the promotion changed, so the push matches when it changed `bins/`; a promotion that changed nothing under `bins/` simply does not run the bins promotion (`latest` stays where it was).
