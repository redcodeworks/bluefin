kind: manual

# sdbus-c++ 2.4.0 (LGPL-2.1-or-later), STATIC ONLY, a build dependency of noctalia (Dakota's host has no libsdbus-c++.so). It links Dakota's libsystemd.so.0 (sd-bus) dynamically, so the
# element depends on systemd-libs. Tag v2.4.0 = commit 83c6786e843795bef1667c178fd387cdafbc5d84 (github API).

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-cmake.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst
- dakota.bst:freedesktop-sdk.bst:components/sed.bst
- dakota.bst:freedesktop-sdk.bst:components/grep.bst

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
    set -e
    DESTDIR="%{install-root}" cmake --install _build
    # meson does not follow Requires.private/Libs.private of a non-static dependency, and the static archive needs its own dependencies on the final link line: fold them into
    # Requires and Libs (sed only: the sandbox has no awk)
    pc="%{install-root}/usr/lib/pkgconfig/sdbus-c++.pc"
    rp=$(sed -n 's/^Requires\.private:[[:space:]]*//p' "${pc}")
    lp=$(sed -n 's/^Libs\.private:[[:space:]]*//p' "${pc}")
    sed -i -e '/^Requires\.private:/d' -e '/^Libs\.private:/d' "${pc}"
    sed -i -e "s|^Requires:.*|& ${rp}|" -e "s|^Libs:.*|& ${lp}|" "${pc}"
    grep -q '^Requires:' "${pc}" || echo "Requires: ${rp}" >> "${pc}"
    cat "${pc}"
    install -D -m 0644 COPYING "%{install-root}/usr/share/dakota-bins/noctalia-deps/sdbus-cpp-COPYING"
    install -D -m 0644 COPYING-LGPL-Exception "%{install-root}/usr/share/dakota-bins/noctalia-deps/sdbus-cpp-COPYING-LGPL-Exception"

sources:
- kind: git
  url: github:Kistler-Group/sdbus-cpp.git
  ref: 83c6786e843795bef1667c178fd387cdafbc5d84
