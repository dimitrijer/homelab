let
  pkgs = import /home/dimitrije/git/homelab/nix { };
  inherit (pkgs) lib;
  bins = import ./go.nix;
  libvirt = pkgs.libvirt;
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
in
pkgs.dockerTools.buildLayeredImage {
  name = "localhost/vlstudy-nix"; tag = "proto"; maxLayers = 100;
  fromImage = capbase;
  extraCommands = ''
    mkdir -p usr/bin usr/libexec usr/sbin usr/share etc/libvirt/hooks run tmp home/qemu \
      var/log/libvirt/qemu var/cache/libvirt/qemu var/lib/libvirt/{boot,images,filesystems,swtpm,qemu/nvram} var/lib/swtpm-localca
    chmod 1777 tmp
    ln -s ../run var/run
    ln -s usr/bin bin; ln -s usr/sbin sbin
    for f in ${tools}/bin/*; do ln -s "$f" usr/bin/; done
    for f in virt-launcher virt-freezer virt-probe virt-tail; do ln -s ${bins}/bin/$f usr/bin/$f; done
    ln -s ${cbins}/bin/container-disk usr/bin/container-disk
    install -m 0555 ${bins.src}/cmd/virt-launcher/node-labeller/node-labeller.sh usr/bin/node-labeller.sh
    ln -s ${pkgs.qemu-minimal}/bin/qemu-img usr/bin/qemu-img
    ln -s ${pkgs.qemu-minimal}/bin/qemu-system-x86_64 usr/libexec/qemu-kvm
    ln -s ${libvirt}/bin/virsh usr/bin/virsh
    ln -s ${libvirt}/sbin/virtqemud usr/sbin/virtqemud
    ln -s ${libvirt}/sbin/virtlogd usr/sbin/virtlogd
    cp ${bins.src}/cmd/virt-launcher/{qemu,virtqemud}.conf etc/libvirt/
    cp ${libvirt}/var/lib/libvirt/virtlogd.conf etc/libvirt/ || touch etc/libvirt/virtlogd.conf
    ln -s ${bins}/bin/libvirt-hook-client etc/libvirt/hooks/qemu
    if [ -z "${toString (builtins.getEnv "NOHOOK")}" ]; then ln -s /etc/libvirt/hooks var/lib/libvirt/hooks; fi
    cp ${bins.src}/cmd/virt-launcher/nsswitch.conf etc/
    printf 'root:x:0:0:root:/root:/bin/bash\nqemu:x:107:107:user:/home/qemu:/bin/bash\n' > etc/passwd
    printf 'root:x:0:\nqemu:x:107:\n' > etc/group
  '';
  config = { Entrypoint = [ "/usr/bin/virt-launcher" ]; User = "107"; Env = [ "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" ]; };
}
