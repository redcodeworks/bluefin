kind: manual

# libdisplay-info 0.3.0 (MIT), STATIC ONLY, a build dependency of niri. Dakota ships libdisplay-info 0.4.0 (libdisplay-info.so.4), but niri v26.04's Cargo.lock pins the Rust crate
# libdisplay-info-sys 0.3.0, whose build script asks pkg-config for `libdisplay-info >= 0.1.0, < 0.4.0` (found by the first replay: "Package 'libdisplay-info' has version '0.4.0', required
# version is '< 0.4.0'"). Patching the vendored crate would run bindings made for 0.3 against a 0.4 library with a different soname, so the matching 0.3.0 is built here and linked into
# the niri binary statically; niri.bst therefore does NOT depend on Dakota's libdisplay-info. The pc file is installed as the only libdisplay-info the niri sandbox sees.

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-meson.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst
- dakota.bst:freedesktop-sdk.bst:components/hwdata.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

config:
  configure-commands:
  - |
    meson setup _build --prefix=/usr --libdir=lib --buildtype=release --default-library=static -Db_staticpic=true

  build-commands:
  - |
    meson compile -C _build

  install-commands:
  - |
    DESTDIR="%{install-root}" meson install -C _build --no-rebuild
    install -D -m 0644 LICENSE "%{install-root}/usr/share/dakota-bins/niri-deps/libdisplay-info-LICENSE"

sources:
- kind: git
  url: freedesktop:emersion/libdisplay-info.git
  track: refs/tags/0.3.0
  ref: 47a5590e9c4eb35d67651b8c05a55f1a48259329
