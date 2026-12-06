# Piraeus (LINSTOR on Kubernetes): operator, cluster, satellites, storage
# classes.
#
# The nodes are NixOS hosts that already run DRBD 9 for Ganeti, so the
# satellites are adapted the same way Piraeus documents for Talos:
#
#   - DRBD (and dm_thin_pool, drbd_transport_tcp, ...) is loaded by the host
#     (ganeti-node.nix), so the drbd-module-loader init container is removed,
#     together with the /lib/modules and /usr/src hostPath volumes it needs
#     (neither exists on NixOS, which would keep the pod from starting).
#   - drbd-shutdown-guard is removed: at shutdown it runs
#     `drbdsetup secondary --force` on *every* DRBD resource of the host,
#     which includes Ganeti's.
#   - The LVM config is a ConfigMap instead of the host's /etc/lvm: the host
#     lvm.conf points at /nix/store thin_check binaries that do not exist in
#     the satellite image. LVM metadata backups go to persistent /var (/etc
#     is tmpfs on netbooted nodes).
#   - The drbd-reactor sidecar is removed: with host networking it would
#     collide with the host's drbd-reactor on :9942, which already exports
#     metrics for all DRBD resources, LINSTOR's included.
#   - Satellites use the host network, so DRBD replication does not depend
#     on the satellite pod, and replicate over the secondary (DRBD) network
#     via a LINSTOR node interface named "data" (PrefNic).
{ fetchurl, lib, writeText, replicationAddresses }:

let
  operatorVersion = "v2.12.1";
  # LINSTOR client for the node-interface job; same image/tag the operator
  # deploys for the controller (config/manager/0_piraeus_datastore_images.yaml).
  linstorImage = "quay.io/piraeusdatastore/piraeus-server:v1.35.3";

  namespace = "piraeus-datastore";
  storagePool = "nvme-thin";
  replicationInterface = "data";

  commonStorageClassParameters = {
    "linstor.csi.linbit.com/storagePool" = storagePool;
    # With 4 nodes, LINSTOR adds a diskless tie-breaker for quorum.
    "linstor.csi.linbit.com/placementCount" = "2";
  };
