kind: manual

# gamemode 1.8.2 (FeralInteractive/gamemode, BSD-3-Clause), DAEMON side only: gamemoded, the privileged helpers (cpugovctl, gpuclockctl, cpucorectl, procsysctl), the systemd user unit, the
# D-Bus service, the polkit policy and rules, sysusers.d and the example gamemode.ini. The client libraries, gamemoderun, gamemodelist, the man pages, the pam limits file and examples are NOT
# shipped (games and libgamemode live in the steambox distrobox). freedesktop-sdk has gamemode-daemon/libgamemode elements of its own; this one pins OUR version and the daemon-only set.
# inih is Dakota's own libinih.so.0 (the Ubuntu recipe had to build it statically from the upstream wrap, which downloads during `meson setup`; the sandbox has no network).

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-meson.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- dakota.bst:freedesktop-sdk.bst:components/dbus.bst
- dakota.bst:freedesktop-sdk.bst:components/systemd-libs.bst
- dakota.bst:freedesktop-sdk.bst:components/inih.bst

config:
  configure-commands:
  - |
    meson setup _build \
      --prefix=/usr --libdir=lib/x86_64-linux-gnu --buildtype=release \
      -Dwith-examples=false -Dwith-util=true -Dwith-sd-bus-provider=systemd \
      -Dwith-pam-renicing=false -Dwith-systemd-user-unit=true -Dwith-systemd-group=true \
      -Dwith-systemd-user-unit-dir=/usr/lib/systemd/user -Dwith-systemd-group-dir=/usr/lib/sysusers.d \
      -Dwith-dbus-service-dir=/usr/share/dbus-1/services -Dwith-privileged-group=gamemode

  build-commands:
  - |
    meson compile -C _build

  install-commands:
  - |
    DESTDIR="%{install-root}" meson install -C _build --no-rebuild
    rec="%{install-root}/usr/share/dakota-bins/gamemode-record"
    install -D -m 0644 LICENSE.txt "${rec}/LICENSE.txt"
    install -D -m 0644 example/gamemode.ini "${rec}/gamemode.ini"

sources:
- kind: git
  url: github:FeralInteractive/gamemode.git
  # tag 1.8.2 (annotated, tag object 3ca0197a) = this commit; bins/gamemode/upstream.env holds the same pin and tests/check.py compares them
  ref: c54d6d4243b0dd0afcb49f2c9836d432da171a2b
