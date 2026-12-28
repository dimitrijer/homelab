# Pure Nix virt-launcher: study prototype

Throwaway input for the real implementation in `virt-launcher/`; delete this
directory once that exists. Paths inside point at `/tmp/opencode/vl-study`
and `/home/dimitrije/git/homelab`.

- `nix/`: KubeVirt 1.10.0 Go and C binaries, image, test-only skeleton image.
- `run.sh`, `mig.sh`, `hooksrv.py`, `vmi.yaml`: local podman tests, live
  migration between the current and the prototype image.
- `*.hook`: whether libvirt called the migration hook in each direction
  (empty = not called; without the `/var/lib/libvirt/hooks` symlink it is not).
- `old.*`, `new.*`: domain XML and QEMU command line from either image.
- `contents.txt`: what upstream's image ships. `closure.txt`: store paths.

Not tested on the cluster.
