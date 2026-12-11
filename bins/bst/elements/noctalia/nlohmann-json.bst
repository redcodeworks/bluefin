kind: manual

# nlohmann/json 3.12.0 (MIT), header only, a build dependency of noctalia (pkg-config name nlohmann_json). The release asset json.tar.xz is pinned by sha256 (downloaded through the
# GitHub API asset 244339406, which has no digest field).

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-cmake.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

config:
  configure-commands:
  - |
    cmake -S . -B _build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=lib -DJSON_BuildTests=OFF -DJSON_Install=ON

  build-commands:
  - |
    cmake --build _build

  install-commands:
  - |
    DESTDIR="%{install-root}" cmake --install _build
    install -D -m 0644 LICENSE.MIT "%{install-root}/usr/share/dakota-bins/noctalia-deps/nlohmann-json-LICENSE.MIT"

sources:
- kind: tar
  url: github:nlohmann/json/releases/download/v3.12.0/json.tar.xz
  ref: 42f6e95cad6ec532fd372391373363b62a14af6d771056dbfc86160e6dfff7aa