in
{
  piraeus-operator.source = fetchurl {
    url = "https://github.com/piraeusdatastore/piraeus-operator/releases/download/${operatorVersion}/manifest.yaml";
    hash = "sha256-s7nKkGnTLvi2lugD46OYjgDHrmHGWm8cAtOhJxBR8lY=";
  };

  piraeus-cluster.content = {
    apiVersion = "piraeus.io/v1";
    kind = "LinstorCluster";
    metadata.name = "linstorcluster";
    # The released ha-controller (v1.3.4) bundles drbd-utils 9.34.3. Our
    # DRBD module serves the 8.4 netlink family for Ganeti and so reports
    # "version: 8.4.11 ... core: 9.3.5"; drbd-utils < 9.36 takes that for a
    # genuine DRBD 8.4, hands every command to drbdsetup-84, and
    # "drbdsetup status --json" fails (exit 20), crash-looping the agent.
    # Pin a development build with drbd-utils 9.36.1 (by digest, tag
    # sha-16b6c96, 2026-12-01) until a release ships drbd-utils >= 9.36;
    # then drop this override.
    spec.highAvailabilityController.podTemplate.spec.containers = [{
      name = "ha-controller";
      image = "quay.io/piraeusdatastore/piraeus-ha-controller@sha256:4ba41bf7d97c5fe3fe60701a13ee77bf3467066ffbe4f7d14d740de82dc9f21e";
    }];
  };

  piraeus-lvm-config.content = {
    apiVersion = "v1";
    kind = "ConfigMap";
    metadata = {
      name = "nixos-lvm-config";
      inherit namespace;
    };
    data."lvm.conf" = ''
      backup {
        backup = 1
        archive = 1
      }
    '';
  };

  piraeus-satellites.content = {
    apiVersion = "piraeus.io/v1";
    kind = "LinstorSatelliteConfiguration";
    metadata.name = "nixos-ganeti-nodes";
    spec = {
      ipFamilies = [ "IPv4" ];
      properties = [
        { name = "PrefNic"; value = replicationInterface; }
      ];
      storagePools = [
        {
          name = storagePool;
          # Created by provision-linstor-thinpool.service (ganeti-node.nix).
          lvmThinPool = {
            volumeGroup = "pool_gnt";
            thinPool = "linstor_thin";
          };
        }
      ];
      podTemplate.spec = {
        hostNetwork = true;
        initContainers = [
          { name = "drbd-module-loader"; "$patch" = "delete"; }
          { name = "drbd-shutdown-guard"; "$patch" = "delete"; }
        ];
        containers = [
          { name = "drbd-reactor"; "$patch" = "delete"; }
        ];
        volumes = [
          { name = "lib-modules"; "$patch" = "delete"; }
          { name = "usr-src"; "$patch" = "delete"; }
          { name = "run-systemd-system"; "$patch" = "delete"; }
          { name = "run-drbd-shutdown-guard"; "$patch" = "delete"; }
          { name = "systemd-bus-socket"; "$patch" = "delete"; }
          {
            name = "etc-lvm";
            hostPath = null;
            configMap.name = "nixos-lvm-config";
          }
          {
            name = "etc-lvm-backup";
            hostPath = {
              path = "/var/lib/linstor-lvm/backup";
              type = "DirectoryOrCreate";
            };
          }
          {
            name = "etc-lvm-archive";
            hostPath = {
              path = "/var/lib/linstor-lvm/archive";
              type = "DirectoryOrCreate";
            };
          }
        ];
      };
    };
  };

  # Registers the replication interface (secondary network) of every node
  # with LINSTOR; idempotent. The Job is garbage collected an hour after it
  # finishes and recreated (and so re-run) when k3s next applies manifests.
  piraeus-node-interfaces.content = {
    apiVersion = "batch/v1";
    kind = "Job";
    metadata = {
      name = "linstor-node-interfaces";
      inherit namespace;
    };
    spec = {
      backoffLimit = 100;
      ttlSecondsAfterFinished = 3600;
      template.spec = {
        restartPolicy = "OnFailure";
        containers = [{
          name = "linstor";
          image = linstorImage;
          env = [{ name = "LS_CONTROLLERS"; value = "http://linstor-controller.${namespace}.svc:3370"; }];
          command = [ "/bin/sh" "-ec" ];
          args = [ ''
            for spec in ${lib.concatStringsSep " " (lib.mapAttrsToList (node: ip: "${node}=${ip}") replicationAddresses)}; do
              node="''${spec%%=*}"
              ip="''${spec#*=}"
              # Fails (and the Job retries) until the satellite is registered.
              if linstor node interface list "$node" | grep -qw ${replicationInterface}; then
                linstor node interface modify "$node" ${replicationInterface} --ip "$ip"
              else
                linstor node interface create "$node" ${replicationInterface} "$ip"
              fi
            done
          '' ];
        }];
      };
    };
  };

  # Default class for ordinary PVCs.
  linstor-storageclass.content = {
    apiVersion = "storage.k8s.io/v1";
    kind = "StorageClass";
    metadata = {
      name = "linstor-r2";
      annotations."storageclass.kubernetes.io/is-default-class" = "true";
    };
    provisioner = "linstor.csi.linbit.com";
    allowVolumeExpansion = true;
    volumeBindingMode = "WaitForFirstConsumer";
    reclaimPolicy = "Delete";
    parameters = commonStorageClassParameters;
  };

  # KubeVirt VM disks: use with accessModes [ReadWriteMany] and
  # volumeMode Block. Dual-primary lets both the source and the target
  # virt-launcher open the disk during live migration; linstor-csi only
  # allows that for pods labelled vm.kubevirt.io/name.
  #
  # Rendered as JSON (valid YAML) rather than via `content`: the YAML
  # generator emits the string "yes" unquoted, which YAML 1.1 parsers
  # (Kubernetes) read as a boolean.
  linstor-vm-storageclass.source = writeText "linstor-vm-storageclass.yaml" (builtins.toJSON {
    apiVersion = "storage.k8s.io/v1";
    kind = "StorageClass";
    metadata.name = "linstor-vm";
    provisioner = "linstor.csi.linbit.com";
    allowVolumeExpansion = true;
    volumeBindingMode = "WaitForFirstConsumer";
    reclaimPolicy = "Delete";
    parameters = commonStorageClassParameters // {
      "property.linstor.csi.linbit.com/DrbdOptions/Net/allow-two-primaries" = "yes";
      # Data follows the VM: a node that has been a diskless primary for
      # 10 minutes (the VM runs there without a local replica, e.g. after a
      # live migration or because no replica node had room) gets a local
      # replica (toggle-disk + resync); then one unused replica elsewhere is
      # removed again, back to placementCount. 10 minutes is far longer than
      # a live migration, during which the target is briefly a diskless
      # primary too.
      "property.linstor.csi.linbit.com/DrbdOptions/auto-diskful" = "10";
      "property.linstor.csi.linbit.com/DrbdOptions/auto-diskful-allow-cleanup" = "true";
    };
  });

  linstor-snapshotclass.content = {
    apiVersion = "snapshot.storage.k8s.io/v1";
    kind = "VolumeSnapshotClass";
    metadata = {
      name = "linstor-snapshots";
      annotations."snapshot.storage.kubernetes.io/is-default-class" = "true";
    };
    driver = "linstor.csi.linbit.com";
    deletionPolicy = "Delete";
  };
}
