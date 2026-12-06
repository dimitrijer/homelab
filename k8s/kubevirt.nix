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
        # Without a cap QEMU's bandwidth estimate is wildly inflated early in
        # a (multifd, 8 streams) migration: zero pages go out almost for free,
        # so it measured ~27 Gbit/s on a 1 Gbit link, concluded the rest would
        # fit into the 300 ms downtime budget, paused the VM right away and
        # copied all of its memory while paused (3.6-3.9 s downtime for a
        # 1 GiB guest). With a cap below the link speed the estimate stays
        # realistic and pre-copy does its job (~0.9 s at 100Mi over 1 Gbit).
        # Migrations use the pod network, i.e. flannel over the 2.5 Gbit
        # secondary network (enp3s0), shared with DRBD replication of Ganeti
        # and LINSTOR: 200Mi (~1.7 Gbit/s) leaves ~800 Mbit/s for DRBD.
        migrations = {
          bandwidthPerMigration = "200Mi";
          # Like Ganeti's migration_caps=postcopy-ram: a VM that dirties
          # memory faster than it can be copied still migrates, by switching
          # to post-copy (the guest runs on the target and pulls the remaining
          # pages on demand). Needs vm.unprivileged_userfaultfd=1 on the nodes.
          # A network failure during post-copy loses the VM.
          allowPostCopy = true;
          # KubeVirt switches to post-copy when the completion timeout expires
          # (Ganeti: after 2 pre-copy passes). 5 s/GiB is about two passes at
          # the bandwidth cap; idle VMs still finish in pre-copy before that.
          # A 1 GiB guest rewriting 600 MiB nonstop went post-copy after
          # ~12 s with a 176 ms pause. (Ganeti's migration_downtime=30 needs
          # the MigrationDowntimeTuning feature gate here and did not shorten
          # the pause, so KubeVirt's default stays.)
          completionTimeoutPerGiB = 5;
        };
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
