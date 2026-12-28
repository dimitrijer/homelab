# Every package that is custom to this repository, in one overlay, so that
# `import ./nix { }` is the single package set shared by the standalone
# `nix-build -A ganeti` style targets and the NixOS images.
self: super: {
  ganeti = self.callPackage ../../ganeti {
    drbd = self.drbd-utils-9;
    # Ganeti's Haskell library dependencies. Keep this on the default compiler:
    # Hydra only caches Haskell libraries for `haskellPackages`, any other GHC
    # package set means compiling them all locally.
    haskellPackages = self.haskellPackages;
    hscolour = self.haskellPackages.hscolour;
  };

  ganeti-os-pxe = self.callPackage ../../ganeti/os-providers/ganeti-os-pxe.nix { };

  prometheus-ganeti-exporter = self.callPackage ../../ganeti/prometheus-exporter { };

  drbd-reactor = self.callPackage ../../drbd-reactor { };

  # KubeVirt's virt-launcher image running qemu-minimal (the Ganeti QEMU),
  # without a base image.
  virt-launcher-homelab = self.callPackage ../../virt-launcher { };

  # LINSTOR controller/satellite image for Piraeus, without a base image.
  piraeus-server-homelab = self.callPackage ../../piraeus-server { };

  # LINSTOR client run in the controller pod, and the cluster health check.
  linstor-kubectl = self.callPackage ../../cluster-verify/linstor.nix { };
  cluster-verify = self.callPackage ../../cluster-verify { };

  # virtctl matching the deployed KubeVirt (upstream release binary).
  virtctl = self.callPackage ../../virtctl { };

  # atticd with a configurable database pool (`database.max-connections`,
  # default 32). Upstream hard-codes sqlx's default of 10, which concurrent
  # pushes exhaust, failing lookups with HTTP 500.
  attic-server-homelab = super.attic-server.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../../attic/attic-server-max-connections.patch ];
  });
}
