{ config, pkgs, lib, modulesPath, ... }:

with lib;

let
  cfg = config.virtualisation.ganeti;

  # IPv6 is not used on the nodes (networking.enableIPv6 = false), but
  # systemd-networkd re-enables it, with link-local addresses, on every link
  # it manages unless told otherwise.
  noIPv6 = {
    LinkLocalAddressing = "no";
    IPv6AcceptRA = false;
  };
in
{
  imports = [
    (modulesPath + "/virtualisation/openvswitch.nix")
    ./provisioning/keys.nix
  ];

  options.virtualisation.ganeti = {
    enable = mkEnableOption "enable ganeti";
    clusterName = mkOption {
      type = types.str;
    };
    clusterAddress = mkOption {
      type = types.str;
      description = "floating IP address for the cluster";
    };
    domain = mkOption {
      type = types.str;
      description = "all nodes will be part of this domain";
    };
    nodes = mkOption {
      type = types.attrsOf
        (types.submodule {
          options = {
            hostname = mkOption { type = types.str; };
            address = mkOption { type = types.str; };
            secondaryAddress = mkOption {
              type = types.nullOr types.str;
              default = null;
            };
            rootPubkey = mkOption { type = types.str; };
            hostPubkey = mkOption { type = types.str; };
          };
        });
    };
    initialMasterNode = mkOption {
      type = types.enum (mapAttrsToList (name: node: name) cfg.nodes);
    };
    adminUsers = mkOption {
      type = types.listOf (types.enum (mapAttrsToList (name: user: name) config.users.users));
      default = [ ];
    };
    rapiUsers = mkOption
      {
        type = types.listOf (types.submodule {
          options = {
            user = mkOption {
              type = types.str;
              description = "RAPI user";
            };
            password = mkOption {
              type = types.str;
              description = "Hashed RAPI password (echo 'user:Ganeti Remote API:password' | openssl md5)";
            };
            readonly = mkOption {
              type = types.bool;
              default = true;
            };
          };
        });
        default = [ ];
      };
    vgName = mkOption {
      type = types.str;
      default = "xenvg";
      description = "name of volume group to be used for Ganeti";
    };
    reservedLvs = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "xenvg/linstor_thin" "xenvg/pvc-.*" ];
      description = ''
        LVs (`vg/lv`, regular expressions) in the Ganeti VG that are owned by
        something else, so that `gnt-cluster verify` does not report them as
        orphan volumes. Applied by the cluster setup script; on an existing
        cluster run `gnt-cluster modify --reserved-lvs=...` once.
      '';
    };
    primaryInterface = mkOption {
      type = types.str;
      default = "eth0";
      description = "primary interface name (uplink)";
    };
    secondaryInterface = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "secondary interface name (drbd)";
    };
    osProviders = mkOption {
      type = types.listOf types.package;
    };
    qemuPackage = mkOption {
      type = types.package;
      default = pkgs.qemu_kvm;
      defaultText = literalExpression "pkgs.qemu_kvm";
      description = "QEMU used for instances (provides qemu-kvm in the system profile)";
    };
    drbdPackage = mkOption {
      type = types.package;
      default = pkgs.drbd;
      defaultText = literalExpression "pkgs.drbd";
      description = "drbd-utils (drbdadm, drbdsetup, drbdmeta) to put in the system profile";
    };
    ovmfPackage = mkOption {
      type = types.package;
      default = pkgs.OVMF.fd;
      defaultText = literalExpression "pkgs.OVMF.fd";
      description = ''
        UEFI firmware, exposed at the stable path /etc/ganeti/ovmf/ so that kvm
        hypervisor parameters need not reference a store path.
      '';
    };
  };

  config =
    let
      osProvidersPackage = pkgs.symlinkJoin {
        name = "os-providers";
        paths = cfg.osProviders;
      };

      # Periodic job from doc/examples/ganeti.cron. Skipped on nodes that are
      # not (yet) part of a cluster, as ganeti-cleaner itself does.
      mkPeriodic = { description, user, program, args, startAt }: {
        inherit description startAt;
        documentation = [ "man:${program}(8)" ];
        after = [ "ganeti-common.service" ];
        unitConfig = {
          ConditionPathExists = [ "/var/lib/ganeti/ssconf_master_node" ];
        };
        serviceConfig = {
          Type = "oneshot";
          User = user;
          ExecStart = concatStringsSep " " ([ "${pkgs.ganeti.out}/sbin/${program}" ] ++ args);
        };
      };
    in
    mkIf cfg.enable {
      virtualisation.vswitch.enable = true;
      networking = {
        useDHCP = false;
        useNetworkd = cfg.secondaryInterface != null;

        vswitches = {
          br0 = {
            supportedOpenFlowVersions = [ "OpenFlow10" "OpenFlow13" ];
            interfaces = {
              "${cfg.primaryInterface}" = {
                name = "${cfg.primaryInterface}";
              };
            };
          };
        };
        interfaces = {
          "${cfg.primaryInterface}".useDHCP = false;
        } // lib.optionalAttrs (cfg.secondaryInterface == null) {
          br0.useDHCP = true;
        };

        search = [ cfg.domain ];
        firewall = mkIf config.networking.firewall.enable {
          allowedTCPPorts = [
            5900 # vnc console
            1811 # gnt-noded
            5080 # gnt-rapi
          ];
          allowedTCPPortRanges = [
            {
              from = 7788;
              to = 65535;
            } # for drbd traffic and VNC console access
          ];
        };
        enableIPv6 = false;
        hosts = mkForce
          (
            let
              init =
                {
                  "127.0.0.1" = [ ]; # ganeti doesn't like localhost resolving to loopback addresses
                  "127.0.0.2" = [ ];
                  "${cfg.clusterAddress}" = [
                    "${cfg.clusterName}.${cfg.domain}"
                    "${cfg.clusterName}"
                  ];
                };
              nodesList = lib.attrsets.mapAttrsToList (name: value: value) cfg.nodes;
            in
            builtins.foldl'
              (acc: elem: acc // {
                "${elem.address}" = [
                  "${elem.hostname}.${cfg.domain}"
                  "${elem.hostname}"
                ];
              })
              init
              nodesList
          );
      };

      systemd.network = mkIf (cfg.secondaryInterface != null) {
        enable = true;
        wait-online.ignoredInterfaces = [ "${cfg.primaryInterface}" ];
        # Secondary (DRBD replication) interface
        networks."10-${cfg.secondaryInterface}" = {
          matchConfig.Name = cfg.secondaryInterface;
          networkConfig = noIPv6 // {
            DHCP = "ipv4";
            KeepConfiguration = "no";
          };
        };
        # The uplink is a port of br0 and carries no addresses itself
        # (networking.interfaces generates this unit; this only adds to it).
        networks."40-${cfg.primaryInterface}".networkConfig = noIPv6;
        # Configuration for br0 (homelab bridge interface)
        networks."20-br0" = {
          matchConfig.Name = "br0";
          networkConfig = noIPv6 // {
            DHCP = "ipv4";
            KeepConfiguration = "no";
            # The ~domain below makes br0 a routing-only DNS link, which
            # resolved does not use as the default route: everything outside
            # the domain went to resolved's compiled-in fallbacks (1.1.1.1,
            # ...), and /run/systemd/resolve/resolv.conf listed no nameserver
            # at all (k3s hands that file to CoreDNS). Use br0's DHCP DNS
            # server (the router) for all names.
            DNSDefaultRoute = true;
          };
          # Make systemd-networkd-wait-online block until br0 has a routable
          # IPv4 (i.e. DHCPv4 completed and default route installed).
          # enp0s31f6 is in wait-online.ignoredInterfaces above (Intel ME
          # SOL/IDER blocks the e1000e PHY for several seconds at boot), so
          # without this br0 would only need link-local, network-online.target
          # would fire before DHCP, and anything that needs the default route
          # (e.g. NFS mount of 192.168.87.1:…) races and fails.
          linkConfig.RequiredForOnline = "routable";
          domains = [ "~${cfg.domain}" ];
        };
      };
      services.openssh = {
        # Ganeti needs root SSH between nodes, but only with keys. Password
        # login for root stays possible on the local/serial console.
        settings.PermitRootLogin = "prohibit-password";
      };

      provisioning.keys.enable = true;
      systemd.services."provision-keys".wantedBy = [ "ganeti.target" "ganeti-node.target" ];

      users.users.root.openssh.authorizedKeys.keys = lib.attrsets.mapAttrsToList
        (name: node: node.rootPubkey)
        cfg.nodes;

      environment.systemPackages =
        let
          pubkeyList = lib.attrsets.mapAttrsToList
            (name: node: node.hostPubkey)
            cfg.nodes;
          knownHosts = concatLines
            pubkeyList;
          nodes =
            lib.attrsets.mapAttrsToList
              (name: node: {
                inherit name node;
              })
              cfg.nodes;
          nonMasterNodes = filter
            ({ name, node }: name != cfg.initialMasterNode)
            nodes;
          addNodesCmd = concatLines
            (map
              ({ name, node }:
                "echo \"Adding ${node.hostname} to cluster...\" && ${pkgs.ganeti.out}/bin/gnt-node add ${node.hostname}.${cfg.domain}")
              nonMasterNodes);
          rapiUsers = concatLines (map
            ({ user
             , password
             , readonly
             }:
              "${user} {HA1}${password} ${if readonly then "read" else "read,write"}")
            cfg.rapiUsers);
          # TODO: init with secondary IP, if available (-s).
          setupClusterScript = pkgs.writeShellScriptBin
            "gnt-setup-cluster"
            ''
              set -eu -o pipefail
          
              this_node=$(hostname --fqdn)
              initial_master="${cfg.initialMasterNode}.${cfg.domain}" 
              if [ "$this_node" != "$initial_master" ]; then
                echo >&2 "This node ($this_node) is not the initial master node ($initial_master)."
                echo >&2 "Please run this script on the initial master node."
                exit 1
              fi
    
              ${pkgs.coreutils.out}/bin/mkdir -p \
                /var/lib/ganeti \
                /var/log/ganeti \
                /var/run/ganeti \
                /srv/ganeti

              echo "Running cluster init..."

              ${pkgs.ganeti.out}/bin/gnt-cluster init \
                  --enabled-hypervisors kvm \
                  --hypervisor-parameters 'kvm:kvm_flag=enabled,boot_type=bios,kernel_path=,initrd_path=,vnc_bind_address=0.0.0.0' \
                  --enabled-disk-templates drbd \
                  --disk-parameters 'drbd:metavg=${cfg.vgName}' \
                  --vg-name ${cfg.vgName} \
                  --nic-parameters 'mode=openvswitch,link=br0' \
                  --master-netdev br0 \
                  --no-etc-hosts \
                  --no-ssh-init \
                  --drbd-usermode-helper /run/current-system/sw/bin/true \
                  ${cfg.clusterName}.${cfg.domain}

              echo "Configuring known hosts..."
              ${pkgs.gawk.out}/bin/awk \
                '{ print "${cfg.clusterName}.${cfg.domain} " $1 " " $2 }' \
                >/var/lib/ganeti/known_hosts <<EOF
              ${knownHosts}
              EOF

              echo "Configuring RAPI users..."
              cat >/var/lib/ganeti/rapi/users <<EOF
              ${rapiUsers}
              EOF

              chown gnt-rapi:gnt-masterd /var/lib/ganeti/rapi/users
              ${optionalString (cfg.reservedLvs != [ ]) ''

              echo "Reserving LVs not managed by Ganeti..."
              ${pkgs.ganeti.out}/bin/gnt-cluster modify \
                  --reserved-lvs='${concatStringsSep "," cfg.reservedLvs}'
              ''}
              ${addNodesCmd}
            '';
        in
        [
          cfg.drbdPackage
          cfg.qemuPackage
          pkgs.lvm2
          pkgs.ganeti
          setupClusterScript
          osProvidersPackage
        ];

      # Stable path for UEFI firmware (OVMF_CODE.fd, OVMF_VARS.fd, ...).
      environment.etc."ganeti/ovmf".source = "${cfg.ovmfPackage}/FV";

      boot.kernelModules = [
        "kvm-intel"
        "drbd"
        "dm_vdo"
      ];
      boot.extraModprobeConfig = ''
        options drbd minor_count=128 usermode_helper=/run/current-system/sw/bin/true
      '';

      # User/group setup taken from tools/user-setup
      users.extraGroups = {
        "gnt-luxid" = { };
        "gnt-daemons" = {
          # Admin users need to be able to connect to UNIX domain sockets.
          members = cfg.adminUsers;
        };
        "gnt-admin" = {
          members = cfg.adminUsers;
        };
        "gnt-confd" = { };
        "gnt-masterd" = { };
        "gnt-rapi" = { };
        "gnt-metad" = { };
      };

      users.extraUsers = {
        "gnt-masterd" = {
          isSystemUser = true;
          group = "gnt-masterd";
          extraGroups = [ "gnt-daemons" "gnt-admin" "gnt-confd" ];
        };
        "gnt-confd" = {
          isSystemUser = true;
          group = "gnt-confd";
          extraGroups = [ "gnt-daemons" ];
        };
        "gnt-rapi" = {
          isSystemUser = true;
          group = "gnt-rapi";
          extraGroups = [ "gnt-daemons" "gnt-admin" ];
        };
        "gnt-metad" = {
          isSystemUser = true;
          group = "gnt-metad";
          extraGroups = [ "gnt-daemons" ];
        };
      };
      systemd.targets =
        {
          "ganeti" = {
            description = "Ganeti virtualization cluster manager";
            documentation = [ "man:ganeti(7)" ];
            partOf = [ "ganeti.service" ];
            # Start the node and master daemons at boot, as upstream's
            # ganeti.target does. Each daemon has a ConditionPathExists on its
            # config/certificate, so on a node that is not part of a cluster
            # yet only the ones that need no cluster state start.
            wantedBy = [ "multi-user.target" ];
          };
          "ganeti-node" = {
            description = "Ganeti node functionality";
            documentation = [ "man:ganeti(7)" ];
            after = [ "systemd-journald.service" "provision-keys.service" ]; # "syslog.service"
            partOf = [ "ganeti.target" ];
            wantedBy = [ "ganeti.target" ];
          };

          "ganeti-master" = {
            description = "Ganeti master functionality";
            documentation = [ "man:ganeti(7)" ];
            after = [ "systemd-journald.service" "provision-keys.service" ]; #"syslog.service"
            partOf = [ "ganeti.target" ];
            wantedBy = [ "ganeti.target" ];
          };
        };

      systemd.services = {
        "ganeti-common" = {
          description = "Ganeti one-off setup";
          serviceConfig =
            # TODO: read OS search path from 
            #/share/ganeti/3.0/ganeti/_constants.py:OS_SEARCH_PATH = ["/srv/ganeti/os"]
            let
              linkOsProviders = pkgs.writeShellScriptBin "link-os-providers" ''
                ${pkgs.coreutils.out}/bin/mkdir -p /srv/ganeti
                ${pkgs.coreutils.out}/bin/ln -sfT ${osProvidersPackage.out} /srv/ganeti/os
              '';
            in
            {
              Type = "oneshot";
              ExecStartPre = "${linkOsProviders}/bin/link-os-providers";
              ExecStart = "${pkgs.ganeti.out}/lib/ganeti/ensure-dirs";
            };
          # Disable start rate limit because ganeti-common.service is executed
          # multiple times from ganeti-*.service in ganeti.target.
          # Source: https://github.com/jfut/ganeti-rpm/blob/4f2f64532d65805aefe97296d541a14e2fe53bb1/rpmbuild/ganeti/SOURCES/ganeti-3.0.0-disable-start-rate-limit.patch
          startLimitBurst = 0;
          wantedBy = [ "multi-user.target" ]; # This service should run before setting up nodes.
        };

        "ganeti-luxid" = {
          description = "Ganeti query daemon (luxid)";
          documentation = [ "man:ganeti-luxid(8)" ];
          # Job processes are spawned by luxid and inherit its environment;
          # cluster verify runs `hcheck` (htools) from PATH for its N+1 check.
          path = [ pkgs.ganeti ];
          requires = [ "ganeti-common.service" ];
          after = [ "ganeti-common.service" ];
          partOf = [ "ganeti-master.target" ];
          unitConfig = {
            ConditionPathExists = [ "/var/lib/ganeti/config.data" ];
          };

          serviceConfig = {
            Type = "simple";
            User = "gnt-masterd";
            Group = "gnt-luxid";
            EnvironmentFile = [ "-${pkgs.ganeti.out}/etc/default/ganeti" "-/var/lib/ganeti/ganeti-luxid.onetime.conf" ];
            ExecStart = "${pkgs.ganeti.out}/sbin/ganeti-luxid -f $LUXID_ARGS $ONETIME_ARGS";
            Restart = "on-failure";
            SuccessExitStatus = [ 0 11 ];
          };
          wantedBy = [ "ganeti-master.target" "ganeti.target" ];
        };

        "ganeti-confd" = {
          description = "Ganeti configuration daemon (confd)";
          documentation = [ "man:ganeti-confd(8)" ];
          requires = [ "ganeti-common.service" ];
          after = [ "ganeti-common.service" ];
          partOf = [ "ganeti-node.target" ];
          unitConfig = {
            ConditionPathExists = [ "/var/lib/ganeti/config.data" ];
          };

          serviceConfig = {
            Type = "simple";
            User = "gnt-confd";
            Group = "gnt-confd";
            EnvironmentFile = [ "-${pkgs.ganeti.out}/etc/default/ganeti" "-/var/lib/ganeti/ganeti-confd.onetime.conf" ];
            ExecStart = "${pkgs.ganeti.out}/sbin/ganeti-confd -f $CONFD_ARGS $ONETIME_ARGS";
            Restart = "on-failure";
          };
          wantedBy = [ "ganeti-node.target" "ganeti.target" ];
        };

        "ganeti-kvmd" = {
          description = "Ganeti KVM daemon (kvmd)";
          documentation = [ "man:ganeti-kvmd(8)" ];
          requires = [ "ganeti-common.service" ];
          after = [ "ganeti-common.service" ];
          partOf = [ "ganeti-node.target" ];

          serviceConfig = {
            Type = "simple";
            Group = "gnt-daemons";
            EnvironmentFile = [ "-${pkgs.ganeti.out}/etc/default/ganeti" "-/var/lib/ganeti/ganeti-kvmd.onetime.conf" ];
            ExecStart = "${pkgs.ganeti.out}/sbin/ganeti-kvmd -f $KVMD_ARGS $ONETIME_ARGS";
            Restart = "on-failure";
          };
          wantedBy = [ "ganeti-node.target" "ganeti.target" ];
        };

        "ganeti-metad" = {
          description = "Ganeti instance metadata daemon (metad)";
          requires = [ "ganeti-common.service" ];
          after = [ "ganeti-common.service" ];
          partOf = [ "ganeti-node.target" ];

          serviceConfig = {
            Type = "simple";
            User = "gnt-metad";
            Group = "gnt-metad";
            EnvironmentFile = [ "-${pkgs.ganeti.out}/etc/default/ganeti" "-/var/lib/ganeti/ganeti-metad.onetime.conf" ];
            ExecStart = "${pkgs.ganeti.out}/sbin/ganeti-metad -f $METAD_ARGS $ONETIME_ARGS";
            Restart = "on-failure";
            CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
            AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
          };
          # ganeti-metad is started on-demand by noded, so there must be no Install
          # section.
        };

        "ganeti-mond" = {
          description = "Ganeti monitoring daemon (mond)";
          documentation = [ "man:ganeti-mond(8)" ];
          requires = [ "ganeti-common.service" ];
          after = [ "ganeti-common.service" ];
          partOf = [ "ganeti-node.target" ];

          serviceConfig = {
            Type = "simple";
            User = "root";
            Group = "root";
            EnvironmentFile = [ "-${pkgs.ganeti.out}/etc/default/ganeti" "-/var/lib/ganeti/ganeti-mond.onetime.conf" ];
            ExecStart = "${pkgs.ganeti.out}/sbin/ganeti-mond -f $MOND_ARGS $ONETIME_ARGS";
            Restart = "on-failure";
          };
          wantedBy = [ "ganeti-node.target" "ganeti.target" ];
        };

        "ganeti-rapi" = {
          description = "Ganeti RAPI daemon (rapi)";
          documentation = [ "man:ganeti-rapi(8)" ];
          requires = [ "ganeti-common.service" ];
          requisite = [ "ganeti-luxid.service" ];
          after = [ "ganeti-common.service" ];
          partOf = [ "ganeti-master.target" ];
          unitConfig = {
            ConditionPathExists = [ "/var/lib/ganeti/rapi.pem" ];
          };

          serviceConfig = {
            Type = "simple";
            User = "gnt-rapi";
            Group = "gnt-rapi";
            EnvironmentFile = [ "-${pkgs.ganeti.out}/etc/default/ganeti" "-/var/lib/ganeti/ganeti-rapi.onetime.conf" ];
            ExecStart = "${pkgs.ganeti.out}/sbin/ganeti-rapi -f $RAPI_ARGS $ONETIME_ARGS";
            SuccessExitStatus = [ 0 11 ];
            Restart = "on-failure";
          };
          wantedBy = [ "ganeti-master.target" "ganeti.target" ];
        };

        "ganeti-wconfd" = {
          description = "Ganeti config writer daemon (wconfd)";
          documentation = [ "man:ganeti-wconfd(8)" ];
          requires = [ "ganeti-common.service" ];
          after = [ "ganeti-common.service" ];
          partOf = [ "ganeti-master.target" ];
          unitConfig = {
            ConditionPathExists = [ "/var/lib/ganeti/config.data" ];
          };

          serviceConfig = {
            Type = "simple";
            User = "gnt-masterd";
            Group = "gnt-confd";
            EnvironmentFile = [ "-${pkgs.ganeti.out}/etc/default/ganeti" "-/var/lib/ganeti/ganeti-wconfd.onetime.conf" ];
            ExecStart = "${pkgs.ganeti.out}/sbin/ganeti-wconfd -f $WCONFD_ARGS $ONETIME_ARGS";
            SuccessExitStatus = [ 0 11 ];
            Restart = "on-failure";
          };
          wantedBy = [ "ganeti-master.target" "ganeti.target" ];
        };

        "ganeti-noded" = {
          description = "Ganeti node daemon (noded)";
          documentation = [ "man:ganeti-noded(8)" ];
          after = [ "ganeti-common.service" ];
          requires = [ "ganeti-common.service" ];
          partOf = [ "ganeti-node.target" ];
          unitConfig = {
            ConditionPathExists = [ "/var/lib/ganeti/server.pem" ];
          };
          wantedBy = [ "ganeti-node.target" "ganeti.target" ];

          serviceConfig = {
            Type = "simple";
            User = "root";
            Group = "root";
            EnvironmentFile = [ "-${pkgs.ganeti.out}/etc/default/ganeti" "-/var/lib/ganeti/ganeti-noded.onetime.conf" ];
            ExecStart = "${pkgs.ganeti.out}/sbin/ganeti-noded -f $NODED_ARGS $ONETIME_ARGS";
            Restart = "on-failure";
            # Important: do not kill any KVM processes
            KillMode = "process";
          };
        };

        # The watcher restarts instances that should be running, re-activates
        # their disks (e.g. reconnects DRBD after a node reboot) and makes sure
        # the Ganeti daemons are running. Strict mode (strict disk
        # verification) every 30 minutes, non-strict mode every 5 minutes in
        # between. Pause it with `gnt-cluster watcher pause <duration>`.
        "ganeti-watcher" = mkPeriodic {
          description = "Ganeti watcher (strict)";
          user = "root";
          program = "ganeti-watcher";
          args = [ ];
          startAt = "*:00,30";
        };
        "ganeti-watcher-no-strict" = mkPeriodic {
          description = "Ganeti watcher (non-strict)";
          user = "root";
          program = "ganeti-watcher";
          args = [ "--no-strict" ];
          startAt = "*:05,10,15,20,25,35,40,45,50,55";
        };

        # Prunes archived jobs older than 21 days.
        "ganeti-cleaner-master" = mkPeriodic {
          description = "Ganeti cleaner (master)";
          user = "gnt-masterd";
          program = "ganeti-cleaner";
          args = [ "master" ];
          startAt = "*-*-* 01:45:00";
        };
        # Removes expired import/export certificates and old watcher state.
        "ganeti-cleaner-node" = mkPeriodic {
          description = "Ganeti cleaner (node)";
          user = "root";
          program = "ganeti-cleaner";
          args = [ "node" ];
          startAt = "*-*-* 02:45:00";
        };
      };
    };
}
