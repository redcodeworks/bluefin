kind: manual

# libseat 0.9.3 (seatd, MIT), STATIC ONLY, a build dependency of niri. Dakota's host has no libseat.so.1 (found by the local replay of the niri binary with ldd in dakota:stable: the only
# `not found`); niri's smithay links it, so the library is linked into the binary. Same source pin as freedesktop-sdk's own element (tag 0.9.3 = commit daa8196e). Only the logind backend
# through Dakota's libsystemd.so.0 and the seatd client are built (no server, no builtin backend, no man pages). The installed libseat.pc keeps libsystemd in Requires.private, which a
# non-static pkg-config lookup ignores: the install step moves it into Requires so the final link carries -lsystemd.

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-meson.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst
- dakota.bst:freedesktop-sdk.bst:components/sed.bst
- dakota.bst:freedesktop-sdk.bst:components/grep.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- dakota.bst:freedesktop-sdk.bst:components/systemd-libs.bst

config:
  configure-commands:
  - |
    meson setup _build --prefix=/usr --libdir=lib --buildtype=release --default-library=static -Db_staticpic=true \
      -Dlibseat-logind=systemd -Dlibseat-seatd=enabled -Dlibseat-builtin=disabled -Dserver=disabled -Dexamples=disabled -Dman-pages=disabled

  build-commands:
  - |
    meson compile -C _build

  install-commands:
  - |
    set -e
    DESTDIR="%{install-root}" meson install -C _build --no-rebuild
    pc="%{install-root}/usr/lib/pkgconfig/libseat.pc"
    # fold Requires.private into Requires and Libs.private into Libs (sed only: the sandbox has no awk)
    rp=$(sed -n 's/^Requires\.private:[[:space:]]*//p' "${pc}")
    lp=$(sed -n 's/^Libs\.private:[[:space:]]*//p' "${pc}")
    sed -i -e '/^Requires\.private:/d' -e '/^Libs\.private:/d' "${pc}"
    sed -i -e "s|^Requires:.*|& ${rp}|" -e "s|^Libs:.*|& ${lp}|" "${pc}"
    grep -q '^Requires:' "${pc}" || echo "Requires: ${rp}" >> "${pc}"
    cat "${pc}"
    install -D -m 0644 LICENSE "%{install-root}/usr/share/dakota-bins/niri-deps/libseat-LICENSE"

sources:
- kind: git
  url: sourcehut:kennylevinsen/seatd
  ref: daa8196e10b180b8b0caeafa8e5f860eb1bd6706
