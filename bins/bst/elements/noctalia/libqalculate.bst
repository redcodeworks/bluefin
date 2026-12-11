kind: manual

# libqalculate 5.13.2 (GPL-2.0-or-later), STATIC ONLY, a build dependency of noctalia (Dakota's host has no libqalculate.so). Its own dependencies (gmp, mpfr, icu, libxml2, curl) are
# Dakota's shared libraries. The release tarball is pinned by sha256 (GitHub's asset digest). Linking it statically makes the noctalia binary a combined work under the GPL (noctalia is MIT,
# which is compatible; the corresponding source of both is public and pinned).

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-autotools.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst
- dakota.bst:freedesktop-sdk.bst:components/sed.bst
- dakota.bst:freedesktop-sdk.bst:components/grep.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- dakota.bst:freedesktop-sdk.bst:components/gmp.bst
- dakota.bst:freedesktop-sdk.bst:components/mpfr.bst
- dakota.bst:freedesktop-sdk.bst:components/icu.bst
- dakota.bst:freedesktop-sdk.bst:components/libxml2.bst
- dakota.bst:freedesktop-sdk.bst:components/curl.bst

config:
  configure-commands:
  - |
    ./configure --prefix=/usr --libdir=/usr/lib --disable-shared --enable-static --with-pic --disable-dependency-tracking --disable-nls --disable-doc

  build-commands:
  - |
    make -j"$(nproc)"

  install-commands:
  - |
    set -e
    make install DESTDIR="%{install-root}"
    rm -f "%{install-root}"/usr/lib/*.la
    # meson does not follow Requires.private/Libs.private of a non-static dependency, and the static archive needs its own dependencies on the final link line: fold them into
    # Requires and Libs (sed only: the sandbox has no awk)
    pc="%{install-root}/usr/lib/pkgconfig/libqalculate.pc"
    rp=$(sed -n 's/^Requires\.private:[[:space:]]*//p' "${pc}")
    lp=$(sed -n 's/^Libs\.private:[[:space:]]*//p' "${pc}")
    sed -i -e '/^Requires\.private:/d' -e '/^Libs\.private:/d' "${pc}"
    sed -i -e "s|^Requires:.*|& ${rp}|" -e "s|^Libs:.*|& ${lp}|" "${pc}"
    grep -q '^Requires:' "${pc}" || echo "Requires: ${rp}" >> "${pc}"
    cat "${pc}"
    install -D -m 0644 COPYING "%{install-root}/usr/share/dakota-bins/noctalia-deps/libqalculate-COPYING"

sources:
- kind: tar
  url: github:Qalculate/libqalculate/releases/download/v5.13.2/libqalculate-5.13.2.tar.gz
  ref: 81af6c54018d5cbc9ce4df5a82c3ffb7b195193d72dcabb904f522b69936f3e6
