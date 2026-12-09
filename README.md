# dakota-layers

Kevin's local layer on top of Bluefin Dakota (`ghcr.io/projectbluefin/dakota`): a derived bootc image that only adds files
(kernel arguments in `/usr/lib/bootc/kargs.d`, `/etc` defaults, scripts), no packages (Dakota has no rpm/dnf).

## Test 1: does a derived image honour kargs.d on Dakota's composefs backend?

```
cd ~/Repos/dakota-layers
sudo podman build -t localhost/dakota-layers:test .
sudo bootc switch --transport containers-storage localhost/dakota-layers:test
sudo bootc status                     # a staged deployment should appear
systemctl reboot
grep nox.layer_test /proc/cmdline     # expect nox.layer_test=1
```

Back out: pick the previous entry in the boot menu, or `sudo bootc rollback` and reboot; then
`sudo bootc switch ghcr.io/projectbluefin/dakota:latest` to follow upstream again; `sudo podman rmi localhost/dakota-layers:test`.

The karg `nox.layer_test=1` is unknown to the kernel on purpose: it is harmless and shows in `/proc/cmdline`.
File format per bootc docs and the image's own files: `kargs = [...]` (not `[kargs] append`).
