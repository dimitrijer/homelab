# Kubernetes add-ons for the k3s cluster on the Ganeti nodes, in the shape
# of services.k3s.manifests: { <name> = { source = <file>; } or
# { content = <attrs>; }; }. k3s applies everything in its manifests
# directory on startup, so every (netboot) boot re-applies these.
{ pkgs }:

(import ./kubevirt.nix { inherit (pkgs) fetchurl; })
