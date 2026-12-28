# pieces only, no image: tools env, C binaries, cap test layer
let
  pkgs = import /home/dimitrije/git/homelab/nix { };
  inherit (pkgs) lib; bins = import ./go.nix;
in rec {
  cbins = pkgs.runCommandCC "kv-cbins" { buildInputs = [ pkgs.glibc.static ]; } ''
    mkdir -p $out/bin
    $CC -O2 -Wall -Wextra -static ${bins.src}/cmd/virt-launcher-monitor/main.c -o $out/bin/virt-launcher-monitor
    $CC -O2 -static ${bins.src}/cmd/container-disk-v2alpha/main.c -o $out/bin/container-disk
  '';
  capbase = pkgs.runCommand "capbase.tar" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    python3 ${./caplayer.py} $out ${cbins}/bin/virt-launcher-monitor
  '';
  tools = pkgs.buildEnv {
    name = "vl-tools"; pathsToLink = [ "/bin" ];
    paths = with pkgs; [ bashInteractive coreutils gnugrep gnused gawk findutils gnutar gzip procps util-linux.bin nftables libisoburn (lib.getBin libcap) dmidecode ];
  };
  # Everything but the store paths: symlinks into /nix/store, which the test bind-mounts from the host.
  skeleton = pkgs.dockerTools.buildLayeredImage {
    name = "localhost/vlstudy-skel"; tag = "1"; fromImage = capbase; includeStorePaths = false;
    extraCommands = ''
      mkdir -p usr/bin usr/libexec usr/sbin etc/libvirt/hooks run tmp home/qemu nix/store \
        var/log/libvirt/qemu var/cache/libvirt/qemu var/lib/libvirt/{boot,images,filesystems,swtpm,qemu/nvram} var/lib/swtpm-localca
      chmod 1777 tmp
      ln -s ../run var/run; ln -s usr/bin bin; ln -s usr/sbin sbin
      for f in ${tools}/bin/*; do ln -s "$f" usr/bin/; done
      for f in virt-launcher virt-freezer virt-probe virt-tail; do ln -s ${bins}/bin/$f usr/bin/$f; done
      ln -s ${cbins}/bin/container-disk usr/bin/container-disk
      install -m 0555 ${bins.src}/cmd/virt-launcher/node-labeller/node-labeller.sh usr/bin/node-labeller.sh
      ln -s ${pkgs.qemu-minimal}/bin/qemu-img usr/bin/qemu-img
      ln -s ${pkgs.qemu-minimal}/bin/qemu-system-x86_64 usr/libexec/qemu-kvm
      ln -s ${pkgs.libvirt}/bin/virsh usr/bin/virsh
      ln -s ${pkgs.libvirt}/sbin/virtqemud usr/sbin/virtqemud
      ln -s ${pkgs.libvirt}/sbin/virtlogd usr/sbin/virtlogd
      cp ${bins.src}/cmd/virt-launcher/{qemu,virtqemud,nsswitch}.conf etc/libvirt/ && mv etc/libvirt/nsswitch.conf etc/
      cp ${pkgs.libvirt}/var/lib/libvirt/virtlogd.conf etc/libvirt/
      ln -s ${bins}/bin/libvirt-hook-client etc/libvirt/hooks/qemu
      ln -s /etc/libvirt/hooks var/lib/libvirt/hooks
      printf 'root:x:0:0:root:/root:/bin/bash\nqemu:x:107:107:user:/home/qemu:/bin/bash\n' > etc/passwd
      printf 'root:x:0:\nqemu:x:107:\n' > etc/group
    '';
    config = { Env = [ "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" ]; };
  };
}
