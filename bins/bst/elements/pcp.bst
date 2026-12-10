kind: manual

# Performance Co-Pilot 7.2.3, C-only core, built on Dakota's freedesktop-sdk (see bins/bst/project.conf). The output is the raw install tree; bins/pcp/postprocess.sh picks the
# shipped files with bins/pcp/allow.txt. The switches match what bins/pcp used on Ubuntu, except that secure sockets are ON and inih is the system one: here every library is Dakota's own.
# Python 3 bindings (2026-12-10): Cockpit's metrics bridge (and any libpcp Python use) imports cpmapi and pcp.pmapi from the HOST's python3, so the modules must match Dakota's python minor version
# (3.14 today: the extension suffix is cpython-314-x86_64-linux-gnu, tests/check.py and allow.txt name 3.14, so a python bump breaks the build loudly). The Python TOOLS (pmrep, pmpython, pcp2*, the
# Python PMDAs) are not shipped.
# Layout: PCP's install-sh refuses real files below /var; with DIST_ROOT, NO_CHOWN, DIST_TMPFILES and DIST_MANIFEST it puts them under /usr and /etc and records the /var symlinks
# as tmpfiles lines. The record (and the license files, which are source files and so not otherwise in the artifact) is copied into the install root under
# usr/share/dakota-bins/pcp-record/ for the post-processing.

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-autotools.bst
- dakota.bst:freedesktop-sdk.bst:components/bison.bst
- dakota.bst:freedesktop-sdk.bst:components/flex.bst
- dakota.bst:freedesktop-sdk.bst:components/which.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst
# the Python 3 bindings (src/python/setup.py: the `pcp` package and the C extension modules cpmapi, cpmda, cpmgui, cpmi, cmmv): setuptools builds and installs them with Dakota's own python3
- dakota.bst:freedesktop-sdk.bst:components/python3-setuptools.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- dakota.bst:freedesktop-sdk.bst:components/openssl.bst
- dakota.bst:freedesktop-sdk.bst:components/cyrus-sasl.bst
- dakota.bst:freedesktop-sdk.bst:components/inih.bst
- dakota.bst:freedesktop-sdk.bst:components/xz.bst
- dakota.bst:freedesktop-sdk.bst:components/zlib.bst
- dakota.bst:freedesktop-sdk.bst:components/python3.bst
- dakota.bst:freedesktop-sdk.bst:components/systemd-libs.bst

config:
  configure-commands:
  - |
    export SYSTEMD_SYSTEMUNITDIR=/usr/lib/systemd/system SYSTEMD_TMPFILESDIR=/usr/lib/tmpfiles.d SYSTEMD_SYSUSERSDIR=/usr/lib/sysusers.d
    ./configure --prefix=/usr --libexecdir=/usr/libexec --sysconfdir=/etc --localstatedir=/var --libdir=/usr/lib/x86_64-linux-gnu --with-sysconfigdir=/etc/default \
      SED=/usr/bin/sed ECHO=/usr/bin/echo \
      --with-systemd=yes --with-secure-sockets=yes --with-transparent-decompression=yes \
      --with-python3=yes --with-perl=no --with-qt=no --with-qt3d=no --with-selinux=no --with-dstat-symlink=no --with-static-probes=no \
      --with-infiniband=no --with-perfevent=no --with-pmdagfs2=no --with-pmdastatsd=no --with-pmdabpf=no --with-pmdabpftrace=no \
      --with-pmdamongodb=no --with-pmdamysql=no --with-pmdanutcracker=no --with-pmdasnmp=no

  build-commands:
  - |
    # Only vendor and src are built and installed. SUBDIRS must NOT go on the make command line (it reaches src/ through MAKEFLAGS and breaks default_pcp), so the top-level
    # GNUmakefile is edited: its SUBDIRS is `vendor src`, then `SUBDIRS += qa` (inside an ifneq) and `SUBDIRS += man html images build debian`; both additions go.
    sed -i -e '/^SUBDIRS += qa$/d' -e '/^SUBDIRS += man html images build debian$/d' GNUmakefile
    test "$(grep -c '^SUBDIRS' GNUmakefile)" = 1 && test "$(sed -n 's/^SUBDIRS = //p' GNUmakefile)" = "vendor src"
    make -j"$(nproc)" default_pcp

  install-commands:
  - |
    DIST_ROOT="%{install-root}" NO_CHOWN=true DIST_TMPFILES="$PWD/install.tmpfiles" DIST_MANIFEST="$PWD/install.manifest" make install_pcp
    test -s install.tmpfiles && test -s install.manifest
    rec="%{install-root}/usr/share/dakota-bins/pcp-record"
    for f in install.tmpfiles install.manifest COPYING VERSION.pcp debian/copyright debian/pcp.sysusers.in; do
      install -D -m 0644 "$f" "${rec}/$(basename "$f")"
    done

sources:
- kind: git
  url: github:performancecopilot/pcp.git
  # tag 7.2.3 (annotated, tag object 9b30da26) = this commit; bins/pcp/upstream.env holds the same pin and tests/check.py asserts they agree
  ref: 0b812a88d6236f3b29c0e9b0bfedfae8eed7bfae
