# Kubernetes add-ons for the k3s cluster on the Ganeti nodes, in the shape
# of services.k3s.manifests: { <name> = { source = <file>; } or
# { content = <attrs>; }; }. k3s applies everything in its manifests
# directory on startup, so every (netboot) boot re-applies these. Resources
# applied before their CRDs exist are retried by k3s.
{ pkgs
  # Node name -> IP on the DRBD replication network.
, replicationAddresses
  # Virtual IP of the Kubernetes API (kube-vip).
, apiVip
}:

(import ./kubevirt.nix { inherit (pkgs) fetchurl runCommand virt-launcher-homelab; })
// (import ./multus.nix { inherit (pkgs) fetchurl runCommand; })
// (import ./snapshot-controller.nix { inherit (pkgs) fetchurl runCommand; })
// (import ./piraeus.nix {
  inherit (pkgs) fetchurl lib writeText piraeus-server-homelab;
  inherit replicationAddresses;
})
// (import ./vms { inherit (pkgs) writeText; })
// (import ./monitoring.nix { inherit (pkgs) fetchurl runCommand writeText lib; })
// (import ./kube-vip.nix { inherit apiVip; })
