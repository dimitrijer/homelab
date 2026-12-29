# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Overview

**Purpose**: NixOS-based homelab infrastructure with PXE network booting for virtualized and physical machines.

**Infrastructure**:
- 4-node Ganeti cluster (aleph, bet, gimel, dalet)
- k3s Kubernetes on the same 4 nodes, with KubeVirt and Piraeus (LINSTOR)
- Hardware: Dell Optiplex Micro 7040
- Network boot via iPXE
- Storage: DRBD for replication, LVM for volume management
- Domain: `homelab.tel`

**Key Technologies**:
- **NixOS**: Base operating system and image builder
- **Ganeti 3.x**: Cluster management and VM orchestration
- **KVM/QEMU**: Virtualization
- **DRBD 9.x**: Distributed replicated block device
- **Open vSwitch**: `br0`, the bridge VM NICs attach to (stock nixpkgs OVS)
- **k3s / KubeVirt / Piraeus**: Kubernetes, VMs on Kubernetes, and
  DRBD-replicated volumes managed by LINSTOR
- **disko**: Declarative disk partitioning
- **agenix**: Age-encrypted secrets management
- **niv**: Nix dependency management

## Build System

This is a Nix-based project using traditional `nix-build` (not flakes). All builds are pure and reproducible.

### Building and Deploying Images

The easiest way to build and deploy images is with `build-and-deploy.sh`:

```bash
# Build and deploy all images
./build-and-deploy.sh

# Build and deploy specific image(s)
./build-and-deploy.sh ganeti-node
./build-and-deploy.sh jellyfin navidrome
```

Available images: `adguard-home`, `audiobookshelf`, `calibre-web`, `ganeti-node`, `immich`, `jellyfin`, `metrics`, `navidrome`, `nix-builder`, `nix-cache`, `paperless`, `uptime-kuma` (the script discovers them from the `imageNames` attribute of `default.nix`).

Images are built and deployed one at a time (`nix-build -A <image>.deploy`). If one fails to build or deploy, the script moves on to the next and exits non-zero at the end with a list of the images that failed.

For more control, use `nix-build` directly:

```bash
# Build specific class netboot image
nix-build -A ganeti-node.netbuild
nix-build -A navidrome.netbuild

# Build deploy script for a class
nix-build -A ganeti-node.deploy

# Deploy to boot server (requires SSH key)
./result/bin/deploy ~/.ssh/id_ed25519

# Build Ganeti package alone (runs its Haskell + Python test suites)
nix-build -A ganeti

# Build all deploy scripts at once (./result/<image>/bin/deploy)
nix-build -A all -o result

# Build nginx container for router
nix-build -A nginx
```

### Build Outputs

- `result`: Primary symlink to build output
- `result-2`, `result-3`, etc.: Additional outputs when building multiple targets
- Netbuild outputs contain: `bzImage` (kernel), `initrd`, `ipxe` (boot script)
- Deploy outputs contain: `bin/deploy` script that SCPs to `admin@boot.homelab.tel:/usb1-part1/http/nixos/by-class/`

### Testing Ganeti

The Ganeti derivation has comprehensive test support:

```bash
# Run all standard tests (Haskell + Python legacy + Python unit)
nix-build -A ganeti

# Run with linting
nix-build -A ganeti --arg withLinting true

# Run with coverage
nix-build -A ganeti --arg withCoverage true

# Run with docs generation
nix-build -A ganeti --arg withDocs true
```

Tests run during build via `checkPhase`:
- `hs-tests`: Haskell unit tests (QuickCheck, test-framework)
- `py-tests-legacy`: Legacy Python tests
- `py-tests-unit`: Modern Python unit tests
- `make lint`: Python (pylint, pycodestyle) and Haskell (hlint) linting
- `make coverage`: Python code coverage

## Architecture

### Network Configuration

- **Primary Interface** (`enp0s31f6`): Uplink to 10.1.100.0/24
  - Node IPs: .2 (aleph), .3 (bet), .4 (gimel), .5 (dalet)
  - Cluster IP: .254 (floating)
  - Router: .1 (MikroTik)

- **Secondary Interface** (`enp3s0`): DRBD replication 10.1.97.0/24
  - Node IPs: .2, .3, .4, .5 (same hostname mapping)

VMs use Ganeti-managed networking: OVS on `br0`, usually with a VLAN tag
(`lan98`, `lan99`).

Serial console on all physical nodes: `ttyS1` at 19200 baud (Serial over LAN).

IPv6 is off on the nodes: kernel parameter `ipv6.disable_ipv6=1` (the only
way to make it the default in new network namespaces, i.e. pods) plus
`LinkLocalAddressing=no` / `DHCP=ipv4` on the networkd links. Pods with
IPv6 broke KubeVirt live migration: the target pod's lan98/lan99 interface
carries the VM's MAC and its IPv6 DAD/MLD frames moved that MAC on the
switch before the switchover (0.5-8 s of lost traffic).

### Storage Layout

- **VG pool_gnt**: Ganeti VM storage (NVMe SSD /dev/nvme0n1), shared with:
  - `linstor_thin`: LVM thin pool backing the LINSTOR `nvme-thin` storage
    pool (LINSTOR volumes are thin LVs `pvc-<uuid>_00000` inside it)
  - `k3s_etcd`: 10G XFS, the k3s etcd data dir on etcd servers
  - all three are in `virtualisation.ganeti.reservedLvs`
- **VG pool_host**: Host storage (HDD /dev/sda)
  - swap: 32G
  - home: 100G
  - var: remaining space
- **Boot partition**: 100M EFI on HDD

### The Build Pipeline

1. **Entry Point** (`default.nix`):
   - Imports `nix/` once; that single `pkgs` already contains every custom
     package (via `nix/overlays/homelab.nix`)
   - Exposes `ganeti`, `ganeti-os-pxe`, `drbd-reactor`,
     `prometheus-ganeti-exporter`, `virt-launcher-homelab` for standalone
     builds
   - Calls `nixos/default.nix` and merges the image classes into the result
   - `all` / `mkDeployFarm names` build a `linkFarm` of deploy scripts

2. **Overlay System** (`nix/overlays/`):
   - `qemu.nix` → `qemu-minimal`, `ovmf.nix` → `OVMF-nosmm`,
     `drbd.nix` → `drbd-kernel-module` (function of a kernel package set) and
     `drbd-utils-9`, `homelab.nix` → all repo packages
   - **Every custom variant is a new attribute.** Stock `qemu`, `qemu-utils`,
     `OVMF`, `drbd`, `linuxPackages` are never overridden, because Hydra-cached
     packages depend on them at build time (see "Build Speed" below)
   - Order matters: `homelab.nix` is last and consumes the others

3. **mkNetbuild Function** (`nixos/default.nix`):
   - Takes `className` and `modules` list
   - Evaluates NixOS configuration with netboot module
   - Extracts kernel and initrd from `config.system.build`
   - Packages into deployable derivation under `by-class/{className}/`
   - Generates deploy script that uses `scp` to boot server

4. **Class Structure**:
   - Physical nodes: Import ganeti, provisioning, complex disk layouts
   - Service VMs: Import common-vm, simple disko layout, reverse proxy

### Key Architectural Patterns

**Provisioning Pattern**: Two-stage systemd oneshot services:
1. `provision-keys.service`: Downloads SSH keys from boot server (before sshd)
2. `provision-disks.service`: Conditionally formats disks based on kernel cmdline, always mounts

**Module Pattern**: All custom modules follow:
```nix
{ config, lib, ... }:
with lib;
let cfg = config.namespace.module; in
{
  options.namespace.module = { ... };
  config = mkIf cfg.enable { ... };
}
```

**Overlay Pattern**: Self/super pattern for package overrides:
```nix
self: super: {
  packageName = super.packageName.override { ... };
}
```

**Disko Integration**: The `provisioning.disks` module wraps disko to:
- Disable `enableConfig` (we manage filesystems ourselves)
- Check kernel cmdline for `homelab.provision_disks=true` before formatting
- Always mount existing disks regardless of provisioning flag
- Create directories from `ensureDirs` option after mounting

## Directory Structure

