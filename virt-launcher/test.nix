# Checks of a virt-launcher image with podman, without a cluster: see
# test.sh. The image is an argument, so that any two builds can be compared.
#
#   $(nix-build -A virt-launcher-homelab.test)/bin/test-virt-launcher \
#     <image> [<other image>]
{ writeShellApplication, writeScript, runCommand, makeInitrd, pkgsStatic, linux
, python3Minimal, diffutils, gnugrep, gnused, iproute2, libcap, util-linux }:

let
  # A guest that prints the hardware it sees on the serial console, then
  # counts: gaps in the count are the time it was paused.
  init = writeScript "init" ''
    #!${pkgsStatic.busybox}/bin/sh
    export PATH=${pkgsStatic.busybox}/bin
    mkdir -p /proc /sys
    mount -t proc proc /proc
    mount -t sysfs sysfs /sys
    echo "=== guest hardware"
    for f in /sys/class/dmi/id/*; do
      [ -f "$f" ] && echo "''${f##*/}: $(cat "$f")"
    done
    grep -m 5 -E '^(model name|cpu family|stepping|microcode|flags)' /proc/cpuinfo
    grep -c ^processor /proc/cpuinfo
    grep MemTotal /proc/meminfo
    (cd /sys/firmware/acpi/tables && md5sum $(ls -p | grep -v /))
    for d in /sys/bus/pci/devices/*; do
      echo "''${d##*/} $(cat $d/class $d/vendor $d/device $d/subsystem_vendor \
        $d/subsystem_device $d/revision | tr '\n' ' ')" \
        "acpi_index=$(cat $d/acpi_index 2>/dev/null)" \
        "rom=$([ -e $d/rom ] && echo yes)"
    done
    cat /sys/devices/system/clocksource/clocksource0/available_clocksource
    echo "=== end"
    i=0
    while :; do
      echo "tick $i $(cut -d' ' -f1 /proc/uptime)"
      i=$((i + 1))
      usleep 20000
    done
  '';

  guest = runCommand "virt-launcher-test-guest" { } ''
    mkdir $out
    cp ${linux}/bzImage $out/kernel
    cp ${makeInitrd { contents = [{ object = init; symlink = "/init"; }]; }}/initrd $out/initrd
  '';
in
writeShellApplication {
  name = "test-virt-launcher";
  # podman is the host's: it needs setuid newuidmap and the user's storage.
  runtimeInputs = [ python3Minimal diffutils gnugrep gnused iproute2 libcap util-linux ];
  runtimeEnv = { GUEST = "${guest}"; HOOK_SERVER = "${./test-hook-server.py}"; };
  text = builtins.readFile ./test.sh;
}
