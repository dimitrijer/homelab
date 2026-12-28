# KubeVirt's virt-launcher image, built entirely by Nix: no CentOS base image.
# It stands in for quay.io/kubevirt/virt-launcher and keeps to its interface
# (paths, user 107, file capability). libvirt is nixpkgs' own, and
# /usr/libexec/qemu-kvm, the emulator libvirt finds, is qemu-minimal:
# KubeVirt VMs and Ganeti instances run the same QEMU binary (same store path)
# with the same machine types (q35 = pc-q35-<qemu version>).
#
# The image is preloaded into k3s' containerd from the node image
# (services.k3s.images); virt-operator is pointed at it through
# VIRT_LAUNCHER_IMAGE (k8s/kubevirt.nix). The localhost/ name is never pulled.
#
# What KubeVirt runs from this image: the VM pods (compute, guest-console-log
# and the container-disk init containers), hotplug attachment pods,
# virt-handler's node-labeller init container and the migration recovery Job
# (bash, ls).
#
# Left out compared to upstream, as no VM here uses it: swtpm (TPM), virtiofsd
# (virtiofs), passt (the passt network binding; libvirt's closure has it, but
# it is not in PATH), and Secure Boot, SEV and TDX firmware. A VM asking for
# one of them does not start.
{ lib, dockerTools, buildEnv, runCommand, callPackage, python3Minimal
, bashInteractive, coreutils, findutils, gawk, gnugrep, gnused, gnutar, gzip
, libisoburn, libvirt, procps, util-linux, OVMF, qemu-minimal }:

let
  kubevirtVersion = (import ../k8s/versions.nix).kubevirt;

  kubevirt = callPackage ./kubevirt.nix { };

  # Bump when the image changes in a way running VMs and virt-handler should
  # pick up without a KubeVirt or QEMU update. Other rebuilds (nixpkgs bumps
  # with the same QEMU) keep the tag on purpose: every node then runs the
  # image it booted with, instead of the first upgraded node rolling
  # virt-handler onto nodes that lack the image.
  revision = "1";

  monitorLayer = runCommand "virt-launcher-monitor-layer.tar"
    { nativeBuildInputs = [ python3Minimal ]; } ''
    python3 ${./monitor-layer.py} ${kubevirt}/bin/virt-launcher-monitor $out
  '';

  tools = buildEnv {
    name = "virt-launcher-tools";
    paths = [
      bashInteractive
      coreutils # cp for container-disk, sync for fsfreeze
      findutils
      gawk
      gnugrep
      gnused
      gnutar # kubectl cp
      gzip
      libisoburn # xorrisofs: cloud-init and ConfigMap disks
      procps
      util-linux.bin
    ];
    pathsToLink = [ "/bin" ];
    ignoreCollisions = false;
  };
in
dockerTools.buildLayeredImage {
  name = "localhost/kubevirt/virt-launcher-homelab";
  tag = "${kubevirtVersion}-qemu${qemu-minimal.version}-${revision}";
  fromImage = monitorLayer;
  maxLayers = 100;

  # Not `contents`: its links would replace usr/bin, which holds
  # virt-launcher-monitor. The links alone pull in the closures.
  #
  # nixpkgs' libvirt has its sysconfdir in /var/lib. It must find the
  # migration hook there, or live migrations skip KubeVirt's changes to the
  # domain XML. qemu.conf is a copy because virt-launcher appends to it when
  # it runs as root.
  extraCommands = ''
    mkdir -p usr/bin usr/libexec usr/sbin usr/share/edk2/ovmf \
      etc/libvirt/hooks run tmp home/qemu root \
      var/log/libvirt/qemu var/cache/libvirt/qemu var/lib/swtpm-localca \
      var/lib/libvirt/{boot,images,filesystems,swtpm,qemu/nvram}
    chmod 1777 tmp
    ln -s usr/bin bin
    ln -s usr/sbin sbin
    # Relative: virt-handler resolves it through /proc/<pid>/root.
    ln -s ../run var/run

    ln -s ${tools}/bin/* usr/bin/
    ln -s ${kubevirt}/bin/{virt-launcher,virt-freezer,virt-probe,virt-tail} usr/bin/
    ln -s ${kubevirt}/bin/{container-disk,node-labeller.sh} usr/bin/
    ln -s ${libvirt}/bin/virsh usr/bin/
    ln -s ${libvirt}/bin/{virtqemud,virtlogd} usr/sbin/
    ln -s ${qemu-minimal}/bin/qemu-img usr/bin/
    ln -s ${qemu-minimal}/bin/qemu-system-x86_64 usr/libexec/qemu-kvm

    # For VMs with `efi: { secureBoot: false }`; none so far. nixpkgs' OVMF,
    # because the 202611 build of OVMF-nosmm hangs before its boot manager.
    ln -s ${OVMF.fd}/FV/OVMF_{CODE,VARS}.fd usr/share/edk2/ovmf/

    install -m 0644 ${kubevirt}/share/virt-launcher/nsswitch.conf etc/
    install -m 0644 ${kubevirt}/share/virt-launcher/{qemu,virtqemud}.conf etc/libvirt/
    install -m 0644 ${libvirt}/var/lib/libvirt/virtlogd.conf etc/libvirt/
    ln -s ${kubevirt}/bin/libvirt-hook-client etc/libvirt/hooks/qemu
    ln -s /etc/libvirt/{hooks,qemu.conf,virtqemud.conf} var/lib/libvirt/

    cat > etc/passwd <<EOF
    root:x:0:0:root:/root:/bin/bash
    qemu:x:107:107:user:/home/qemu:/bin/bash
    EOF
    cat > etc/group <<EOF
    root:x:0:
    qemu:x:107:
    EOF
    cat > etc/os-release <<EOF
    ID=nixos
    NAME="virt-launcher-homelab"
    VERSION_ID="${lib.trivial.release}"
    EOF
  '';

  config = {
    Entrypoint = [ "/usr/bin/virt-launcher" ];
    User = "107";
    Env = [ "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" ];
  };

  passthru = {
    inherit kubevirt kubevirtVersion monitorLayer tools;
    test = callPackage ./test.nix { };
  };
}
