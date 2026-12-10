kind: manual

# libfuse 2.9.9, SHARED LIBRARIES ONLY (libfuse.so.2, libulockmgr.so.1), for type 2 AppImages, which dlopen libfuse.so.2; Dakota ships only libfuse3 (freedesktop-sdk has no libfuse 2
# element). Built from the release tarball (it carries the generated configure script), pinned by sha256 here and in bins/fuse2/tarball.env (tests/check.py compares them). NOT built:
# the setuid fusermount, mount.fuse, ulockmgr_server, udev rules, init scripts (--disable-util), examples. The library runs `fusermount` from PATH, which on Dakota is a symlink to fusermount3.

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-autotools.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

config:
  configure-commands:
  - |
    ./configure --prefix=/usr --libdir=/usr/lib/x86_64-linux-gnu --enable-lib --disable-util --disable-example --disable-static --disable-mtab --disable-rpath

  build-commands:
  - |
    make -j"$(nproc)"

  install-commands:
  - |
    make install DESTDIR="%{install-root}"
    install -D -m 0644 COPYING.LIB "%{install-root}/usr/share/dakota-bins/fuse2-record/COPYING.LIB"

sources:
- kind: tar
  url: github:libfuse/libfuse/releases/download/fuse-2.9.9/fuse-2.9.9.tar.gz
  # sha256 of the release asset, computed 2026-12-09; bins/fuse2/tarball.env holds the same value
  ref: d0e69d5d608cc22ff4843791ad097f554dd32540ddc9bed7638cc6fea7c1b4b5
