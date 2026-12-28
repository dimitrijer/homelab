# Versions shared between the k8s manifests and images built from this
# repository (virt-launcher/). CDI minor versions are released in lockstep
# with KubeVirt (CDI 1.67 <-> KubeVirt 1.10): bump them together, and update
# the source hash in virt-launcher/kubevirt.nix and the virtctl hashes in
# virtctl/default.nix and shell.nix.
{
  kubevirt = "v1.10.0";
  cdi = "v1.67.0";
}
