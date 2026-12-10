kind: manual

# libextest.so (x86_64 only; Supreeeme/extest, built from OUR fork redcodeworks/extest pinned by commit, a plain mirror with no patches): an LD_PRELOAD library that makes Steam Input work
# under Wayland. The library is installed as lib64/libextest.so and, as the same file, as lib/x86_64-linux-gnu/libextest.so (Dakota's dynamic loader $LIB is lib/x86_64-linux-gnu, so
# LD_PRELOAD=<dir>/$LIB/libextest.so finds it). There is no 32-bit build (Steam's client is 64-bit, Kevin 2026-12-09). Upstream's .cargo/config.toml defaults to i686, so the target is named.
# The crates come from the `cargo` source (it vendors every crate of the Cargo.lock into ./crates and writes .cargo/config, which replaces crates.io by that directory); the build is offline.
# Fill `ref:` with bins/bst/track.sh extest (it runs `bst source track` in the bst2 container);

build-depends:
- dakota.bst:freedesktop-sdk.bst:components/rust.bst
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-make.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

config:
  build-commands:
  - |
    export CARGO_HOME="$PWD/.cargo-home"
    cargo build --release --frozen --offline --target x86_64-unknown-linux-gnu

  install-commands:
  - |
    lib=target/x86_64-unknown-linux-gnu/release/libextest.so
    install -D -m 0755 "${lib}" "%{install-root}/lib64/libextest.so"
    install -D -m 0755 "${lib}" "%{install-root}/lib/x86_64-linux-gnu/libextest.so"
    install -D -m 0644 LICENSE "%{install-root}/usr/share/dakota-bins/extest-record/LICENSE"

sources:
- kind: git
  url: github:redcodeworks/extest.git
  # bins/extest/upstream.env holds the same pin and tests/check.py compares them
  ref: cb77cd4f80f83393a24bae17dd975e14fa6eb1b2
# must stay AFTER the source that stages Cargo.lock
- kind: cargo
  ref: []
