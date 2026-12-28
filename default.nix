{ system ? "x86_64-linux" }:

let
  sources = import ./nix/sources.nix;
  pkgs = import ./nix { inherit system; };

  netbuildClasses = import ./nixos/default.nix {
    inherit pkgs;
    disko = sources.disko;
    agenix = sources.agenix;
  };

  # A directory of deploy scripts, one per image, so that any subset of images
  # can be built with a single nix-build invocation (one evaluation, and Nix
  # schedules all builds together):
  #   ./result/<image>/bin/deploy
  mkDeployFarm = names: pkgs.linkFarm "netbuilds"
    (map (name: { inherit name; path = netbuildClasses.${name}.deploy; }) names);
in
{
  inherit (pkgs)
    ganeti
    ganeti-os-pxe
    drbd-reactor
    prometheus-ganeti-exporter
    virt-launcher-homelab
    piraeus-server-homelab
    cluster-verify;

  nginx = import ./nginx/default.nix { pkgs = pkgs.pkgsCross.aarch64-multiplatform; };

  # The k3s auto-deploy manifests of ganeti-node, rendered, e.g. for
  #   kubectl apply --dry-run=server -f result/
  k8s-manifests = pkgs.linkFarm "k8s-manifests"
    (pkgs.lib.mapAttrsToList (_: m: { name = m.target; path = m.source; })
      netbuildClasses.ganeti-node.configuration.services.k3s.manifests);

  inherit mkDeployFarm;
  imageNames = builtins.attrNames netbuildClasses;
  all = mkDeployFarm (builtins.attrNames netbuildClasses);
} // netbuildClasses
