kind: manual

# libsodium 1.0.22 (ISC), STATIC ONLY, a build dependency of noctalia (Dakota's host has no libsodium.so; noctalia links this archive into its own binary). Nothing of this element is
# shipped by itself. The release tarball is pinned by sha256 (GitHub's asset digest of 1.0.22-RELEASE/libsodium-1.0.22.tar.bz2).

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-autotools.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

config:
  configure-commands:
  - |
    ./configure --prefix=/usr --libdir=/usr/lib --disable-shared --enable-static --with-pic --disable-dependency-tracking

  build-commands:
  - |
    make -j"$(nproc)"

  install-commands:
  - |
    make install DESTDIR="%{install-root}"
    rm -f "%{install-root}"/usr/lib/*.la
    install -D -m 0644 LICENSE "%{install-root}/usr/share/dakota-bins/noctalia-deps/libsodium-LICENSE"

sources:
- kind: tar
  url: github:jedisct1/libsodium/releases/download/1.0.22-RELEASE/libsodium-1.0.22.tar.bz2
  ref: 51b93737bf62e8549b0e94dce0fba92169e31c8ecc160883460a9bdaa6d2c298
