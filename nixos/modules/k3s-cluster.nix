{ config, lib, pkgs, agenix, ... }:

with lib;

# k3s on the (netbooted, shared-image) Ganeti nodes.
#
# Every node runs `k3s server`; which flavour is decided at boot from the
# hostname (via /etc/default/cluster, see cluster-config.nix), because all
# nodes boot the same image:
#
#   - `initialServer` bootstraps the cluster (`cluster-init`, embedded etcd),
#   - other `etcdServers` join it and become etcd members,
#   - every other node joins as a control-plane-only server
#     (`disable-etcd`), keeping the etcd member count odd while all nodes
#     still run the same unit type. Every node also runs workloads.
#
# State lives in /var/lib/rancher (persistent /var); the etcd data dir gets
# its own LV on fast storage (`etcdVolume`), since etcd is fsync-latency
# sensitive and /var on the Ganeti nodes is a spinning disk.
let
  cfg = config.services.k3s-cluster;

  dataDir = "/var/lib/rancher/k3s";
  etcdDir = "${dataDir}/server/db";
  configFile = "/run/k3s/config.yaml";

  generateConfig = pkgs.writeShellScript "k3s-generate-config" ''
    set -eu -o pipefail
    source /etc/default/cluster

    is_etcd_server=0
    case "$CLUSTER_HOSTNAME" in
      ${concatStringsSep "|" cfg.etcdServers}) is_etcd_server=1 ;;
    esac

    mkdir -p "$(dirname ${configFile})"
    {
      echo "node-ip: $CLUSTER_NODE_ADDRESS"
      echo "flannel-iface: ${cfg.flannelInterface}"
      # containerd's device_ownership_from_security_context: block devices
      # in a pod are owned by the pod's runAsUser/fsGroup instead of root.
      # CDI's importer (UID 107) cannot open Block PVCs ("blockdev: cannot
      # open /dev/cdi-block-volume: Permission denied") without it, and
      # KubeVirt's non-root virt-launcher needs it for Block disks too.
      echo "nonroot-devices: true"
      ${optionalString (cfg.tlsSans != [ ]) ''
      echo "tls-san:"
      ${concatMapStringsSep "\n" (san: ''echo "  - ${san}"'') cfg.tlsSans}
      ''}
      if [ "$CLUSTER_HOSTNAME" = "${cfg.initialServer}" ]; then
        echo "cluster-init: true"
      else
        echo "server: ${cfg.joinAddress}"
        if [ "$is_etcd_server" = 0 ]; then
          echo "disable-etcd: true"
        fi
      fi
    } > ${configFile}

    echo "Generated ${configFile} for $CLUSTER_HOSTNAME:"
    cat ${configFile}
  '';
