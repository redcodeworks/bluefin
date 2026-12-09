# dakota-layers

Kevin's local layer on top of Bluefin Dakota (`ghcr.io/projectbluefin/dakota`): a derived bootc image that only adds files
(kernel arguments in `/usr/lib/bootc/kargs.d`, `/etc` defaults, scripts), no packages (Dakota has no rpm/dnf).
Built by GitHub Actions: changes go through the `testing` branch (fast checks on pull requests, an image tagged `testing`
there) and a pull request from `testing` into `main` publishes the same, already signed image as `latest` plus a date tag
(`ghcr.io/redcodeworks/dakota-layers`); a daily 10:05 UTC rebuild picks up new Dakota builds. The repo and the package are public.

## sched_ext schedulers (off by default)

The image carries the `scx_*` schedulers from [octarine-bins](https://github.com/redcodeworks/octarine-bins) (GPL-2.0; license texts
in `/usr/share/licenses/dakota-layers-scx`) and a `scx@<name>.service` template unit, but enables and starts nothing. To try one by hand
(members of `wheel` need no password for `start` and `stop`): `systemctl start scx@rusty.service`, `cat /sys/kernel/sched_ext/root/ops`,
`systemctl stop scx@rusty.service` to go back to the kernel's default scheduler. Whether the schedulers load on Dakota's kernel is not
verified yet.

## Which revision am I running?

The image carries its own label with the full commit SHA of this repo it was built from; the upstream Dakota labels
(`org.opencontainers.image.version`, `...revision`) stay as Dakota set them:

```
skopeo inspect docker://ghcr.io/redcodeworks/dakota-layers:latest | grep -E 'dakota-layers.revision|image.version'
```

## Signing

`cosign.pub` is the public key; the private key is the `SIGNING_SECRET` secret of the `signing` environment (limited to `main`),
and `cosign.key` is git-ignored and never committed. The image carries a `sigstoreSigned` rule for its own repository in
`/etc/containers/policy.json` (built by `scripts/add-policy-rule.py` from Dakota's own policy), so after booting it,
`bootc upgrade` verifies signatures. The first switch happens on a machine without that rule and is unverified:
check first with `cosign verify --key cosign.pub ghcr.io/redcodeworks/dakota-layers:latest`.

## Test 1: does a derived image honour kargs.d on Dakota's composefs backend?

After the first build on `main` (and after making the GHCR package public in the package settings):

```
sudo bootc switch ghcr.io/redcodeworks/dakota-layers:latest
sudo bootc status                     # a staged deployment should appear
systemctl reboot
grep nox.layer_test /proc/cmdline     # expect nox.layer_test=1
# then, to enforce signatures from now on:
sudo bootc switch --enforce-container-sigpolicy ghcr.io/redcodeworks/dakota-layers:latest
```

Back out: pick the previous entry in the boot menu, or `sudo bootc rollback` and reboot; then
`sudo bootc switch ghcr.io/projectbluefin/dakota:stable` to follow upstream again.

The karg `nox.layer_test=1` is unknown to the kernel on purpose: it is harmless and shows in `/proc/cmdline`.
File format per bootc docs and the image's own files: `kargs = [...]` (not `[kargs] append`).