```
.
├── default.nix                 # Main entry point, builds all targets
├── shell.nix                   # nix-shell: kubectl, virtctl, linstor for the cluster
├── ganeti/                     # Ganeti derivation and components
│   ├── default.nix            # Ganeti 3.x package with custom patches
│   ├── *.patch                # Compatibility and feature patches
│   ├── os-providers/
│   │   └── ganeti-os-pxe.nix # PXE boot OS provider
│   └── prometheus-exporter/   # Ganeti metrics exporter
├── ipxe/
│   └── netboot.ipxe           # Main iPXE boot menu script
├── nix/
│   ├── sources.json           # niv-managed dependencies
│   ├── sources.nix            # niv fetcher implementation
│   ├── default.nix            # nixpkgs with overlays
│   └── overlays/
│       ├── default.nix        # Overlay aggregator
│       ├── qemu.nix           # qemu-minimal (feature-trimmed QEMU)
│       ├── ovmf.nix           # OVMF-nosmm (Secure Boot UEFI firmware, no SMM)
│       ├── drbd.nix           # drbd-kernel-module, drbd-utils-9 (DRBD 9.x)
│       └── homelab.nix        # ganeti, drbd-reactor, ... in pkgs
├── nginx/
│   └── default.nix            # nginx container for MikroTik router
├── nixos/
│   ├── default.nix            # mkNetbuild function and class definitions
│   ├── classes/               # NixOS image configurations
│   │   ├── ganeti-node.nix   # Physical cluster node image
│   │   ├── adguard-home.nix  # DNS
│   │   ├── audiobookshelf.nix
│   │   ├── calibre-web.nix
│   │   ├── immich.nix        # Photos (PostgreSQL on /var)
│   │   ├── jellyfin.nix
│   │   ├── metrics.nix       # Prometheus/Grafana monitoring
│   │   ├── navidrome.nix
│   │   ├── nix-cache.nix     # Attic binary cache (nix-cache.homelab.tel)
│   │   ├── nix-builder.nix   # Stateless remote Nix builder (nix-builder1, 2, ...)
│   │   ├── paperless.nix
│   │   └── uptime-kuma.nix
│   ├── modules/               # Reusable NixOS modules
│   │   ├── common.nix        # Base configuration for all images
│   │   ├── common-vm.nix     # Base configuration for VMs
│   │   ├── netboot-nixpkgs-systemd.nix  # stage-1 squashfs store fetch/mount
│   │   ├── ganeti.nix        # Ganeti cluster module
│   │   ├── drbd-reactor.nix  # drbd-reactor (DRBD Prometheus exporter)
│   │   ├── cluster-config.nix# per-node values from hostname (/etc/default/cluster)
│   │   ├── k3s-cluster.nix   # k3s on the Ganeti nodes (role picked at boot)
│   │   ├── acme-nginx-reverse-proxy.nix  # ACME + nginx
│   │   ├── prometheus-ganeti-exporter.nix
│   │   └── provisioning/
│   │       ├── disks.nix     # Disk provisioning with disko
│   │       └── keys.nix      # SSH key provisioning
│   ├── layouts/
│   │   └── default.nix       # Disko disk layouts for VMs
│   └── secrets/
│       ├── secrets.nix       # Agenix secrets configuration
│       └── rekey.sh          # Re-encrypt secrets for all host keys
├── drbd-reactor/
│   └── default.nix            # drbd-reactor (LINBIT, Rust), not in nixpkgs
├── virt-launcher/
│   ├── default.nix            # KubeVirt virt-launcher image, all Nix (no base image)
│   ├── kubevirt.nix           # KubeVirt's launcher programs, built from source
│   ├── monitor-layer.py       # image layer holding the file capability
│   └── test.nix, test.sh      # podman checks, live migration between two images
├── piraeus-server/
│   └── default.nix            # LINSTOR image for Piraeus, all Nix (no base image)
├── nix-client/                # nix-cache client and remote builder setup (workstations)
├── virtctl/
│   └── default.nix            # virtctl release binary at the KubeVirt version
├── cluster-verify/            # k3s health check, `linstor` kubectl wrapper
└── k8s/                        # k3s auto-deploy manifests (services.k3s.manifests)
    ├── default.nix            # merges the files below
    ├── versions.nix           # KubeVirt/CDI versions (shared with virt-launcher/)
    ├── kubevirt.nix           # KubeVirt + CDI, `ganeti` VM preference
    ├── multus.nix             # Multus + ovs-cni, VLAN networks lan98/lan99
    ├── snapshot-controller.nix# CSI snapshot CRDs + controller
    ├── piraeus.nix            # Piraeus operator, satellites, StorageClasses
    ├── monitoring.nix         # kube-state-metrics + Prometheus agent -> metrics VM
    └── vms/
        └── default.nix        # KubeVirt VMs (namespace `vms`), e.g. navidrome
```

## Critical Dependencies and Constraints

### Python Version

Ganeti builds against the default `python3` (3.14 on the current pin). The
historical "Python 3.11 because of asyncore" constraint no longer applies:
Ganeti master dropped asyncore. Python compatibility problems on a nixpkgs
bump show up in `nix-build -A ganeti` (its test suite always runs).

### Patch Management

Ganeti has 14 patches in `ganeti/default.nix`:

**Upstream patches** (from ganeti-rpm project):
- `ganeti-2.16.1-fix-new-cluster-node-certificates.patch`
- `ganeti-3.0.0-qemu-migrate-set-parameters-version-check.patch`
- `ganeti-3.0.2-kvm-qmp-timeout.patch`

**Nix / toolchain compatibility patches**:
- `ganeti-3.0.2-make-daemons-scripts-executable.patch`
- `ganeti-3.0.2-makefile-am.patch`
- `ganeti-3.0.2-do-not-link-when-running-ssh-cmds.patch`
- `ganeti-3.0.2-disable-incompatible-pytests.patch`
- `ganeti-3.1-bitarray-compat.patch`: Python bitarray API changes
- `ganeti-3.1-do-not-reset-env-when-updating-master-ip.patch`: Environment handling
- `ganeti-3.1-pandoc-3.6-man-rst.patch`: Documentation generation
- `ganeti-3.1-disable-ssh-sandbox-pytests.patch`
- `ganeti-3.1-pytest-unit-conftest.patch`

**Feature patches**:
- **`ganeti-3.1-drbd-compat.patch`**: DRBD 9.x compatibility via the kernel's drbd8 compat mode (CRITICAL)
- **`ganeti-3.1-ovn.patch`**: OVN NIC mode. Kept although the nodes no longer
  run OVN: it only calls `ovn-nbctl` for instances with OVN NICs

When updating Ganeti version:
1. Check if patches still apply cleanly
2. Test DRBD and Open vSwitch NICs specifically
3. Re-run full test suite

### Dependency Chain

```
ganeti <- {openvswitch (stock), drbd-utils-9, qemu-utils (stock),
           haskellPackages libs (stock, cached),
           pandoc / cabal-install / hscolour (stock, top-level)}
  drbd-utils-9 <- LINBIT drbd-utils git; drbd-kernel-module <- LINBIT drbd git
ganeti-node image <- {ganeti, qemu-minimal, OVMF-nosmm, drbd-*, drbd-reactor}
```

Ganeti deliberately does **not** depend on `qemu-minimal` or `OVMF-nosmm`:
the compiled-in default `kvm_path` is `/run/current-system/sw/bin/qemu-kvm`
and the firmware is exposed at `/etc/ganeti/ovmf/` (both provided by the
Ganeti NixOS module via `qemuPackage` / `ovmfPackage`), so changing either
does not rebuild Ganeti. `openvswitch` and `drbd-utils-9` are still build
inputs (PATH of the wrapped daemons), so bumping them does rebuild Ganeti.

### LVM and DRBD Interaction

Physical nodes must filter DRBD and loop devices from LVM scanning to prevent corruption:

```nix
environment.etc."/lvm/lvm.conf".text = lib.mkForce ''
  devices {
    filter = ["r|/dev/drbd[0-9]+|", "r|/dev/loop[0-9]+|"]
  }
'';
```

This is set in `nixos/classes/ganeti-node.nix`. Do NOT remove or modify without understanding implications.

The loop rule is for KubeVirt: kubelet attaches every block PVC to a loop
device on the pod's node. Without it the host auto-activated a running
guest's VG (`pool_state`) through that loop device; the active LVs kept the
loop device busy, so the virt-launcher pod hung in Terminating on VM stop
(`UnmapBlockVolume failed ... target is busy`). If that shows up again:
`for d in /sys/block/loop*/holders/*; do cat $d/dm/name; done` on the node,
then `vgchange -an <guest vg>`. Check the filter with
`pvscan --cache -aay /dev/loopN` ("rejected by filter config").

