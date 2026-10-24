# Every package that is custom to this repository, in one overlay, so that
# `import ./nix { }` is the single package set shared by the standalone
# `nix-build -A ganeti` style targets and the NixOS images.
self: super: {
  ovn = self.callPackage ../../ovn { };

  openstackPythonPackages = import ../../openstack { pkgs = self; };

  ovn-bgp-agent = self.callPackage ../../ovn-bgp-agent {
    inherit (self) openstackPythonPackages;
    ovs = self.ovn;
  };

  ganeti = self.callPackage ../../ganeti {
    openvswitch = self.ovn;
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

  # atticd with a configurable database pool (`database.max-connections`,
  # default 32). Upstream hard-codes sqlx's default of 10, which concurrent
  # pushes exhaust, failing lookups with HTTP 500.
  attic-server-homelab = super.attic-server.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../../attic/attic-server-max-connections.patch ];
  });
}
