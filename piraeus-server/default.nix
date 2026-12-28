# The LINSTOR container image Piraeus runs for the controller, the satellites
# and the client, built entirely by Nix: no Debian base image. It stands in for
# quay.io/piraeusdatastore/piraeus-server and keeps to its interface: the same
# entry point script, paths (/usr/share/linstor-server, /etc/linstor,
# /etc/drbd.d, ...) and arguments (startController, startSatellite,
# runMigration).
#
# drbd-utils is the host's drbd-utils-9, so it always matches the kernel
# module.
#
# Left out compared to upstream, as nothing here uses it: zfs, nvme-cli,
# lsscsi, multipath-tools, the web GUI and losetup-container (file-backed
# storage pools). There must be no `udevadm` in the image: LINSTOR waits for
# udev when it finds one, and upstream removes it for that reason.
{ lib, dockerTools, buildEnv, writeTextDir, runCommand, fetchurl, callPackage
, bashInteractive, coreutils, curl, cryptsetup, diffutils, drbd-utils-9
, e2fsprogs, findutils, gawk, gnugrep, gnused, gnutar, gzip, iproute2
, jdk25_headless, jre25_minimal, jq, kmod, kubectl, lvm2, openssl, procps, socat
, thin-provisioning-tools, unixtools, util-linux, xfsprogs, zstd }:

let
  # A Java runtime a quarter the size of the JDK: every standard module
  # (java.se) and the JDK's runtime ones, without its development tools.
  # jdk.jpackage in particular embeds binaries that refer to the full JDK.
  jre = (jre25_minimal.override {
    jdk = jdk25_headless;
    modules = [
      "java.se"
      "java.smartcardio"
      "jdk.accessibility"
      "jdk.attach"
      "jdk.charsets"
      "jdk.crypto.cryptoki"
      "jdk.crypto.ec"
      "jdk.dynalink"
      "jdk.hotspot.agent"
      "jdk.httpserver"
      "jdk.internal.jvmstat"
      "jdk.internal.md"
      "jdk.internal.vm.ci"
      "jdk.jcmd"
      "jdk.jfr"
      "jdk.jsobject"
      "jdk.localedata"
      "jdk.management"
      "jdk.management.agent"
      "jdk.management.jfr"
      "jdk.naming.dns"
      "jdk.naming.rmi"
      "jdk.net"
      "jdk.nio.mapmode"
      "jdk.sctp"
      "jdk.security.auth"
      "jdk.security.jgss"
      "jdk.unsupported"
      "jdk.unsupported.desktop"
      "jdk.xml.dom"
      "jdk.zipfs"
    ];
  }).overrideAttrs {
    outputChecks.out.disallowedReferences = [ jdk25_headless ];
  };

  linstor-server = callPackage ./linstor-server.nix { inherit jre; };
  linstor-client = callPackage ./linstor-client.nix { };
  k8s-await-election = callPackage ./k8s-await-election.nix { };
  thin-send-recv = callPackage ./thin-send-recv.nix { };

  # Bump when the image changes in a way the running pods should pick up
  # without a LINSTOR update. Other rebuilds (nixpkgs bumps) keep the tag on
  # purpose: every node then runs the image it booted with, instead of the
  # first upgraded node rolling the satellites of nodes that lack the image.
  revision = "1";

  entryScript = fetchurl {
    url = "https://raw.githubusercontent.com/piraeusdatastore/piraeus/efb048ef83c26e854b6829ccdf0d34b0120c60c1/dockerfiles/piraeus-server/entry.sh";
    hash = "sha256-Jf6NUr1YBUiBCJ81nk9KFd63Lv/YgLiDGv33sWllbSg=";
  };

  entry = runCommand "piraeus-entry" { buildInputs = [ bashInteractive ]; } ''
    install -D -m 0755 ${entryScript} $out/bin/piraeus-entry.sh
    patchShebangs --host $out/bin
  '';

  tools = buildEnv {
    name = "piraeus-server-tools";
    paths = [
      linstor-client
      k8s-await-election
      entry
      jre # java, keytool
      kubectl # database backup before a migration

      drbd-utils-9
      lvm2.bin
      lvm2.scripts
      thin-provisioning-tools
      thin-send-recv
      cryptsetup
      e2fsprogs.bin
      xfsprogs
      socat
      zstd

      bashInteractive
      coreutils
      curl
      diffutils
      findutils
      gawk
      gnugrep
      gnused
      gnutar
      gzip
      iproute2
      jq
      kmod
      openssl.bin
      procps
      unixtools.hostname
      util-linux.bin
    ];
    pathsToLink = [ "/bin" ];
    ignoreCollisions = false;
    postBuild = ''
      if [ -e $out/bin/udevadm ]; then
        echo "udevadm must not be in the image" >&2
        exit 1
      fi
    '';
  };

  # Defaults for running without Piraeus' ConfigMaps. The satellites get their
  # lvm.conf from an init container.
  etc = [
    (writeTextDir "etc/drbd.conf" ''
      include "drbd.d/global_common.conf";
      include "drbd.d/*.res";
    '')
    (writeTextDir "etc/drbd.d/global_common.conf" ''
      global { usage-count no; }
    '')
    # The satellite creates this file if it is missing, but its root
    # filesystem is read-only.
    (writeTextDir "etc/drbd.d/linstor-resources.res" ''
      include "/var/lib/linstor.d/*.res";
    '')
    (writeTextDir "etc/lvm/lvm.conf" ''
      activation { udev_sync=0 udev_rules=0 monitoring=0 }
      devices { global_filter="r|^/dev/drbd|" obtain_device_list_from_udev=0 }
    '')
    (writeTextDir "etc/os-release" ''
      ID=nixos
      NAME="piraeus-server-homelab"
      VERSION_ID="${lib.trivial.release}"
    '')
  ];
in
dockerTools.buildLayeredImage {
  name = "localhost/piraeus/piraeus-server-homelab";
  tag = "v${linstor-server.version}-${revision}";
  maxLayers = 100;

  contents = [ tools dockerTools.fakeNss dockerTools.caCertificates ] ++ etc;

  # Everything lives in /bin; the other names are for absolute paths (LVM's
  # /usr/sbin/thin_check, the pods' commands).
  extraCommands = ''
    mkdir -p usr/share run tmp var/lib/linstor var/lib/linstor.d var/lib/drbd \
      var/log/linstor-controller var/log/linstor-satellite etc/linstor
    chmod 1777 tmp
    ln -s bin sbin
    ln -s ../bin usr/bin
    ln -s ../bin usr/sbin
    ln -s ../run var/run
    ln -s ${linstor-server}/share/linstor-server usr/share/linstor-server
  '';

  config = {
    Entrypoint = [ "/usr/bin/k8s-await-election" "/usr/bin/piraeus-entry.sh" ];
    Cmd = [ "startSatellite" ];
    Env = [ "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" ];
    ExposedPorts = lib.genAttrs
      [ "3366/tcp" "3367/tcp" "3370/tcp" "3371/tcp" "3376/tcp" "3377/tcp" ]
      (_: { });
  };

  passthru = {
    inherit jre linstor-server linstor-client k8s-await-election thin-send-recv tools;
  };
}
