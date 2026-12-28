let pkgs = import /home/dimitrije/git/homelab/nix { }; in
pkgs.buildGoModule {
  pname = "kubevirt-launcher-bins"; version = "1.10.0";
  src = pkgs.fetchzip { url = "https://github.com/kubevirt/kubevirt/archive/refs/tags/v1.10.0.tar.gz"; hash = "sha256-u751R3855L2A3kLXryRmh1gg+oh2gFYwpBfOLh1Vtcs="; };
  vendorHash = null;
  subPackages = [ "cmd/virt-launcher" "cmd/virt-freezer" "cmd/virt-probe" "cmd/virt-tail" "cmd/virt-launcher/libvirt-hook-client" ];
  tags = [ "selinux" ];
  nativeBuildInputs = [ pkgs.pkg-config ];
  buildInputs = [ pkgs.libvirt ];
  doCheck = false;
  ldflags = [ "-X kubevirt.io/client-go/version.gitVersion=v1.10.0" "-X kubevirt.io/client-go/version.gitCommit=v1.10.0" "-X kubevirt.io/client-go/version.gitTreeState=clean" ];
}
