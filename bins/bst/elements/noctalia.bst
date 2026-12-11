kind: manual

# Noctalia v5.7.0 (noctalia-dev/noctalia, MIT; the C++ shell "v5", not the old Quickshell "noctalia-shell"): the Wayland desktop shell (bars, dock, launcher, notifications, lock screen,
# wallpaper, settings). SPIKE (Kevin 2026-12-10): a separate component, removable with one `git revert`. C++23, Meson.
# SOURCE: the release source tarball noctalia-v5.7.0.tar.gz (a GitHub release asset, top directory noctalia-release/, pinned by sha256; commit of the tag in bins/noctalia/upstream.env).
# Luau, fzy, Material Color Utilities and Wuffs come from the vendored copies in third_party/ and lib/third_party/ (system_libraries=false): no download, no subproject.
# Libraries Dakota's host does not ship, built as STATIC archives by the elements in noctalia/ and linked into the binary: libsodium, sdbus-c++ (links Dakota's libsystemd.so.0), libqalculate
# (links Dakota's gmp, mpfr, icu, libxml2, curl), md4c. Header-only: nlohmann_json, stb (resize2, image_write). jemalloc is turned off (the host has none; it is optional upstream).
# Everything else is Dakota's own sonames (cairo, pango, harfbuzz, freetype, fontconfig, glib, libsecret, polkit-agent, pipewire, wireplumber 0.5, curl, libxml2, libwebp, libjxl, librsvg,
# libsndfile, libical, libxkbcommon, wayland, EGL/GLESv2, pam).

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-meson.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst
- dakota.bst:freedesktop-sdk.bst:components/sed.bst
- dakota.bst:freedesktop-sdk.bst:components/grep.bst
- dakota.bst:freedesktop-sdk.bst:components/wayland-protocols.bst
- dakota.bst:freedesktop-sdk.bst:components/mesa-headers.bst
- dakota.bst:freedesktop-sdk.bst:components/tomlplusplus.bst
- noctalia/nlohmann-json.bst
- noctalia/stb.bst
- noctalia/libsodium.bst
- noctalia/sdbus-cpp.bst
- noctalia/libqalculate.bst
- noctalia/md4c.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- dakota.bst:freedesktop-sdk.bst:components/wayland.bst
- dakota.bst:freedesktop-sdk.bst:components/libglvnd.bst
- dakota.bst:freedesktop-sdk.bst:components/freetype.bst
- dakota.bst:freedesktop-sdk.bst:components/fontconfig.bst
- dakota.bst:freedesktop-sdk.bst:components/cairo.bst
- dakota.bst:freedesktop-sdk.bst:components/pango.bst
- dakota.bst:freedesktop-sdk.bst:components/harfbuzz.bst
- dakota.bst:freedesktop-sdk.bst:components/libxkbcommon.bst
- dakota.bst:freedesktop-sdk.bst:components/glib.bst
- dakota.bst:freedesktop-sdk.bst:components/libsecret.bst
- dakota.bst:freedesktop-sdk.bst:components/polkit.bst
- dakota.bst:freedesktop-sdk.bst:components/pipewire.bst
- dakota.bst:freedesktop-sdk.bst:components/wireplumber.bst
- dakota.bst:freedesktop-sdk.bst:components/curl.bst
- dakota.bst:freedesktop-sdk.bst:components/libxml2.bst
- dakota.bst:freedesktop-sdk.bst:components/libwebp.bst
- dakota.bst:freedesktop-sdk.bst:components/libjxl.bst
- dakota.bst:freedesktop-sdk.bst:components/librsvg.bst
- dakota.bst:freedesktop-sdk.bst:components/sndfile.bst
- dakota.bst:freedesktop-sdk.bst:components/libical.bst
- dakota.bst:freedesktop-sdk.bst:components/linux-pam.bst
- dakota.bst:freedesktop-sdk.bst:components/systemd-libs.bst
- dakota.bst:freedesktop-sdk.bst:components/gmp.bst
- dakota.bst:freedesktop-sdk.bst:components/mpfr.bst
- dakota.bst:freedesktop-sdk.bst:components/icu.bst

config:
  configure-commands:
  - |
    set -e
    export PKG_CONFIG_PATH="/usr/lib/pkgconfig:/usr/lib/x86_64-linux-gnu/pkgconfig:/usr/share/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}"
    # meson does not follow Requires.private/Libs.private of a non-static dependency; the static archives need their own dependencies on the link line, so fold them into the public fields
    for pc in /usr/lib/pkgconfig/sdbus-c++.pc /usr/lib/pkgconfig/libqalculate.pc; do
      rp=$(sed -n 's/^Requires\.private:[[:space:]]*//p' "${pc}")
      lp=$(sed -n 's/^Libs\.private:[[:space:]]*//p' "${pc}")
      sed -i -e '/^Requires\.private:/d' -e '/^Libs\.private:/d' "${pc}"
      sed -i -e "s|^Requires:.*|& ${rp}|" -e "s|^Libs:.*|& ${lp}|" "${pc}"
      grep -q '^Requires:' "${pc}" || echo "Requires: ${rp}" >> "${pc}"
      echo "== ${pc}"; cat "${pc}"
    done
    # what really builds this (the CI runner's tools are not these): recorded for BUILDINFO
    {
      echo "gcc: $(g++ --version | head -n1)"; echo "meson: $(meson --version)"; echo "ninja: $(ninja --version)"; echo "glibc: $(ldd --version | head -n1)"
      echo "static libs: libsodium $(pkg-config --modversion libsodium), sdbus-c++ $(pkg-config --modversion sdbus-c++), libqalculate $(pkg-config --modversion libqalculate), md4c $(pkg-config --modversion md4c)"
    } > toolchain.txt
    cat toolchain.txt
    meson setup _build --prefix=/usr --libdir=lib/x86_64-linux-gnu --buildtype=release \
      -Dsystem_libraries=false -Djemalloc=disabled -Dtests=disabled -Dnative_optimizations=false -Dpam_service=login

  build-commands:
  - |
    meson compile -C _build

  install-commands:
  - |
    set -e
    DESTDIR="%{install-root}" meson install -C _build --no-rebuild
    rec="%{install-root}/usr/share/dakota-bins/noctalia-record"
    install -D -m 0644 LICENSE "${rec}/LICENSE"
    for f in third_party/luau/LICENSE.txt third_party/luau/lua_LICENSE.txt third_party/fzy/LICENSE third_party/material_color_utilities/LICENSE \
             lib/third_party/wuffs/LICENSE-APACHE lib/third_party/wuffs/LICENSE-MIT lib/assets/fonts/tabler-icons-license.txt; do
      install -D -m 0644 "${f}" "${rec}/third_party/${f#*third_party/}"
    done
    install -D -m 0644 toolchain.txt "${rec}/toolchain.txt"
    # the dependencies' licenses (the static libraries) travel with the binary
    cp -a /usr/share/dakota-bins/noctalia-deps "${rec}/deps"

sources:
- kind: tar
  url: github:noctalia-dev/noctalia/releases/download/v5.7.0/noctalia-v5.7.0.tar.gz
  ref: 9e5416a4a186be81f31cbff56f52e1131dff7fcd7a6a11e31e201279d015adc6
