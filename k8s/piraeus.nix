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
{ fetchurl, lib, writeText, piraeus-server-homelab, replicationAddresses }:

let
  operatorVersion = "v2.12.1";
  # Our LINSTOR 1.36.0 image (../piraeus-server) for the controller, the
  # satellites and the node-interface job, instead of the operator's default
  # (v1.35.3 in operator v2.12.1). 1.35.3 can report a new, still empty
  # replica as UpToDate (fixed by linstor-server commit 92a6142225). Drop the
  # overrides once a Piraeus release ships LINSTOR >= 1.36.0. Controller and
  # satellites must run the same version. The image is only preloaded
  # (services.k3s.images), so it must be on a node before it is used there.
  linstorImage = "${piraeus-server-homelab.imageName}:${piraeus-server-homelab.imageTag}";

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
    # Controller-level DRBD options, inherited by every LINSTOR resource
    # (existing ones included; LINSTOR adjusts them live): the Ganeti
    # cluster's DRBD disk parameters (`gnt-cluster info`, drbd:), so that
    # KubeVirt disks replicate like Ganeti instance disks. Compare a
    # resource with `drbdsetup show <res> --show-defaults` on both sides.
    # Not mirrored: Ganeti's cram-hmac-alg md5 (LINSTOR: sha1, only
    # authenticates the handshake) and the drbd 8.4-compat semantics
    # (no quorum, no auto-promote): LINSTOR relies on quorum with a
    # tie-breaker and on the Piraeus defaults (suspend-io, ...).
    spec.properties = lib.mapAttrsToList (name: value: { name = "DrbdOptions/${name}"; inherit value; }) {
      # net-custom: --sndbuf-size=10M --rcvbuf-size=10M --max-buffers=20000
      # --max-epoch-size=20000
      "Net/sndbuf-size" = "10485760";
      "Net/rcvbuf-size" = "10485760";
      "Net/max-buffers" = "20000";
      "Net/max-epoch-size" = "20000";
      # Ganeti's split-brain policies (hardcoded in its drbdsetup connect).
      "Net/after-sb-0pri" = "discard-zero-changes";
      "Net/after-sb-1pri" = "consensus";
      # dynamic-resync=True with Ganeti's c-* values. Ganeti's
      # c-fill-target=25165824 (sectors: 12 GiB) and c-max-rate=1048576000
      # (KiB/s) exceed DRBD's ranges (LINSTOR rejects them, Ganeti's
      # drbdsetup lets them through); both mean "no limit" on a 2.5 Gbit
      # link, as do DRBD's maxima used here (512 MiB, 4 GiB/s).
      "PeerDevice/c-plan-ahead" = "20";
      "PeerDevice/c-delay-target" = "1";
      "PeerDevice/c-fill-target" = "1048576";
      "PeerDevice/c-max-rate" = "4194304";
      "PeerDevice/c-min-rate" = "0";
    };
    spec.controller.podTemplate.spec = {
      # Backs up LINSTOR's database into a Secret, then migrates it.
      initContainers = [{ name = "run-migration"; image = linstorImage; }];
      containers = [{ name = "linstor-controller"; image = linstorImage; }];
    };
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
          { name = "setup-lvm-configuration"; image = linstorImage; }
        ];
        containers = [
          { name = "drbd-reactor"; "$patch" = "delete"; }
          { name = "linstor-satellite"; image = linstorImage; }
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
  # volumeMode Block. During a live migration both the source and the
  # target virt-launcher open the disk: linstor-csi has LINSTOR turn on
  # allow-two-primaries for RWX block volumes only while they are attached
  # on two nodes (AutoManageDualPrimary), like Ganeti does for a migration,
  # and only for pods labelled vm.kubevirt.io/name. Do not set it
  # permanently here.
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
    parameters = commonStorageClassParameters;
    # Replicas followed the VM; too much churn.
    # parameters = commonStorageClassParameters // {
    #   "property.linstor.csi.linbit.com/DrbdOptions/auto-diskful" = "10";
    #   "property.linstor.csi.linbit.com/DrbdOptions/auto-diskful-allow-cleanup" = "true";
    # };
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
