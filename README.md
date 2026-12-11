# bluefin

My local layer on top of [Bluefin Dakota](https://github.com/projectbluefin/dakota): a derived bootc image that adds a few settings and
programs to the stock Dakota image and leaves everything else as it is. I use it to keep my own machine's tweaks in one place that
updates together with Dakota.

## Requirements

- A machine that already runs Bluefin Dakota, with `bootc` (Dakota ships it).
- An x86-64 PC. The kernel arguments are written for AMD machines.

## Install and usage

```
sudo bootc switch ghcr.io/redcodeworks/bluefin:latest
systemctl reboot
```

This image was published as `ghcr.io/redcodeworks/dakota-layers` until December 2026 (the repository was renamed to `bluefin`). The old
image name is no longer updated: switch to the new name with the command above.

To go back, pick the previous entry in the boot menu, or run `sudo bootc rollback` and reboot. To follow stock Dakota again:
`sudo bootc switch ghcr.io/projectbluefin/dakota:stable`.

What you get on top of Dakota:

- Kernel arguments for AMD machines (`iommu=pt`, and the amdgpu overdrive bit for tools such as LACT).
- A few sysctl defaults: BBR congestion control, MTU probing, IPv6 privacy addresses, memory overcommit and Magic SysRq on.
- My own system hardening (firewall zone, SSH settings) and, in later releases, my `ujust` recipes and YubiKey prompts for sudo.
- The gamemode daemon (`gamemoded`, set to switch the power profile to performance while a game runs). Run `ujust gamemode-setup` once to let your user use it.
- A "SteamOS" entry in the GDM session menu (Steam Big Picture with gamescope, run from a `steambox` distrobox you set up yourself); `ujust steamos-session` writes your display settings.
- An optional Cockpit web console (a container, off by default): `ujust cockpit enable` starts it at `https://localhost:9090`. Careful: a Cockpit login is a root-equivalent console on your machine.
- Performance Co-Pilot (`pmcd` and `pmlogger`, on by default): it records system metrics history to `/var/log/pcp` and answers `pminfo`, `pmstat` and `pmval` on this machine; it is not reachable from the network.
- A larger locked-memory limit for members of the `wheel` group (games and emulators).
- The sched_ext CPU schedulers (`scx_*`) and the extest library (`libextest.so`, for Steam Input on Wayland, only when you point `LD_PRELOAD` at it), installed but off. Pick one with `ujust scheduler` (at boot, and optionally only while a game runs through gamemode), or try one with `sudo systemctl start scx@rusty.service` (any name in
  `/usr/share/bluefin/schedulers.tsv`, without the `scx_` prefix), look at `cat /sys/kernel/sched_ext/root/ops`, and go back
  with `sudo systemctl stop scx@rusty.service`.

Which revision of this repository you run:

```
skopeo inspect docker://ghcr.io/redcodeworks/bluefin:latest | grep -E 'bluefin.revision|image.version'
```

`image.version` is Dakota's own version, the one to quote in a report to Dakota. Every image that reaches `latest` also keeps a permanent dated tag
(`YYYYMMDD-<short commit>`), so an older one can still be switched to by name if a newer one misbehaves.

To check the image's signature before switching: `cosign verify --key cosign.pub ghcr.io/redcodeworks/bluefin:latest`
(`cosign.pub` is in this repository).

## Adding software

Dakota's system files are read-only and it has no package manager, so programs come from elsewhere. In order of preference:

1. **A distrobox** for development and work environments. The same goes for games and anything 32-bit: this image has no gaming variant, so
   Steam and friends live in a box (mine is called `steambox`).
2. **Homebrew** for command-line tools.
3. **Flatpak** for graphical apps.
4. **Quadlets** (rootless containers managed by systemd) for servers and services. They are kept out of this image on purpose, except for the optional Cockpit web console (see "What you get" above).
5. **systemd-sysext** is not used here; it is an optional, advanced route that I have not tried on Dakota.
6. **This image's Containerfile** only for system-level changes, which should be rare. It adds files, not packages. Pull requests that change
   it follow the one-area-per-PR rule in the project notes.

## Updates

Dakota builds its `testing` channel daily and its maintainers promote it to `stable` on demand, so stable releases arrive irregularly (days to
weeks apart). This image follows `stable`: it is checked daily and rebuilt only when `stable` has changed, so it picks up a new `stable` within a day, and what you get as
`latest` is that rebuild after my own testing step.

On a machine running this image, Universal Blue's updater (`uupd`, shipped by Dakota) runs four times a day and updates three things
by itself: the system image (staged, it applies after the next reboot), Homebrew packages and Flatpak apps. Distrobox containers are not
updated automatically; run `distrobox upgrade --all` now and then. `ujust update` does the system, Flatpak and Homebrew parts by hand.

## Contributing

This is a personal project. Issues and pull requests are welcome, but they may sit unanswered.

## License

Apache-2.0 for the files of this repository (see `LICENSE`). The programs the image ships keep their own licenses (the schedulers are
GPL-2.0, extest is MIT); the license texts are inside the image under `/usr/share/licenses`.

## Credits

- [Bluefin Dakota](https://github.com/projectbluefin/dakota) by the Bluefin project, built on GNOME OS and freedesktop-sdk.
- [Universal Blue's image-template](https://github.com/ublue-os/image-template) for the build and signing approach.
- [scx](https://github.com/sched-ext/scx) by the sched-ext authors, [extest](https://github.com/Supreeeme/extest) by Supreeeme and
  contributors, and my own [octarine-os](https://github.com/redcodeworks/octarine-os), where the scheduler setup started.

## Disclaimer

This is a personal project, written with Claude's help, so please excuse the slop. I have only tested it on my own setup and will not
maintain it beyond my own needs. If you find something valuable here, please fork it.