in
{
  imports = [ "${agenix}/modules/age.nix" ];

  options.services.k3s-cluster = {
    enable = mkEnableOption "k3s cluster on the Ganeti nodes";

    etcdServers = mkOption {
      type = types.listOf types.str;
      example = [ "aleph" "bet" "gimel" ];
      description = ''
        Hostnames of the servers that are etcd members (keep the count
        odd). All other nodes join as servers with `disable-etcd`.
      '';
    };

    initialServer = mkOption {
      type = types.str;
      description = "Etcd server that initialises the cluster (`cluster-init`).";
    };

    joinAddress = mkOption {
      type = types.str;
      default = "https://${cfg.initialServer}:6443";
      defaultText = literalExpression ''"https://''${initialServer}:6443"'';
      description = ''
        Supervisor URL other nodes use to join. Only needed for the first
        join: afterwards etcd members use their local etcd, and
        `disable-etcd` servers keep a load-balanced list of all servers.
      '';
    };

    tlsSans = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Extra names/IPs in the API server certificate.";
    };

    flannelInterface = mkOption {
      type = types.str;
      description = ''
        Interface for flannel's VXLAN tunnels (pod traffic between nodes).
        Its IPv4 address is the tunnel endpoint; it need not carry the node
        IP.
      '';
    };

    tokenFile = mkOption {
      type = types.path;
      description = ''
        Age-encrypted cluster token (shared by all nodes). Decrypted with
        the host key by agenix.
      '';
    };

    disable = mkOption {
      type = types.listOf types.str;
      default = [ "traefik" "servicelb" "local-storage" ];
      description = "Packaged k3s components to disable.";
    };

    etcdVolume = mkOption {
      type = types.nullOr (types.submodule {
        options = {
          volumeGroup = mkOption { type = types.str; };
          name = mkOption { type = types.str; default = "k3s_etcd"; };
          size = mkOption { type = types.str; default = "10G"; };
        };
      });
      default = null;
      description = ''
        If set, an LV (created and formatted on first boot if missing)
        mounted at ${etcdDir} on etcd servers.
      '';
    };
  };

  config = mkIf cfg.enable {
    assertions = [{
      assertion = elem cfg.initialServer cfg.etcdServers;
      message = "services.k3s-cluster.initialServer must be one of etcdServers";
    }];

    age = {
      secrets.k3s-token.file = cfg.tokenFile;
      identityPaths = [ "/etc/ssh/ssh_host_rsa_key" ];
      asOneshotService = true;
    };

    systemd.services.provision-keys = {
      requiredBy = [ "agenix-install-secrets.service" ];
      before = [ "agenix-install-secrets.service" ];
    };

    services.k3s = {
      enable = true;
      role = "server";
      tokenFile = config.age.secrets.k3s-token.path;
      configPath = configFile;
      inherit (cfg) disable;
      gracefulNodeShutdown.enable = true;
    };

    systemd.services.k3s-config = {
      description = "Generate per-node k3s configuration";
      after = [ "provision-cluster-config.service" ];
      requires = [ "provision-cluster-config.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = generateConfig;
      };
    };

    systemd.services.provision-k3s-etcd-volume = mkIf (cfg.etcdVolume != null) (
      let
        lv = "${cfg.etcdVolume.volumeGroup}/${cfg.etcdVolume.name}";
        dev = "/dev/${lv}";
      in
      {
        description = "Create and mount the k3s etcd volume";
        after = [ "provision-disks.service" "provision-cluster-config.service" ];
        requires = [ "provision-disks.service" "provision-cluster-config.service" ];
        path = with pkgs; [ lvm2 xfsprogs util-linux ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          set -eu -o pipefail
          source /etc/default/cluster
          case "$CLUSTER_HOSTNAME" in
            ${concatStringsSep "|" cfg.etcdServers}) ;;
            *) echo "$CLUSTER_HOSTNAME is not an etcd server, nothing to do."; exit 0 ;;
          esac

          if ! lvs ${lv} >/dev/null 2>&1; then
            echo "Creating ${lv} (${cfg.etcdVolume.size})..."
            lvcreate --yes -L ${cfg.etcdVolume.size} -n ${cfg.etcdVolume.name} ${cfg.etcdVolume.volumeGroup}
          fi
          lvchange -a y ${lv}
          udevadm settle
          if ! blkid ${dev} >/dev/null 2>&1; then
            echo "Formatting ${dev}..."
            mkfs.xfs ${dev}
          fi
          mkdir -p ${etcdDir}
          if ! mountpoint -q ${etcdDir}; then
            mount ${dev} ${etcdDir}
          fi
          chmod 700 ${etcdDir}
        '';
      }
    );

    systemd.services.k3s = {
      after = [ "k3s-config.service" "agenix-install-secrets.service" ]
        ++ optional (cfg.etcdVolume != null) "provision-k3s-etcd-volume.service";
      requires = [ "k3s-config.service" "agenix-install-secrets.service" ]
        ++ optional (cfg.etcdVolume != null) "provision-k3s-etcd-volume.service";
    };

    networking.firewall = {
      allowedTCPPorts = [
        6443 # API server / supervisor
        10250 # kubelet
      ];
      allowedTCPPortRanges = [
        { from = 2379; to = 2380; } # etcd client + peer
      ];
      allowedUDPPorts = [
        8472 # flannel VXLAN
      ];
      # Pod and service traffic.
      trustedInterfaces = [ "cni0" "flannel.1" ];
    };

    environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";

    # The admin kubeconfig is root-only, so `kubectl` and `virtctl` for
    # anyone else go through sudo (passwordless for wheel). The kubectl
    # wrapper shadows the k3s package's own kubectl, which would fail to read
    # the kubeconfig as a normal user. virtctl has no k3s default, and sudo
    # drops KUBECONFIG, so its wrapper passes it explicitly.
    environment.systemPackages = [
      (hiPrio (pkgs.writeShellScriptBin "kubectl" ''
        if [ "$(id -u)" = 0 ]; then
          exec ${config.services.k3s.package}/bin/k3s kubectl "$@"
        fi
        exec /run/wrappers/bin/sudo ${config.services.k3s.package}/bin/k3s kubectl "$@"
      ''))
      (pkgs.writeShellScriptBin "virtctl" ''
        if [ "$(id -u)" = 0 ]; then
          exec ${pkgs.virtctl}/bin/virtctl "$@"
        fi
        exec /run/wrappers/bin/sudo ${pkgs.coreutils}/bin/env \
          KUBECONFIG=/etc/rancher/k3s/k3s.yaml \
          ${pkgs.virtctl}/bin/virtctl "$@"
      '')
    ];
  };
}
