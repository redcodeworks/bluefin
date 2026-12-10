kind: manual

# niri v26.04 (niri-wm/niri, GPL-3.0-or-later): the compositor and its session files. Rust, default features (dbus, systemd, xdp-gnome-screencast: pipewire). SPIKE (Kevin 2026-12-10): a
# separate component, removable with one `git revert`.
# CRATES: the `cargo` source vendors the 476 crates.io packages of Cargo.lock into ./crates (ref filled by bins/bst/track.sh niri). The lock has TWO more packages from ONE git dependency,
# smithay and smithay-drm-extras at rev ff5fa7df392cecfba049ffed55cdaa4e98a8e7ef (Smithay/smithay, MIT), which the cargo source cannot fetch (it would download the crates.io RELEASES of the same
# name and version, i.e. different code): track.sh removes those two entries from the ref (marker below), a `git` source stages the pinned smithay checkout, and the build puts it into ./crates in
# `cargo vendor` form (a directory per package, a .cargo-checksum.json without files) and tells cargo, through $CARGO_HOME/config.toml, that the git source is replaced by the vendored directory.
# git-crates: smithay smithay-drm-extras
# System libraries (Dakota's own sonames): libinput, libdisplay-info, libseat, libxkbcommon, pipewire, pango, cairo, glib, libdrm, libgbm (mesa), libudev (systemd-libs), wayland, libglvnd (EGL),
# libclang for bindgen (llvm). Element names are untested until the first replay.

build-depends:
- dakota.bst:freedesktop-sdk.bst:components/rust.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst
- dakota.bst:freedesktop-sdk.bst:components/llvm.bst
- dakota.bst:freedesktop-sdk.bst:components/rust-bindgen.bst
- dakota.bst:freedesktop-sdk.bst:components/mesa-headers.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- dakota.bst:freedesktop-sdk.bst:components/libinput.bst
- dakota.bst:freedesktop-sdk.bst:components/libdisplay-info.bst
- dakota.bst:freedesktop-sdk.bst:components/libseat.bst
- dakota.bst:freedesktop-sdk.bst:components/libxkbcommon.bst
- dakota.bst:freedesktop-sdk.bst:components/pipewire.bst
- dakota.bst:freedesktop-sdk.bst:components/pango.bst
- dakota.bst:freedesktop-sdk.bst:components/cairo.bst
- dakota.bst:freedesktop-sdk.bst:components/glib.bst
- dakota.bst:freedesktop-sdk.bst:components/libdrm.bst
- dakota.bst:freedesktop-sdk.bst:components/libevdev.bst
- dakota.bst:freedesktop-sdk.bst:components/mtdev.bst
- dakota.bst:freedesktop-sdk.bst:components/wayland.bst
- dakota.bst:freedesktop-sdk.bst:components/systemd-libs.bst
- dakota.bst:freedesktop-sdk.bst:components/libglvnd.bst

config:
  build-commands:
  - |
    set -e
    export CARGO_HOME="$PWD/.cargo-home"
    mkdir -p "${CARGO_HOME}"
    # the git dependency in `cargo vendor` form: one directory per package below the vendored directory, with a checksum file that lists no files
    mv smithay-git crates/smithay
    cp -a crates/smithay/smithay-drm-extras crates/smithay-drm-extras
    for d in smithay smithay-drm-extras; do printf '{"files":{},"package":null}' > "crates/${d}/.cargo-checksum.json"; done
    cat > "${CARGO_HOME}/config.toml" <<'EOF2'
    [source.smithay-git]
    git = "https://github.com/Smithay/smithay.git"
    rev = "ff5fa7df392cecfba049ffed55cdaa4e98a8e7ef"
    replace-with = "vendored-sources"
    EOF2
    cargo build --release --frozen --offline -p niri

  install-commands:
  - |
    set -e
    install -D -m 0755 target/release/niri "%{install-root}/usr/bin/niri"
    install -D -m 0755 resources/niri-session "%{install-root}/usr/bin/niri-session"
    install -D -m 0644 resources/niri.service "%{install-root}/usr/lib/systemd/user/niri.service"
    install -D -m 0644 resources/niri-shutdown.target "%{install-root}/usr/lib/systemd/user/niri-shutdown.target"
    install -D -m 0644 resources/niri.desktop "%{install-root}/usr/share/wayland-sessions/niri.desktop"
    install -D -m 0644 resources/niri-portals.conf "%{install-root}/usr/share/xdg-desktop-portal/niri-portals.conf"
    install -D -m 0644 resources/default-config.kdl "%{install-root}/usr/share/niri/default-config.kdl"
    install -D -m 0644 LICENSE "%{install-root}/usr/share/dakota-bins/niri-record/LICENSE"

sources:
- kind: git
  url: github:niri-wm/niri.git
  # tag v26.04 (annotated) = this commit; bins/niri/upstream.env holds the same pin and tests/check.py compares them
  ref: 8ed0da44d974c32c6877d2f4630c314da0717ecb
- kind: git
  url: github:Smithay/smithay.git
  directory: smithay-git
  # the rev Cargo.lock names for smithay and smithay-drm-extras (git+https://github.com/Smithay/smithay.git?rev=...)
  ref: ff5fa7df392cecfba049ffed55cdaa4e98a8e7ef
# must stay AFTER the source that stages Cargo.lock
- kind: cargo
  url: crates:crates
  ref: []
