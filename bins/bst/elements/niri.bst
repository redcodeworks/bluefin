kind: manual

# niri v26.04 (niri-wm/niri, GPL-3.0-or-later): the compositor and its session files. Rust, default features (dbus, systemd, xdp-gnome-screencast: pipewire). SPIKE (Kevin 2026-12-10): a
# separate component, removable with one `git revert`.
# SOURCES (no git, no cargo source: niri's .gitattributes sends the wiki images through git-lfs, which the bst2 image's git cannot smudge in the sandbox, so every `git` source of niri fails at
# checkout; the GitHub source ARCHIVE excludes them): (A) the release source archive of the tag, pinned by sha256; (B) the packager asset niri-26.04-vendored-dependencies.tar.xz, every Rust
# dependency in `cargo vendor` form, smithay and smithay-drm-extras (the git dependency, rev ff5fa7df392cecfba049ffed55cdaa4e98a8e7ef) included. The provenance (tag v26.04 = commit 8ed0da44, an
# annotated tag) is in bins/niri/upstream.env; the archive does not contain the commit hash, so the pins are the two sha256 values. The build writes the `cargo vendor` source replacement itself.
# STATIC (not on Dakota, or the wrong version): libdisplay-info 0.3.0 (the vendored Rust crate refuses Dakota's 0.4.0) and libseat 0.9.3 (Dakota has no libseat.so.1), elements niri/*.bst; libgbm is linked against
# freedesktop-sdk's dummy-gbm (the host's mesa provides libgbm.so.1). buildsystem-make brings sh and the basic tools into the sandbox.
# System libraries (Dakota's own sonames): libinput, libxkbcommon, pipewire, pango, cairo, glib, libdrm, libgbm (mesa), libudev (systemd-libs), wayland, libglvnd (EGL),
# libclang for bindgen (llvm). Element names are untested until the first replay.

build-depends:
- dakota.bst:freedesktop-sdk.bst:components/rust.bst
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-make.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst
- niri/libdisplay-info.bst
- niri/libseat.bst
- dakota.bst:freedesktop-sdk.bst:components/llvm.bst
- dakota.bst:freedesktop-sdk.bst:components/rust-bindgen.bst
- dakota.bst:freedesktop-sdk.bst:components/mesa-headers.bst
- dakota.bst:freedesktop-sdk.bst:components/dummy-gbm.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- dakota.bst:freedesktop-sdk.bst:components/libinput.bst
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
    # the static libdisplay-info 0.3.0 of niri/libdisplay-info.bst installs its pc file to /usr/lib/pkgconfig, which this pkg-config does not search by default
    export PKG_CONFIG_PATH="/usr/lib/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}"
    # what really builds this (the CI runner's tools are not these): recorded for BUILDINFO
    { echo "rustc: $(rustc --version)"; echo "cargo: $(cargo --version)"; echo "clang: $(clang --version | head -n1)"; echo "glibc: $(ldd --version | head -n1)"; } > toolchain.txt
    cat toolchain.txt
    # the standard `cargo vendor` replacement: crates.io and the smithay git dependency of Cargo.lock both come from ./vendor
    cat > "${CARGO_HOME}/config.toml" <<'EOF2'
    [source.crates-io]
    replace-with = "vendored-sources"

    [source."git+https://github.com/Smithay/smithay.git?rev=ff5fa7df392cecfba049ffed55cdaa4e98a8e7ef"]
    git = "https://github.com/Smithay/smithay.git"
    rev = "ff5fa7df392cecfba049ffed55cdaa4e98a8e7ef"
    replace-with = "vendored-sources"

    [source.vendored-sources]
    directory = "vendor"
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
    install -D -m 0644 toolchain.txt "%{install-root}/usr/share/dakota-bins/niri-record/toolchain.txt"
    # the licenses of the statically linked libdisplay-info and libseat travel with the binary
    cp -a /usr/share/dakota-bins/niri-deps "%{install-root}/usr/share/dakota-bins/niri-record/deps"

sources:
# (A) the code. The archive has the top directory niri-26.04/, stripped by the default base-dir.
- kind: tar
  url: github:niri-wm/niri/archive/refs/tags/v26.04.tar.gz
  ref: 134c602d8e0d53413a52d6cd58f9ce7e79a07d03288ee0a51ba1abd5db1b1ad9
# (B) the dependencies. The archive has the top directory vendor/, kept (base-dir empty) so that it ends as ./vendor next to Cargo.toml.
- kind: tar
  url: github:niri-wm/niri/releases/download/v26.04/niri-26.04-vendored-dependencies.tar.xz
  base-dir: ''
  ref: 407c525cd78710e72455c48741756857ca47dc32910a42f82cd40992a34beed6
