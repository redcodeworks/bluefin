kind: manual

# sdbus-c++ 2.4.0 (LGPL-2.1-or-later), STATIC ONLY, a build dependency of noctalia (Dakota's host has no libsdbus-c++.so). It links Dakota's libsystemd.so.0 (sd-bus) dynamically, so the
# element depends on systemd-libs. Tag v2.4.0 = commit 83c6786e843795bef1667c178fd387cdafbc5d84 (github API).

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-cmake.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- dakota.bst:freedesktop-sdk.bst:components/systemd-libs.bst

config:
  configure-commands:
  - |
    cmake -S . -B _build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=lib \
      -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
      -DSDBUSCPP_BUILD_DOCS=OFF -DSDBUSCPP_BUILD_TESTS=OFF -DSDBUSCPP_BUILD_CODEGEN=OFF -DSDBUSCPP_BUILD_EXAMPLES=OFF

  build-commands:
  - |
    cmake --build _build

  install-commands:
  - |
    DESTDIR="%{install-root}" cmake --install _build
    install -D -m 0644 COPYING "%{install-root}/usr/share/dakota-bins/noctalia-deps/sdbus-cpp-COPYING"

sources:
- kind: git
  url: github:Kistler-Group/sdbus-cpp.git
  ref: 83c6786e843795bef1667c178fd387cdafbc5d84
