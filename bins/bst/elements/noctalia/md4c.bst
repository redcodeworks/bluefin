kind: manual

# md4c release-0.5.2 (MIT), STATIC ONLY, a build dependency of noctalia (Dakota's host has no libmd4c.so). Tag release-0.5.2 = commit 729e6b8b320caa96328968ab27d7db2235e4fb47 (github API),
# the version of the distro packages noctalia's BUILDING.md targets.

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-cmake.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

config:
  configure-commands:
  - |
    cmake -S . -B _build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=lib \
      -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_MD2HTML_EXECUTABLE=OFF

  build-commands:
  - |
    cmake --build _build

  install-commands:
  - |
    DESTDIR="%{install-root}" cmake --install _build
    install -D -m 0644 LICENSE.md "%{install-root}/usr/share/dakota-bins/noctalia-deps/md4c-LICENSE.md"

sources:
- kind: git
  url: github:mity/md4c.git
  ref: 729e6b8b320caa96328968ab27d7db2235e4fb47
