# KubeVirt and the Containerized Data Importer (CDI), as k3s auto-deploy
# manifests (services.k3s.manifests). CDI minor versions are released in
# lockstep with KubeVirt (CDI 1.67 <-> KubeVirt 1.10): bump them together.
{ fetchurl }:

let
  kubevirtVersion = "v1.10.0";
  cdiVersion = "v1.67.0";
in
{
  # Upstream operator manifests (namespace, CRDs, RBAC, operator deployment).
  kubevirt-operator.source = fetchurl {
    url = "https://github.com/kubevirt/kubevirt/releases/download/${kubevirtVersion}/kubevirt-operator.yaml";
    hash = "sha256-rTbr+KqyBsU44XRumsKVy3rEc0idwnuZpiJaF5Fem/I=";
  };

  kubevirt.content = {
    apiVersion = "kubevirt.io/v1";
    kind = "KubeVirt";
    metadata = {
      name = "kubevirt";
      namespace = "kubevirt";
    };
    spec = {
      certificateRotateStrategy = { };
      imagePullPolicy = "IfNotPresent";
      configuration = {
        developerConfiguration.featureGates = [ ];
        # Draining a node (e.g. before rebooting it into a new image)
        # live-migrates its VMs instead of shutting them down. Needs RWX
        # disks, i.e. the linstor-vm StorageClass.
        evictionStrategy = "LiveMigrate";
      };
      # Move running VMs onto new virt-launcher versions by live migration.
      workloadUpdateStrategy.workloadUpdateMethods = [ "LiveMigrate" ];
    };
  };

  cdi-operator.source = fetchurl {
    url = "https://github.com/kubevirt/containerized-data-importer/releases/download/${cdiVersion}/cdi-operator.yaml";
    hash = "sha256-nyGqGm/Kn6T0qlf0Hlx2LwOb1lZFIG+8IPaR/yOuhwM=";
  };

  cdi.content = {
    apiVersion = "cdi.kubevirt.io/v1beta1";
    kind = "CDI";
    metadata.name = "cdi";
    spec = {
      imagePullPolicy = "IfNotPresent";
      # Import into the volume on the node that will run the VM, so that
      # LINSTOR places a replica there (WaitForFirstConsumer).
      config.featureGates = [ "HonorWaitForFirstConsumer" ];
      infra.nodeSelector."kubernetes.io/os" = "linux";
      workload.nodeSelector."kubernetes.io/os" = "linux";
    };
  };
}
