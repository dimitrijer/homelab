# KubeVirt's virt-launcher with the QEMU of the Ganeti nodes: upstream's
# image (CentOS Stream 9, libvirt, qemu-kvm 10.1 with RHEL machine types)
# plus a layer that replaces /usr/libexec/qemu-kvm, the emulator libvirt
# uses, with qemu-minimal. KubeVirt VMs and Ganeti instances then run the
# same QEMU binary (same store path) with the same machine types (q35 =
# pc-q35-<qemu version>).
#
# The image is preloaded into k3s' containerd from the node image
# (services.k3s.images); virt-operator is pointed at it through
# VIRT_LAUNCHER_IMAGE (k8s/kubevirt.nix). The localhost/ name is never pulled.
#
# SeaBIOS comes from qemu-minimal's own data directory, like Ganeti's. The
# image's /usr/share/qemu/firmware descriptors (CentOS edk2) are only used
# for EFI boot.
{ lib, dockerTools, qemu-minimal }:

let
  kubevirtVersion = (import ../k8s/versions.nix).kubevirt;

  # Must be the virt-launcher of the deployed KubeVirt release: virt-handler
  # talks to virt-launcher over a versioned gRPC/socket API.
  base = dockerTools.pullImage {
    imageName = "quay.io/kubevirt/virt-launcher";
    imageDigest = "sha256:e8ac130526a7ca76c93127cbe005e0c9d155361dfe3a16eaf8d3bb6fc8d659d1";
    hash = "sha256-72rGVgtSmrnyMD7AqTc8eCf7V6Ucct2u54hTwgPo4LA=";
    finalImageName = "quay.io/kubevirt/virt-launcher";
    finalImageTag = kubevirtVersion;
  };
in
dockerTools.buildLayeredImage {
  name = "localhost/kubevirt/virt-launcher-homelab";
  tag = "${kubevirtVersion}-qemu${qemu-minimal.version}";
  fromImage = base;
  # Not `contents`: that would link qemu-minimal's bin/ and share/ into the
  # image root, on top of CentOS' /bin -> usr/bin. The symlink alone pulls
  # qemu-minimal's closure into the image.
  extraCommands = ''
    mkdir -p usr/libexec
    ln -s ${qemu-minimal}/bin/qemu-system-x86_64 usr/libexec/qemu-kvm
  '';
  passthru = { inherit base kubevirtVersion; };
}