Because that `lvm.conf` is forced, it also spells out the
`thin-provisioning-tools` binaries (`thin_check` etc.). Without them LVM
refuses to activate the LINSTOR thin pool.

## Dependency Management

Dependencies are managed with [niv](https://github.com/nmattia/niv):

```bash
# Update all dependencies
niv update

# Update specific dependency
niv update nixpkgs
niv update disko
niv update agenix

# Add new dependency
niv add owner/repo

# Pin to specific revision
niv update nixpkgs -r abc123def
```

Current pinned dependencies (`nix/sources.json`):
- **nixpkgs**: nixpkgs-unstable (for latest QEMU, DRBD)
- **disko**: Disk partitioning (nix-community)
- **agenix**: Custom fork `dimitrijer/agenix-as-oneshot-service` for oneshot secret provisioning

`OVMF-nosmm` is built without `msVarsTemplate` (no `OVMF_VARS.ms.fd` with
Microsoft's keys pre-enrolled): on edk2 202611 that step hangs forever when
SMM is not required. To try it again after a nixpkgs bump, re-enable it in
`nix/overlays/ovmf.nix`. If the build sits in `edk2-vars-generator.py`, with
a `qemu-system-x86_64 -machine q35,accel=tcg` process at 100% CPU for more
than a few minutes, it is still broken. The 202611 `OVMF-nosmm` itself does
not boot either: under plain QEMU (q35 or pc, KVM or TCG) it never gets to its
boot manager, while nixpkgs' `OVMF` and `OVMFFull` do.

When updating nixpkgs:
1. Build Ganeti (`nix-build -A ganeti`): its test suite always runs, so this
   catches Python/Haskell incompatibilities as well as patches that no longer
   apply
2. Build the DRBD kernel module (pinned separately in `nix/overlays/drbd.nix`)
   against the new kernel:
   `nix-build -E 'with import ./nix { }; drbd-kernel-module linuxPackages'`
3. Check the dry run for packages unexpectedly built locally (see "Build Speed
   and Binary Cache Hygiene" below)
4. Test at least one full netboot image build
5. A QEMU change also changes KubeVirt's virt-launcher image
   (`virt-launcher-homelab`), and so does a libvirt or Go bump: run its podman
   checks (see "Same QEMU as Ganeti" below) before rolling the nodes

## Build Speed and Binary Cache Hygiene

Rebuilding `ganeti-node` after a nixpkgs bump should only compile what is
genuinely custom: ganeti (+ its tests), qemu-minimal, OVMF-nosmm, the
drbd module + utils, drbd-reactor, KubeVirt's launcher programs (~4 min of Go),
the LINSTOR and virt-launcher images, and the per-image
kernel-modules/initrd/squashfs steps. Everything else must come from
cache.nixos.org. Measure with:

```bash
nix-build --dry-run -A ganeti-node.netbuild 2>&1 | sed -n '/will be built/,/will be fetched/p'
```

Rules that keep it that way:

1. **Never override a stock nixpkgs attribute** (`qemu`, `qemu-utils`, `OVMF`,
   `OVMF-xen`, `drbd`, `linuxPackages`, python packages via
   `pythonPackagesExtensions`, ...). Hydra-cached packages depend on them at
   build time and every dependent gets rebuilt locally. Add a new attribute
   (`qemu-minimal`, `OVMF-nosmm`, `drbd-utils-9`) and reference it explicitly.
2. **Keep Ganeti on the default `haskellPackages`** and take Haskell *tools*
   from the top level (`pandoc`, `cabal-install`, `hlint`,
   `haskellPackages.hscolour`). Only the default GHC's package set is cached;
   pinning another GHC (as was done with 9.6 until 2026-09) compiles ~90
   libraries locally, pandoc included.
3. **Unfree packages are never cached**: prefer an upstream release binary
   over building from source (as was done for Nomad while it was in use).
4. Keep Ganeti's build inputs minimal; a QEMU/OVMF change must not rebuild it.
5. Host `nix.conf`: `cores = 0` so that a single big build (ganeti, qemu,
   OVMF) can use all CPUs; `max-jobs = 4` is a reasonable ceiling for 16 GB RAM.
6. **A build that "hangs" is usually a package missing from cache.nixos.org**
   (Hydra failed it for this pin), being built locally with a huge test
   suite. Find it with `find /nix/var/log/nix/drvs -mmin -60 -type f` (newest
   log = the running build) or the dry run above, confirm with
   `nix path-info --store https://cache.nixos.org <output path>`. Usually the
   right fix is bumping nixpkgs (Hydra has typically fixed it by then); if
   not, skip that package's tests with a scoped
   `overridePythonAttrs`/`overrideAttrs` on the consuming package, e.g.
   `services.paperless.package = pkgs.paperless-ngx.override { python3Packages = pkgs.python3Packages.overrideScope (...); }`.
   Remove the override again once the package is back in the cache, otherwise
   it keeps forcing a local build.

## Common Modification Patterns

### Adding a New Service VM

1. Create class file in `nixos/classes/myservice.nix`:

```nix
{ config, ... }:
{
  imports = [
    ../modules/common-vm.nix
    ../modules/acme-nginx-reverse-proxy.nix
    ../modules/provisioning/disks.nix
  ];

  disko.devices = (import ../layouts).mkLayout { };
  provisioning.disks.enable = true;

  services.myservice = {
    enable = true;
    # service-specific config
  };

  services.acme-nginx-reverse-proxy = {
    enable = true;
    domain = "myservice.homelab.tel";
    redirectDomains = [ "myservice" ];  # Optional short names
    upstreamPort = config.services.myservice.port;
  };
}
```

2. Add to `nixos/default.nix`:

```nix
{
  # ... existing classes
  myservice = mkNetbuild {
    className = "myservice";
    modules = [ ./classes/myservice.nix ];
  };
}
```

3. Build and deploy (`build-and-deploy.sh` discovers images from
   `default.nix`; nothing else to register):

```bash
./build-and-deploy.sh myservice
```

### Adding a Node to the Cluster

Edit `nixos/classes/ganeti-node.nix` in the `virtualisation.ganeti.nodes` attribute set:

```nix
nodes = {
  # ... existing nodes
  epsilon = {
    hostname = "epsilon";
    address = "10.1.100.6";
    secondaryAddress = "10.1.97.6";
    rootPubkey = "ssh-ed25519 AAAA... root@epsilon";
    hostPubkey = "ssh-rsa AAAA... root@epsilon";
  };
};
```

The SSH keys must be pre-generated and the `{hostname}.tar.gz` must exist on the boot server before the node boots.

The node also joins k3s: add its host key to `ganetiNodes` in
`nixos/secrets/secrets.nix` and to `rekey.sh`, then re-encrypt
(`./rekey.sh`) so it can decrypt `k3s-token.age`. It joins as a
`disable-etcd` server unless added to `services.k3s-cluster.etcdServers`.

### Modifying Ganeti Configuration

Common Ganeti options in `nixos/classes/ganeti-node.nix`:

```nix
virtualisation.ganeti = {
  enable = true;
  clusterAddress = "10.1.100.254";     # Floating IP
  clusterName = "gnt";                  # Short name
  domain = "homelab.tel";               # DNS domain
  vgName = "pool_gnt";                  # LVM VG for VMs
  primaryInterface = "enp0s31f6";       # Uplink
  secondaryInterface = "enp3s0";        # DRBD replication
  osProviders = [ pkgs.ganeti-os-pxe ];
  rapiUsers = [ {...} ];                # For monitoring
  adminUsers = [ "dimitrije" ];         # gnt-admin group
  qemuPackage = pkgs.qemu-minimal;      # qemu-kvm in the system profile
  drbdPackage = pkgs.drbd-utils-9;      # drbdadm/drbdsetup in the system profile
  ovmfPackage = pkgs.OVMF-nosmm.fd;     # exposed at /etc/ganeti/ovmf/
};
```

Changes require rebuilding and deploying ganeti-node image, then rebooting all physical nodes.

### Updating DRBD Version

1. Edit `nix/overlays/drbd.nix` (`kernelRev`/`utilsRev`, versions, hashes).
   The module is `drbd-kernel-module <kernelPackages>` (used from
   `boot.extraModulePackages` in `ganeti-node.nix`), the userland is
   `drbd-utils-9`. Do not turn these back into overrides of `drbd` /
   `linuxPackages`: xen's block scripts substitute `drbdadm`, so overriding
   `drbd` rebuilds xen, libvirt and libvirt-python.

   Keep both `CONFIG_DRBD_COMPAT_84=y` (8.4 metadata, `/proc/drbd`) and
   `CONFIG_DRBD_NL_DRBD1=y` (the 8.4 netlink family; separate since 9.3.5)
   in the module's `makeFlags`. Ganeti issues 8.4 command lines; without
   the 8.4 family every DRBD instance fails to start with "this is drbd-8.4
   command line syntax, but the DRBD kernel module does not serve the
   drbd-8.4 netlink family". DRBD 9 tooling (host drbd-utils, drbd-reactor,
   the LINSTOR satellite) then uses the `drbd2` family, so its drbd-utils
   must be >= 9.36 (check the piraeus-server image when bumping Piraeus).

   Local DRBD patches (re-check on every bump whether upstream has them):
   `drbd-9.3.3-compat84-forget-node-id.patch` and
   `drbd-9.3.5-diskless-primary-accept-newer-peer-uuids.patch` (refused
   promotions after a live migration between diskless nodes; the patch
   header has the analysis and a repro).

2. If Ganeti needs changes, update `ganeti/ganeti-3.1-drbd-compat.patch`

3. Rebuild Ganeti to verify compatibility:

```bash
nix-build -A ganeti
```

4. Rebuild ganeti-node image:

```bash
nix-build -A ganeti-node.netbuild
```

### Adding Custom QEMU Features

Edit `nix/overlays/qemu.nix` (`qemu-minimal`):

```nix
qemu-minimal = super.qemu.override {
  # Add feature flags
  spiceSupport = true;
  # etc.
}
```

Keep it a separate attribute: overriding `qemu`/`qemu-utils` rebuilds every
cached package whose tests use qemu-img (all the OpenStack python libraries).

### Modifying Disk Layouts

For VMs, edit `nixos/layouts/default.nix` `mkLayout` function:

```nix
mkLayout = { vgName ? "pool_state", homeSize ? "1G", swapSize ? "1G" }:
```

Parameters can be customized per-class:

```nix
disko.devices = (import ../layouts).mkLayout {
  homeSize = "10G";
  swapSize = "4G";
};
```

For physical nodes, disk layout is directly in `nixos/classes/ganeti-node.nix` (complex with LVM PVs on both NVMe and HDD).

## Boot and Provisioning Flow

Understanding this flow is critical for debugging boot issues:

1. **PXE Boot**: Physical machine's NIC requests DHCP + boot file
2. **iPXE Load**: MikroTik serves iPXE NBP, machine executes it
3. **Main Menu**: iPXE loads `http://boot.homelab.tel/nixos/by-mac/{mac}/ipxe`
4. **Class Script**: MAC-based symlink points to class-specific iPXE script
5. **Kernel Boot**: iPXE chainloads `bzImage` and `initrd` from class directory
6. **Disk Provisioning**: `provision-disks.service` checks kernel cmdline:
   - If `homelab.provision_disks=true`: Wipe disks, run disko format, mount
   - Else: Just mount existing filesystems
7. **Key Provisioning**: `provision-keys.service` downloads `{hostname}.tar.gz`:
   - Extracts `root_privkey` to `/root/.ssh/id_ed25519`
   - Extracts `host_privkey` to `/etc/ssh/ssh_host_rsa_key`
8. **SSHD Start**: Starts with provisioned host key
9. **Agenix**: Decrypts secrets using host key
10. **Services**: All other services start with secrets available

To trigger full disk reprovisioning on next boot, add to kernel cmdline:
```
homelab.provision_disks=true
```

### First-Boot RAM Floor (tmpfs squashfs constraint)

The `netboot-fetch-store` service downloads and mounts the squashfs store in
the **stage-1 initrd**, which runs *before* `provision-disks` has formatted the
disk. On a fresh VM the `/var` cache LV (`/dev/pool_state/var`) does not exist
yet, so the fetch falls through to downloading the store into the **root
tmpfs**. The root tmpfs defaults to **50% of RAM**, so the download fails with
`ENOSPC` — and the boot drops to emergency mode — whenever:

```
store.squashfs size  >  RAM / 2
```

Practical rule: **give every VM at least ~2× the squashfs size in RAM for its
first boot** (plus headroom for the running service). Check the store size with:

```bash
ls -lh $(nix-build -A <class>.netbuild --no-out-link)/by-class/<class>/store.squashfs
```

e.g. a 638 MB store needs a >1.3 GB tmpfs, so 1024 MB of RAM is not enough —
bump the instance to 2 GB. This pressure only exists on the **first** boot:
once disks are provisioned, subsequent boots mount the store from the on-disk
`/var/cache/netboot` cache instead of tmpfs. Remember to also pass
`homelab.provision_disks=true` on that first boot so the cache LV gets created.

Set instance memory in Ganeti with:

```bash
gnt-instance modify -B minmem=2g,maxmem=2g <instance>
```

## Nix Binary Cache and Remote Builders

skiff schedules builds, sends the heavy ones to mackinaw, and pushes every
output it ends up with (built here or there) to `nix-cache`.

- **`nix-cache`** (one VM): Attic at `https://nix-cache.homelab.tel`, cache
  name `homelab`. Metadata (including the cache's signing keypair) in a
  local PostgreSQL (`atticd` database), storage in `/var/lib/atticd`,
  both on the var LV. Attic skips paths already on cache.nixos.org, so it
  only stores custom builds; paths not pulled for 3 months are GC'd. The JWT
  signing secret is `nixos/secrets/atticd-env.age`
  (`ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64=...`).
  - Chunking is off (`chunking.nar-size-threshold = 0`). The module's
    default cuts NARs into ~64 KiB chunks with several commits each (44725
    chunks for one 3 GB compiler); pushes exhausted the DB pool and lookups
    failed with HTTP 500 after 30s. Without chunks the stock pool of 10
    connections (hard-coded upstream) is enough. PostgreSQL runs with
    `synchronous_commit = off`: attic commits every statement separately.
  - Alternatives (surveyed 2026-12): Celler, the active Attic fork, is the
    natural successor (own client, not in nixpkgs yet). niks3 needs S3 and
    PostgreSQL, harmonia and nix-serve-ng serve a persistent `/nix/store`
    (netboot images have none), ncps is mainly a pull-through proxy.
- **Workstation setup** (`nix-client/`): `sudo nix-client/setup.sh cache
  builders` enables both parts, leaving one out disables it. It adds
  `!include`s to `/etc/nix/nix.conf`. The post-build-hook only queues paths
  in `/var/spool/attic-push`; `attic-push.service` uploads them and
  `attic-push.timer` retries what failed (`journalctl -u attic-push`).
- **Builder: mackinaw** (Arch VM, 4 vCPUs, 24 GiB, persistent store), set up
  with `nix-client/setup-builder.sh`; user `nixbuild`, restricted to
  `nix-daemon --stdio`. `big-parallel` is a mandatory feature in
  `nix-client/machines`, so only derivations with `requiredSystemFeatures =
  [ "big-parallel" ]` go there (qemu, ganeti, OVMF, kubevirt-virt-launcher):
  a node core (i5-6500T) is half as fast as skiff's. Offloading frees skiff
  but is slower: ganeti took 8.5 min on mackinaw vs 5.6 on skiff (one run
  each, 2026-12), and more when mackinaw is busy with its own builds. Tag
  other heavy packages the same way.
- **`nix-builder`** (image, no instance at the moment): stateless `ssh-ng`
  builder VM, user `nixbuild`. `netboot-http.rwStoreOnDisk` puts the store's
  overlay upper layer on `/var/lib/netboot-rw-store` (wiped every boot)
  instead of tmpfs, and `build-dir` is `/var/lib/nix-build`. Client keys
  (`clientKeys`) and the cache public key (`cachePublicKey`) are set at the
  top of `nixos/classes/nix-builder.nix`.

## Secrets Management

Secrets use [agenix](https://github.com/ryantm/agenix) with custom oneshot service variant:

- Secrets defined in `nixos/secrets/secrets.nix`
- Encrypted with age using host public keys
- Decrypted by `agenix.service` (oneshot) after keys are provisioned
- Host keys must exist before agenix can decrypt

Common pattern in classes:

```nix
age.secrets.myservice-password = {
  file = ../secrets/myservice-password.age;
  owner = "myservice";
  group = "users";
  mode = "0400";
};

services.myservice.passwordFile = config.age.secrets.myservice-password.path;
```

Encrypting new secrets (requires `agenix` CLI):

```bash
agenix -e myservice-password.age
```

## Module Development Guidelines

### When to Create a Module

Create a new module in `nixos/modules/` when:
1. Configuration will be reused across multiple classes
2. Complex logic needs encapsulation (like provisioning)
3. External service integration needs standardization (like ACME + nginx)

Keep class-specific configuration in the class file.

### Module Structure Template

```nix
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.services.mymodule;
in
{
  options.services.mymodule = {
    enable = mkEnableOption "My Module";

    option = mkOption {
      type = types.str;
      default = "value";
      description = "Description";
    };
  };

  config = mkIf cfg.enable {
    # Implementation
    systemd.services.myservice = { ... };
  };
}
```

### Testing Modules Locally

Modules are tested by building a class that uses them:

```bash
# Quick syntax check
nix-instantiate --eval -E 'import ./nixos/modules/mymodule.nix'

# Full build test
nix-build -A test-class.netbuild
```

## Debugging Build Issues

### Common Build Failures

**Ganeti patches don't apply**:
```bash
# Check patch status
nix-build -A ganeti 2>&1 | grep -A 10 "patch"

# Apply patches manually to debug
cd /tmp
nix-build -A ganeti.src
cd result
patch -p1 < ~/git/homelab/ganeti/ganeti-3.1-drbd-compat.patch
```

**Python dependency issues**:
```bash
# Check available Python packages
nix-instantiate --eval -E 'with import ./nix {}; python3.pkgs.bitarray.version'

# Test Python environment
nix-build -A ganeti.buildInputs
```

**Overlay ordering issues**:
```bash
# Check final package
nix-instantiate --eval -E 'with import ./nix {}; qemu.version'

# See overlay application
nix-build -A ganeti --show-trace
```

**Disko formatting failures**:
- Check device paths match actual hardware
- Verify devices aren't mounted
- Look for LVM PV/VG conflicts: `pvs`, `vgs`

### Build Debugging Flags

```bash
# Show full trace
nix-build --show-trace

# Keep build directory on failure
nix-build --keep-failed
# Build dir will be printed, cd there to inspect

# Verbose output
nix-build -v

# Don't use binary cache (force local build)
nix-build --option substitute false
```

### Troubleshooting Boot Issues

**iPXE Problems**:
- Check iPXE menu timeout (5000ms default)
- Verify boot server reachability: `curl http://boot.homelab.tel`
- Check MAC-based routing: `/usb1-part1/http/nixos/by-mac/{mac}/ipxe`

**`netboot-fetch-store.service` fails / "Failed to start Fetch and mount netboot squashfs store"**:
- Most common cause on a fresh VM: **not enough RAM**. The store downloads into
  the root tmpfs (50% of RAM) on first boot, so `store.squashfs > RAM/2` fails
  with `ENOSPC`. See "First-Boot RAM Floor" above — bump the instance to ≥2× the
  store size.
- Otherwise verify the store is actually deployed:
  `curl -I http://boot.homelab.tel/nixos/by-class/{class}/store.squashfs`

**Provisioning Issues**:
- Verify kernel cmdline for `homelab.provision_disks=true`
- Check disko device paths match actual hardware
- Review systemd logs: `journalctl -u provision-disks`

**Key Issues**:
- Ensure `{hostname}.tar.gz` exists on boot server
- Check network connectivity before key download
- Verify service ordering: keys before sshd

## Open vSwitch

`br0` is an Open vSwitch bridge holding the uplink `enp0s31f6`; Ganeti
instance NICs are OVS ports on it (`mode=openvswitch,link=br0`, usually with
a VLAN tag). OVS is the stock nixpkgs `openvswitch` through the nixpkgs
`virtualisation.vswitch` module (enabled by the Ganeti module).

The nodes used to run OVN (northd on dalet, ovn-controller everywhere) with
ovn-bgp-agent and FRR advertising OVN networks to the router. All of that is
gone; only Ganeti's OVN patch remains (its `ovn_*` nicparams and the `kvm`
hvparam `ovn_nb_connection` exist, all empty). The running cluster has been
cleaned up: no OVN Ganeti networks, no `br-int`, and no `ovn-*` keys in the
OVS `Open_vSwitch` external_ids.

## Kubernetes (k3s), KubeVirt and Piraeus

k3s runs on the four Ganeti nodes next to Ganeti, both sharing KVM and the
host's DRBD 9 module (Ganeti drives it with the native DRBD 9 command
generator; resource names, minors and ports do not overlap).

**k3s** (`nixos/modules/k3s-cluster.nix`, configured in `ganeti-node.nix`):
- All nodes boot one image, so `k3s-config.service` writes
  `/run/k3s/config.yaml` at boot from `/etc/default/cluster`: aleph runs
  `cluster-init`, bet and gimel join as etcd members, dalet joins as a
  server with `disable-etcd` (3 etcd members; every node runs workloads).
- Token: `nixos/secrets/k3s-token.age` (agenix, 4 node host keys).
- State in `/var/lib/rancher` (persistent `/var`); etcd on `pool_gnt/k3s_etcd`
  (`provision-k3s-etcd-volume.service`), not the HDD.
- flannel VXLAN over `enp3s0` (UDP 8472; the 2.5 Gbit secondary network,
  tunnel endpoints 10.1.97.x), so pod traffic between nodes, KubeVirt live
  migrations included, shares the DRBD link; the node IP stays on `br0`.
  traefik, servicelb and local-storage
  are disabled. `KUBECONFIG=/etc/rancher/k3s/k3s.yaml` (root only;
  the `kubectl` and `virtctl` wrappers go through sudo for other users).
- API at a virtual IP: kube-vip (`k8s/kube-vip.nix`, DaemonSet on all four
  servers, ARP on `br0`, Lease `plndr-cp-lock` in kube-system) holds
  10.1.100.252 = `k8s.homelab.tel` (static DNS entry on the router;
  `ganeti-node.nix` `k8sApiVip`/`k8sApiName`, also in `tls-san`). Failover
  is immediate when the holder's pod stops cleanly, up to the 15 s lease
  when a node dies. `kubectl -n kube-system get lease plndr-cp-lock`
  shows the holder.
- Remote access (workstation): copy `/etc/rancher/k3s/k3s.yaml` from any
  server (root only; cluster-admin client certificate, renewed by k3s
  yearly: copy again when it expires), set `server:
  https://k8s.homelab.tel:6443`, and keep `tls-server-name: kubernetes`
  until a node image with the VIP in `tls-san` has booted. Tools:
  `nix-shell` in the repo (`shell.nix`): kubectl, virtctl at the cluster's
  KubeVirt version (release binary, hash to update with `k8s/versions.nix`)
  and `linstor` (a wrapper running the controller pod's client via
  `kubectl exec`); KUBECONFIG defaults to `~/.kube/config`.
- Health check: `cluster-verify` (`-q`: problems only; exit 1 on any
  ERROR), the `gnt-cluster verify` of the k3s cluster: API, nodes,
  workloads, pods, KubeVirt/CDI/Piraeus CRs, kube-vip lease, LINSTOR
  (nodes, pools, DRBD states, error reports), PVCs, VMs, k3s manifests
  failing to apply. In `nix-shell` and on the nodes (re-runs itself with
  sudo there). A VM stopped on purpose:
  `kubectl -n vms label vm <name> homelab.tel/stopped-ok=true` (also
  silences the KubeVirtVMNotRunning alert).
- CoreDNS forwards to the host's `/run/systemd/resolve/resolv.conf`. It only
  lists the router because br0 has `DNSDefaultRoute = true` (`ganeti.nix`);
  with just the `~homelab.tel` routing domain the file has no nameserver and
  CoreDNS crash-loops with "no valid upstream addresses found".

**Add-ons** (`k8s/`): k3s applies every file in its manifests directory on
startup, so the manifests are re-applied on every boot. Upstream YAML is
pinned by hash. `nix-build -A k8s-manifests` renders them all into one
directory (`kubeconform -ignore-missing-schemas result/*.yaml` to check).
`pkgs.formats.yaml` writes `yes`/`no` strings unquoted (YAML 1.1 booleans
for Kubernetes): use a JSON `source` for such values (see `linstor-vm`).

**Piraeus** (`k8s/piraeus.nix`), adapted from Piraeus' Talos recipe:
- No `drbd-module-loader`: DRBD comes from the host
  (`drbd-kernel-module`, which must stay at or above the DRBD version the
  pinned Piraeus release expects). The host also loads
  `drbd_transport_tcp`, `dm_thin_pool`, `dm_snapshot` and `dm_crypt`.
  `/lib/modules` and `/usr/src` hostPath volumes are removed: they do not
  exist on NixOS.
- No `drbd-shutdown-guard`: it force-demotes *every* DRBD resource of the
  host at shutdown, Ganeti's included.
- LVM config from a ConfigMap (the host `lvm.conf` names `/nix/store`
  binaries); LVM backups in `/var/lib/linstor-lvm`.
- No `drbd-reactor` sidecar: the host `drbd-reactor` (:9942) already exports
  all DRBD resources, LINSTOR's included.
- Satellites use the host network; replication goes over `enp3s0`
  (10.1.97.0/24) through LINSTOR node interface `data` (registered by the
  `linstor-node-interfaces` Job) and `PrefNic=data`.
- DRBD ports: LINSTOR 7000-7999, Ganeti 11000-14999. Satellites listen on
  3366/3367 in the host network (open in the firewall: the controller
  connects to them from whichever node it runs on).
- StorageClasses: `linstor-r2` (default; 2 replicas + diskless tie-breaker)
  and `linstor-vm` (use with RWX `Block` PVCs so KubeVirt VMs can
  live-migrate). `linstor-snapshots` VolumeSnapshotClass. Do not set
  `allow-two-primaries` on a class: linstor-csi has LINSTOR enable it on an
  RWX block volume only while it is attached on two nodes (a live
  migration) and drop it ~10 s after, as Ganeti does.
- DRBD options as in Ganeti: the `LinstorCluster` CR sets controller-level
  `DrbdOptions/...` properties (inherited by every resource, applied live)
  mirroring the Ganeti cluster's DRBD disk parameters (`gnt-cluster info`:
  `net-custom` buffers, `c-*` resync controller) and the split-brain
  policies Ganeti hardcodes. Ganeti's `c-fill-target`/`c-max-rate` exceed
  DRBD's ranges (sector/KiB units); LINSTOR gets DRBD's maxima instead.
  Check with `drbdsetup show <res> --show-defaults` on a Ganeti (`resourceN`)
  and a LINSTOR (`pvc-...`) resource. Deliberately different: quorum +
  tie-breaker, auto-promote, Piraeus' `suspend-io`/`force-secondary`/
  `retry-connect`, internal metadata on thin LVs, HMAC/verify algorithms.
- `linstor-vm` replicas stay where they were placed: a VM may run on a node
  without a replica (diskless, I/O over the DRBD network), and LINSTOR does
  not move data after it. `DrbdOptions/auto-diskful` (which made disks follow
  their VM) is deliberately off: every move meant a full copy of the disk to
  the new node plus dropping a replica elsewhere, a lot of read/write churn.
  To move a replica by hand: `linstor r td <node> <res>` (diskless -> diskful
  on the VM's node), wait for `UpToDate`, then
  `linstor r td <old node> <res> --diskless` or `linstor r d <old node> <res>`.
- StorageClass parameters are immutable: to change them, delete the
  StorageClass first (existing PVCs are unaffected), otherwise k3s' apply
  fails and it re-applies every manifest every 15 s. LINSTOR CSI keeps an
  SC's properties on resource group `sc-<uuid>`; set new properties there
  too (`linstor rg set-property`) so existing volumes inherit them.

Number of data replicas: the StorageClass parameter
`linstor.csi.linbit.com/placementCount` (LINSTOR's place count; both
classes use 2 via `commonStorageClassParameters`). For VMs with 3 copies,
add a second VM class (e.g. `linstor-vm-r3`: the `linstor-vm` parameters
with `placementCount = "3"`) and select it in the VM's
`dataVolumeTemplates[].spec.storage.storageClassName`. With 3 diskful
replicas LINSTOR needs no diskless tie-breaker. Do not add a replica to a
single volume by hand (`linstor resource create`): its resource group still
says 2. To move an existing VM to 3 copies, copy its disk into a new
`linstor-vm-r3` volume (CDI DataVolume with the old PVC as source), or raise
the count for every volume of a class (`linstor rg modify sc-<uuid>
--place-count 3` + `linstor rg adjust sc-<uuid>`). Mind the 440G thin pools:
each replica costs space on one more node.

Diskless members: a `Diskless` resource with flag `TIE_BREAKER` holds no
data (no LV in `pool_gnt`) and only votes for quorum next to 2 replicas;
LINSTOR adds, moves and drops it as replicas move.

**LINSTOR image** (`piraeus-server/`, `nix-build -A piraeus-server-homelab`):
LINSTOR 1.36.0 (LINBIT's release jars) in an image built entirely by Nix, a
stand-in for `quay.io/piraeusdatastore/piraeus-server` with the same entry
point and paths. It is a `localhost/` image that no registry serves,
preloaded through `services.k3s.images`: before the manifests name a new
tag, import it on every node (`gunzip -c <image> | ssh <node> sudo k3s ctr
images import -`). Controller and satellites must run the same LINSTOR
version. `k8s/piraeus.nix` overrides the image of five containers:
`run-migration` and `linstor-controller` (LinstorCluster),
`setup-lvm-configuration` and `linstor-satellite`
(LinstorSatelliteConfiguration) and the `linstor-node-interfaces` Job.
Never put `udevadm` in the image (LINSTOR would wait for udev).

Backing up LINSTOR's database by hand: name the CRDs' storage version
(`kubectl get <plural>.<version>.internal.linstor.linbit.com -o yaml`). A
plain `kubectl get` returns another version and silently drops fields (e.g.
the DRBD ports), and LINSTOR refuses to start from such a copy. The image's
`runMigration` does it right before a schema upgrade (Secret
`linstor-backup-for-<controller pod>`).

LINSTOR CLI: `kubectl -n piraeus-datastore exec deploy/linstor-controller -- linstor ...`

**Cluster metrics** (`k8s/monitoring.nix`): a Prometheus in agent mode
(namespace `monitoring`) scrapes kubelet resource + cAdvisor metrics (per
node, pod and VM), KubeVirt (`kubevirt_vmi_*`), the LINSTOR controller
(`linstor_storage_pool_capacity_{free,total}_bytes`, thin pool fill) and
kube-state-metrics (`kube-system`), and remote-writes them with
`cluster="k3s"` to the `metrics` VM's Prometheus. That one has its
remote-write receiver on and accepts port 9090 from the four node IPs only
(`metrics.nix`; pod traffic leaving the cluster is masqueraded to the node
address). Host metrics, NVMe temperatures included
(`node_hwmon_temp_celsius{chip="nvme_nvme0"}`), come from node_exporter,
scraped by the VM directly. Check the agent's targets with
`kubectl -n monitoring exec deploy/prometheus-agent -- wget -qO-
localhost:9090/api/v1/targets`. Live usage without Prometheus:
`kubectl top nodes`, `kubectl top pods -n vms` (k3s' metrics-server);
reservations: `kubectl describe node` ("Allocated resources").

**Secondary networks** (`k8s/multus.nix`): Multus (thick plugin) wraps
flannel, and ovs-cni attaches extra interfaces to `br0` with an access VLAN.
NetworkAttachmentDefinitions `default/lan98` and `default/lan99` put a pod or
VM on the same L2 networks as Ganeti instances (no IPAM: the guest
configures its address, via cloud-init or the router's DHCP). Both are
adapted to k3s' CNI dirs (`/var/lib/rancher/k3s/data/cni`,
`/var/lib/rancher/k3s/agent/etc/cni/net.d`). Multus looks delegate plugins
up inside its own pod, and k3s' plugins are symlinks into
`/var/lib/rancher/k3s/data/<hash>/bin` and on into `/nix/store`, so the
daemon mounts both read-only at the same paths; without them every pod fails
to start with "failed to find plugin". Reserve the addresses KubeVirt VMs
use in Ganeti's pools (`gnt-network modify --add-reserved-ips`).

**KubeVirt** (`k8s/kubevirt.nix`): KubeVirt and CDI versions move together
(CDI 1.67 with KubeVirt 1.10). `evictionStrategy: LiveMigrate`: drain a node
(`kubectl drain --ignore-daemonsets --delete-emptydir-data <node>`) before
rebooting it, just as Ganeti instances are migrated off first.
`migrations.bandwidthPerMigration: 200Mi` (leaves ~800 Mbit/s of the
2.5 Gbit secondary network for DRBD): uncapped, QEMU overestimates its
bandwidth (zero pages, multifd) and pauses the VM for the whole memory copy
(~3.6 s instead of ~0.9 s for a 1 GiB guest on 1 Gbit). Post-copy is on
(`allowPostCopy`, `completionTimeoutPerGiB: 5`, like Ganeti's
`migration_caps=postcopy-ram`); it needs `vm.unprivileged_userfaultfd=1` on
the nodes (`ganeti-node.nix`). Measure a migration with the
source virt-launcher's "Migration info" log line (`Downtime:`,
`MemoryBandwidth:`). A VMIM's `spec.addedNodeSelector` picks the target.

**Ganeti-like VMs**: KubeVirt VMs are set up to look like Ganeti instances
(cluster `kvm` hvparams: q35, `cpu_type=Skylake-Client-v3`,
`disk_aio=threads`, `disk_cache=none`, VNC + USB tablet, NICs on br0 only).
Cluster-wide in the KubeVirt CR: `cpuModel: Skylake-Client-v3` (not
host-model, which adds vmx and ~30 host flags), no free page reporting,
`maxHotplugRatio: 1` (no maxmem/NUMA node), QEMU's SMBIOS strings. Per VM,
reference the `ganeti` VirtualMachineClusterPreference (1 socket x N cores,
`io: threads`, USB tablet, no hotplug SCSI controller, no pod NIC) and set
what a preference cannot:

```yaml
spec:
  preference: { kind: VirtualMachineClusterPreference, name: ganeti }
  template.spec:
    domain.devices:
      disks:      # Ganeti: serial = disk UUID; QEMU's default werror=enospc
      - { name: root, serial: <name>-root, errorPolicy: enospace, disk: { bus: virtio } }
      interfaces: # acpiIndex 1, 2, ... = Ganeti's acpi-index: guest sees eno1, eno2
      - { name: lan99, bridge: {}, acpiIndex: 1 }
    networks:
    - { name: lan99, multus: { networkName: default/lan99 } }
```

**PXE-booted (netboot) VMs** like the Ganeti service VMs: give the disk
`bootOrder: 1` and the NIC `bootOrder: 2`. KubeVirt only keeps a NIC's
option ROM (qemu-minimal's `efi-virtio.rom`, iPXE, as in Ganeti) when the
interface has a `bootOrder`; with one, libvirt passes `-boot strict=on`, so
the disk needs one too. As on Ganeti, SeaBIOS finds no boot sector on the
disk (empty, or an LVM PV after disko) and falls back to the NIC: iPXE ->
DHCP on lan98/lan99 -> the router's menu -> `by-mac/<mac>/ipxe`. The disk is
a blank DataVolume (`source: { blank: {} }`, `linstor-vm`, RWX `Block`); it
is `/dev/vda` for the class's disko layout. Everything else is set up as for
a Ganeti VM: the `by-mac` symlink, DHCP reservation and `{hostname}.tar.gz`
keys on the boot server, the First-Boot RAM Floor, and
`homelab.provision_disks=true` on the first boot (from the iPXE prompt via
`virtctl vnc`).

**VM definitions** (`k8s/vms/`, namespace `vms`): `mkVm { name; cores;
memory; mac; network; diskSize; diskSerial; uuid; }` renders a Ganeti-like
netboot VM (the settings above) and its disk PVC `<name>-root`; k3s applies
them on every boot. k3s' deploy controller also reverts live changes to the
fields a manifest sets, so VMs use `runStrategy: Manual` (with `Always`,
`virtctl stop` sets `Halted` and k3s restarts the VM). Never remove a VM's
entry to retire it (k3s may prune what disappears from a manifest, and
`linstor-vm` deletes the volume with the PVC): delete the VM explicitly. Set a production disk's PV to
`persistentVolumeReclaimPolicy: Retain` once it is bound. After editing,
`kubectl diff -f` the rendered files (`nix-build -A k8s-manifests`) against
the cluster before the next boot applies them.

Moving a Ganeti instance to KubeVirt (done for navidrome, calibre-web,
paperless, uptime-kuma, adguard-home, jellyfin, metrics, nix-cache):
1. `gnt-instance shutdown <name>` and `gnt-instance activate-disks <name>`:
   the disk is `/dev/drbdN` on the primary node. The copy runs there and
   LINSTOR puts one replica there, so if that node's thin pool lacks room,
   `gnt-instance failover <name>` first (instance down: it only swaps
   primary and secondary; check both sides are `UpToDate` with `drbdsetup
   status` after activating).
   Measure what the copy will write: count the non-zero 4 MiB blocks of
   `/dev/drbdN` (read-only, e.g. a `python3` loop comparing each block with
   zeros; ~1 min for 60 GiB). It must fit the target thin pools with room
   to spare (a full thin pool fails writes on every LINSTOR volume of that
   node). If it is far above what the guest's filesystems use (`df`):
   Ganeti never discards, so freed blocks keep old data (nix-cache: 56.8
   GiB non-zero, 5.7 GiB used). Boot the instance on Ganeti, stop its
   services, `dd if=/dev/zero of=<mount>/zero.fill bs=4M` on each
   filesystem until "No space left", `rm` + `sync`, shut down, measure again
   (nix-cache: 6.7 GiB; ~27 min for 53 GiB of zeros through DRBD).
2. Add the VM to `k8s/vms/` with the instance's MAC, vCPUs, memory, VLAN,
   disk size, disk serial (`gnt-instance info`: disk/0 UUID, first 20
   characters) and instance UUID, so DHCP, `by-mac`, keys and the guest's
   view stay the same. Apply only the PVC first.
3. Copy the disk with a privileged Job on the primary node: hostPath
   `/dev/drbdN` (`type: BlockDevice`) as the source, the PVC as a
   `volumeDevice`, `dd bs=4M conv=sparse,fsync`, then compare `sha256sum`
   of both (the virt-launcher image is preloaded and has coreutils:
   `imagePullPolicy: Never`; it runs as user 107 unless the Job sets
   `runAsUser: 0`). Pin the Job with a `nodeSelector`, not
   `nodeName`: `nodeName` skips the scheduler, so a `WaitForFirstConsumer`
   PVC never binds. 20 GiB (6.5 GB of data) took ~5 min plus ~4 min of
   checksums; the checksums read the whole disk twice (60 GiB: ~27 min in
   all).
4. Delete the Job (its pod holds the RWX volume), `gnt-instance
   deactivate-disks <name>`, apply the VM. Netboot to SSH took ~40 s.
   Then run `sudo fstrim -av` in the guest: the copy (and any later replica
   move) allocates blocks of deleted files too, and KubeVirt passes discards
   through to the thin LVs of both replicas (Ganeti's `discard=ignore` did
   not). navidrome went from ~10 to 2.8 GiB per replica, calibre-web from
   4.3 to 2.5 GiB. The guests' weekly `fstrim.timer` keeps it that way.
   Check the service itself, not only that it is active (e.g. nix-cache:
   fetch a narinfo + NAR of a path listed in attic's `object` table). Set
   the PV to `Retain`.
5. Keep the Ganeti instance `ADMIN_down` as a fallback (never start both:
   same MAC, diverging disks). To retire it: `gnt-instance remove <name>`,
   then `gnt-network modify <net> --add-reserved-ips <ip>` so Ganeti does not
   hand the address out again.

**Same QEMU as Ganeti** (`virt-launcher/`): virt-operator deploys
`pkgs.virt-launcher-homelab` instead of quay.io's virt-launcher
(`VIRT_LAUNCHER_IMAGE`, patched into `kubevirt-operator.yaml`). It is built
entirely by Nix: KubeVirt's launcher programs from source at the version in
`k8s/versions.nix`, nixpkgs' own libvirt, and `/usr/libexec/qemu-kvm` a
symlink to `qemu-minimal`, so VMs and Ganeti instances run the same store path
and KubeVirt's `q35` is Ganeti's `pc-q35-<qemu version>` (also HPET etc.).
virt-handler's node-labeller uses the image too, so node labels
(`machine-type.node.kubevirt.io/...`) come from qemu-minimal. The image
(~400 MB) is preloaded by `services.k3s.images` (imported at k3s start,
~2 min, pinned against image GC) and never pulled.

What the image has to get right:
- `virt-launcher-monitor` carries the file capability
  `cap_net_bind_service=ep`; without it no VM pod starts. Store paths cannot
  hold it, so `monitor-layer.py` writes that layer.
- nixpkgs' libvirt has its configuration in `/var/lib/libvirt`. The `hooks`
  link there makes it call KubeVirt's migration hook; without it migrations
  still work but skip KubeVirt's changes to the domain XML.
- Not in the image, as no VM uses them: TPM (swtpm), virtiofs, the passt
  network binding, Secure Boot. EFI without Secure Boot
  (`efi: { secureBoot: false }`) works, with nixpkgs' `OVMF`.

Consequences:
- The tag is `<kubevirt>-qemu<qemu>-<revision>`. Bump `revision` in
  `virt-launcher/default.nix` for a change that must reach running VMs
  without a KubeVirt or QEMU update; other rebuilds keep the tag, and each
  node runs the image it booted with.
- Rolling out a new tag: the first node booted into it re-applies the
  operator manifest. On nodes without the new image, virt-handler then waits
  in `Init:ErrImagePull` and VMs neither start nor migrate there, until they
  reboot. To avoid that, import the image on every node beforehand:
  `gunzip -c $(nix-build -A virt-launcher-homelab) | ssh <node> sudo k3s ctr
  images import -`. A k3s restart on a node still on the old node image
  applies the old manifest again (k3s applies all its manifests once when it
  starts).
- Live migration only works between launchers whose QEMU knows the VM's
  machine type: a QEMU bump keeps older `pc-q35-*` versions, so running VMs
  migrate; a VM keeps its machine version until restarted.
- Bumping KubeVirt: update `k8s/versions.nix`, the source `hash` in
  `virt-launcher/kubevirt.nix` and the virtctl `hash` in
  `virtctl/default.nix` and `shell.nix` together. Compare upstream's
  `cmd/virt-launcher/BUILD.bazel` between the two versions for new files or
  programs in the image.
- Check a new image without the cluster (needs podman and `/dev/kvm`):
  `podman load -i $(nix-build -A virt-launcher-homelab)`, then
  `$(nix-build -A virt-launcher-homelab.test)/bin/test-virt-launcher <image>
  [<image on the nodes>]`. With two images it diffs libvirt's capabilities,
  the domain XML, the QEMU command line and the hardware a Linux guest sees,
  and live-migrates between them in both directions.

Guest-visible differences that remain: SMBIOS family `KubeVirt` (KubeVirt
fills it in), no parallel port or empty SATA CD-ROM, `vmport=off`, a
different PCIe root-port layout, the guest-agent virtio-serial channel,
libvirt's iTCO watchdog action, no NIC option ROM unless the NIC has a
`bootOrder`, and
`discard=unmap` (deliberately: LINSTOR volumes are thin). Not guest-visible:
QEMU runs non-root and sandboxed under libvirt. To check, diff a VM's
QEMU `/proc/<pid>/cmdline` (`pgrep -f "guest=vms_<name>"` on its node) with
the command line the same settings produce elsewhere.

## Monitoring and Alerting

Who watches whom:

- **Uptime Kuma** (`uptime-kuma` VM) checks the services, nodes, k8s API
  VIP, boot server, Prometheus and Alertmanager, and sends Telegram
  messages itself. Monitors and the Telegram notification are Nix
  (`nixos/classes/uptime-kuma/monitors.nix`), synced by AutoKuma
  (`autokuma.service`, state in `/var/lib/autokuma`). Edit monitors there
  only: AutoKuma overwrites UI changes to the monitors it manages (listed
  in its state DB, not tagged) and deletes managed monitors that disappear
  from the file. A notification's `config` must list every key Uptime Kuma
  stores (e.g. `applyExisting`), or AutoKuma updates it on every sync.
  Secrets (Kuma login, Telegram, Ganeti RAPI password) are
  `AUTOKUMA__ENV__*` in `autokuma-env.age`, used as
  `{{ get_env(name='AUTOKUMA__ENV__X') }}` (single quotes: AutoKuma
  JSON-escapes values before rendering them).
- **Prometheus + Alertmanager** (`metrics` VM) alert to Telegram. Rules in
  `nixos/classes/metrics/alert-rules.nix` (promtool-checked at build time);
  they also scrape Uptime Kuma (`up{job="uptime-kuma"}`, API key in
  `uptime-kuma-metrics-key.age`). Silence: `amtool --alertmanager.url
  http://metrics.homelab.tel:9093 silence add alertname=... --duration 2h`
  (from the metrics VM or uptime-kuma; 9093 is open to those only).
- **Better Stack** (outside the homelab) watches the alerting itself: the
  always-firing `Watchdog` alert is routed to a Better Stack heartbeat
  (`betterstack-heartbeat-url.age`) every minute. No ping for period +
  grace (5 + 5 min) means Prometheus, Alertmanager, the metrics VM, the
  cluster or the home network is down; Better Stack then alerts by e-mail /
  app (not Telegram).
- **`cluster-verify`** (see k3s above) is the interactive check.

A VM stopped on purpose: `kubectl -n vms label vm <name>
homelab.tel/stopped-ok=true` (`KubeVirtVMNotRunning` and `cluster-verify`
skip it); remove the label (`homelab.tel/stopped-ok-`) when it runs again.

## Performance Tuning

Kernel parameters in `nixos/classes/ganeti-node.nix` optimized for DRBD replication:

```nix
boot.kernel.sysctl = {
  "net.ipv4.tcp_slow_start_after_idle" = 0;
  "net.core.rmem_max" = 56623104;
  "net.core.wmem_max" = 56623104;
  # ... see file for full list
};
```

These are from [LINBIT's DRBD performance testing](https://linbit.com/blog/independent-performance-testing-of-drbd-by-e4/). Do not modify without benchmarking.

## Quick Reference

### Important File Locations

| Task | File(s) |
|------|---------|
| Add Ganeti patch | `ganeti/default.nix`, `ganeti/*.patch` |
| Add service class | `nixos/classes/*.nix`, `nixos/default.nix` |
| Modify base config | `nixos/modules/common.nix` |
| Change disk layout | `nixos/layouts/default.nix` |
| Update dependencies | `niv update` (modifies `nix/sources.json`) |
| Customize QEMU | `nix/overlays/qemu.nix` (`qemu-minimal`) |
| Customize OVMF | `nix/overlays/ovmf.nix` (`OVMF-nosmm`) |
| Change boot menu | `ipxe/netboot.ipxe` |
| Manage secrets | `nixos/secrets/secrets.nix` |
| Add node to cluster | `nixos/classes/ganeti-node.nix` (nodes attr) |
| k3s roles / settings | `nixos/classes/ganeti-node.nix` (`services.k3s-cluster`) |
| Kubernetes add-ons | `k8s/*.nix` |

### Codebase Metrics

**Total Lines of Nix Code**: ~5500 lines across all .nix files (plus ~4000
lines of patches)

**Complexity Distribution**:
- Simple: Service classes (navidrome, calibre-web) - ~40 lines each
- Medium: Modules (provisioning, k3s-cluster, netboot) - ~100-300 lines
- Complex: ganeti.nix module, ganeti-node.nix, ganeti/default.nix - ~300-600 lines

**Key Patterns**:
1. **Module Pattern**: Options + mkIf config blocks
2. **Overlay Pattern**: self/super for package overrides
3. **Provisioning Pattern**: systemd oneshot services
4. **Class Pattern**: imports + disko + service config

## References

- **Ganeti Documentation**: https://docs.ganeti.org/
- **DRBD Documentation**: https://linbit.com/drbd-user-guide/
- **Disko Documentation**: https://github.com/nix-community/disko
- **Niv Documentation**: https://github.com/nmattia/niv
