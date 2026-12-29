# The KubeVirt programs of the virt-launcher image, built from source. The Go
# programs link against nixpkgs' libvirt, the C ones are static:
# container-disk is copied out of the image and run in other containers.
{ lib, buildGoModule, fetchFromGitHub, glibc, libvirt, pkg-config }:

let
  # virt-handler talks to virt-launcher over a versioned gRPC API, so this is
  # the version of the deployed KubeVirt release.
  gitVersion = (import ../k8s/versions.nix).kubevirt;
in
buildGoModule {
  pname = "kubevirt-virt-launcher";
  version = lib.removePrefix "v" gitVersion;

  # Offloaded to the remote builders (nix-client/setup.sh).
  requiredSystemFeatures = [ "big-parallel" ];

  src = fetchFromGitHub {
    owner = "kubevirt";
    repo = "kubevirt";
    tag = gitVersion;
    hash = "sha256-u751R3855L2A3kLXryRmh1gg+oh2gFYwpBfOLh1Vtcs=";
  };
  vendorHash = null; # vendored upstream

  subPackages = [
    "cmd/virt-launcher"
    "cmd/virt-launcher/libvirt-hook-client"
    "cmd/virt-freezer"
    "cmd/virt-probe"
    "cmd/virt-tail"
  ];
  tags = [ "selinux" ];
  ldflags = [
    "-X kubevirt.io/client-go/version.gitVersion=${gitVersion}"
    "-X kubevirt.io/client-go/version.gitCommit=${gitVersion}"
    "-X kubevirt.io/client-go/version.gitTreeState=clean"
  ];

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ libvirt ];

  # The tests need a cluster or upstream's Bazel setup.
  doCheck = false;

  postBuild = ''
    $CC -O2 -Wall -Wextra -static -L${glibc.static}/lib \
      cmd/virt-launcher-monitor/main.c -o virt-launcher-monitor
    $CC -O2 -static -L${glibc.static}/lib \
      cmd/container-disk-v2alpha/main.c -o container-disk
  '';

  postInstall = ''
    install -m 0755 -t $out/bin virt-launcher-monitor container-disk
    install -m 0755 -t $out/bin cmd/virt-launcher/node-labeller/node-labeller.sh
    install -m 0644 -D -t $out/share/virt-launcher \
      cmd/virt-launcher/{qemu,virtqemud,nsswitch}.conf
  '';

  meta = {
    description = "KubeVirt's per-VM launcher and its helpers";
    homepage = "https://kubevirt.io";
    license = lib.licenses.asl20;
    platforms = [ "x86_64-linux" ];
  };
}
