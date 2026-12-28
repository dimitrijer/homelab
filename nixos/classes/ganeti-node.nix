{ pkgs, config, lib, modulesPath, ... }:

with lib;

let
  hddDevice = "/dev/sda";
  nvmeDevice = "/dev/nvme0n1";
  vgGaneti = "pool_gnt";
  vgHost = "pool_host";
  # LVM thin pool in the Ganeti VG backing the LINSTOR (Piraeus) storage pool.
  # Created by provision-linstor-thinpool.service if missing; grow it online
  # on every node to the same size with `lvextend -L <n>G
  # pool_gnt/linstor_thin` (LINSTOR picks it up), and the metadata with
  # `lvextend --poolmetadatasize <m>M` (the pmspare LV follows). Grow them as
  # Ganeti instances move to KubeVirt and free space in pool_gnt; LINSTOR is
  # fine with pools of different sizes (new replicas go where most is free).
  # Live sizes (2026-12-10): all of pool_gnt, after every Ganeti instance
  # moved to KubeVirt (`lvextend -l +100%FREE`): 464.9G on aleph, bet,
  # gimel, 474.9G on dalet (no k3s_etcd LV there), 1G metadata (~5-7% used
  # at ~100-120G of data, ~30% if full). Nothing is left to grow the
  # metadata into. A pool created by this service gets linstorThinPoolSize:
  # not 100%FREE, as k3s_etcd (10G, provision-k3s-etcd-volume) is created
  # after it on a freshly provisioned node; grow it afterwards.
  linstorThinPool = "linstor_thin";
  linstorThinPoolSize = "440G";
  # ~5-7% used at 440G with ~100-120G of data.
  linstorThinPoolMetadataSize = "1G";
  daletAddress = "10.1.100.5";
  # Virtual IP of the Kubernetes API, moved between the k3s servers by
  # kube-vip (k8s/kube-vip.nix); the A record k8s.homelab.tel ("k8s VRRP
  # VIP") is a static DNS entry on the router. 10.1.100.0/24 has no DHCP
  # server. Use https://k8s.homelab.tel:6443 in kubeconfigs.
  k8sApiVip = "10.1.100.252";
  k8sApiName = "k8s.homelab.tel";
  # `password` is the plaintext the exporter sends via HTTP Basic auth;
  # `passwordHash` is the HA1 digest stored in the RAPI users file (written as
  # {HA1}<passwordHash>). They must correspond:
  #   printf '%s' 'prometheus-ganeti-exporter:Ganeti Remote API:<password>' | openssl md5
  prometheusExporterUser = {
    user = "prometheus-ganeti-exporter";
    password = "0274833ae7ceb9be03abae36726ed487";
    passwordHash = "88e0f7738f841415b919ed9da1f40667";
  };
  # RAPI read-only user for Uptime Kuma health checks. Only the HA1 digest is
  # stored here; the plaintext lives in the Uptime Kuma monitor config.
  #   printf '%s' 'uptime-kuma:Ganeti Remote API:<plaintext>' | openssl md5
  uptimeKumaUser = {
    user = "uptime-kuma";
    passwordHash = "9988a293056b2be9694636b1f3f8831c";
  };
in
{
  imports = [
    ../modules/common.nix
    ../modules/provisioning/disks.nix
    ../modules/cluster-config.nix
    ../modules/ganeti.nix
    ../modules/prometheus-ganeti-exporter.nix
    ../modules/drbd-reactor.nix
    ../modules/k3s-cluster.nix
  ];

  config =
    {
      virtualisation.ganeti = {
        enable = true;
        clusterAddress = "10.1.100.254";
        clusterName = "gnt";
        adminUsers = [ "dimitrije" ];
        primaryInterface = "enp0s31f6";
        secondaryInterface = "enp3s0";
        domain = "homelab.tel";
        vgName = vgGaneti;
        # LINSTOR's thin pool and its volumes (named after the PV:
        # pvc-<uuid>_00000) live in the Ganeti VG too.
        reservedLvs = [
          "${vgGaneti}/${linstorThinPool}"
          "${vgGaneti}/pvc-.*"
          "${vgGaneti}/k3s_etcd"
        ];
        nodes = {
          aleph = {
            hostname = "aleph";
            address = "10.1.100.2";
            secondaryAddress = "10.1.97.2";
            rootPubkey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOqtQEoaaBRfHYvYg12Au/3kaAD9T0qj7ZoMS4FbeLCl root@aleph";
            hostPubkey = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQC6L0dpLZuQf8EV9tTM11HQOUZWn9QlOWlbZlsgaVGnesLf/Ct97o9nCyyn9QKC/ip2tl41SioVUdVv3lo86XOzaie2e3yR9rn4Ja71VAlvvx87yqF0yPruSHp/JB9V4gM20T8G/jp+n/sevE6FmmLvAn9vRLvTn/jUC0f2K8n76ZqgFewCoMYH6gYeKy173OWSFlt3+sPIVuRNlIY2GzajIYH0xMTZyQxFX6W2vrEb91igs/7uRfR95PDIKBqMjqCIiVyedGupHfB6hq3YsSxmquuaTL3wbd94LMjuqBM+TWPXv/h3ZV9Xdl8DYta28+nLhBT7PhD8rKnH13OlkLvlfvwzEL0IzOhQvN2DLcZC/us4ZmI3/Ytwc25pFmu9F9PHqhGtQQLlZD2SxI8ByhmvAglCkUFSdLrMvXetseUPB2JdZFq3T4j2jP39xCkMMKFwVaiGBlmAaamwNHYjI7NlG98YKpsMWUQfsOuCywc+u0swiI0lEawACqi2rsjymnM= root@aleph";
          };
          bet = {
            hostname = "bet";
            address = "10.1.100.3";
            secondaryAddress = "10.1.97.3";
            rootPubkey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILTEnva103xW9Gj4bAdSSdZl7oS0y7v7ESPxULALgtCk root@bet";
            hostPubkey = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDF41n7atbOWgI8y4cdpydMjjE9IbBX/09Qr8xQIxpw6AW/v65k3xpxnbgGTLeJSXhsvH2noB/R6cPzwWnb2FASNTDoI5HALe1gHDV62IulNTdnU621SpPN+F8TW7OylY1Jv+aU1p8tsm876oiqi+jq5OonInOZVLhi8fn0BWZBmDufPkwpmXqfWkzkiQpVvRWQGvTgiVV7BE8GmqgaAiaOOQyx+ruihoYtg7vB4sa5kiiK9v/TQd0xTC/9OBZxKDvEyYWHzDT3XJf9A9SxSq7GezKI6/m2/t/Y5Kv8kk5Gavbzlt8Qi+xAuh//g+79sXZh7vpvCSpVrJ8Pw3isSRGBo4qn5vtnwFstwO3XRxVuzFffjG8E/GNYSXtb2chbQMZewaxix/r41uriVDfuIdg7oEbkk9wnA+Oc1ndOWOLNvWTVLEJfiMjNv71+cJGzjJV0DvevDlwTWiOM31Od9QHursmG59Loj1mpI//R9mYkx8d1HlaKwhOPSfVmlTAs1l0= root@bet";
          };
          gimel = {
            hostname = "gimel";
            address = "10.1.100.4";
            secondaryAddress = "10.1.97.4";
            rootPubkey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINrL3dRr8biE95lKieFv1aU1veYPUE8emHM6KGzkvT6I root@gimel";
            hostPubkey = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDa3Eie2lEFCnC6vIEU/UPKx1MvADaPZMCENB4uEquOaFiomyAqCda7c9p7te0hWPh+SsASNGGOH7BaOrCYARopl0TnSjHtRqkmtjAFsP3ciMFlAMmkd/zAb4JK0uJMyyA/STprNrK+20BD/sIfafEC6rA2QxKfYAdnW95X58VIXJ56yZgVy3Kkd6U0G0b4GcoZhR+pq4y3JxnB8MuZsSXDlfFXAXIutt63hVm6PhbT6I+uwU8aHevOusjC3F8ZVPDUWZPQm/KOOPINnEtC/UTLslbmROsah3L9G2otPi6cV19MIZzrq/rk0q1TFMJp8piroxPEF/r8uxoE0ODvn9U8P37ih+UyQCuykjSdyMskp25yswy2r5ftgv+hlqrTCjFyPjM24POtjjj/vB5Zbf47KfO/+822nnsZbTyieKi2wSxv48pvUFkcSdHJCvk6dOVJ5Kt0CW376J8CcDpNw+WHZyBqNcOXDzy1dkurYfaSCmRVGDNSSSf9FhihE2u74Yk= root@gimel";
          };
          dalet = {
            hostname = "dalet";
            address = daletAddress;
            secondaryAddress = "10.1.97.5";
            rootPubkey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE7Fz1SlS9668sMah8PLib8FDGn82jT7ZAZ8CE1o8uYE root@dalet";
            hostPubkey = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDZIULso5QcqBb+4e/T5b/QDrE+nsbXSXWEgFFs/V+NjQK9lmDff/jBMkjuTWJVa2FQf8yOO1B6H+KbCKpDIrBlmJRhgKa1WNzfW33l8RRlFw7MRCx+uUdPBNW1IYhLbGyACbIAJIN5s0F809eVOCEvxhchU14NtRde/n2rMOVDhgxnUgU1DEOw7yh2lyqqPK0076bOYpAgEkPKnwI3Nvnxk8uECeRA7oQrUPtkayNdTvvRJSm9EDDi51aSjJc58GJizpAFyF7ahvXe8v7GO8mGls8k1euIykOIrGqjKh7OGZQWQCL1YLaMiBKyEtxBFb5eMa/ZAWAArW7YOuUHsIFjs8K6dzUKRe4pKg43TjWOPPUaTQzmlprcprAlNFuC1E9bVscYMd3OxBV9AGKVgbqihcgljogxQXVI5H4aTZPF7f5n7/JGdw6JilK1RH5zKYr7F8VBRMstdF8F4Q0XM+cl7VArdCHAInpdrpt5cMGFVz/MAZIaXuUOpoUMB1xR4tE= root@dalet";
          };
        };
        initialMasterNode = "aleph";
        osProviders = [ pkgs.ganeti-os-pxe ];
        # Custom variants (see nix/overlays/*.nix); each is a separate attribute
        # so that the stock packages, and everything Hydra caches on top of
        # them, stay untouched.
        qemuPackage = pkgs.qemu-minimal;
        drbdPackage = pkgs.drbd-utils-9;
        ovmfPackage = pkgs.OVMF-nosmm.fd;
        rapiUsers = [
          {
            user = prometheusExporterUser.user;
            password = prometheusExporterUser.passwordHash;
            readonly = true;
          }
          {
            user = uptimeKumaUser.user;
            password = uptimeKumaUser.passwordHash;
            readonly = true;
          }
        ];
      };

      provisioning.clusterConfig.enable = true;

      services.k3s-cluster = {
        enable = true;
        etcdServers = [ "aleph" "bet" "gimel" ];
        initialServer = "aleph";
        # Pod traffic between nodes (VXLAN) goes over the 2.5 Gbit secondary
        # network that Ganeti uses for DRBD and migrations, with the nodes'
        # 10.1.97.x addresses as tunnel endpoints; that is also the path of
        # KubeVirt live migrations. The node IP (API, kubelet) stays on br0,
        # and pods reach everything else via br0 (masqueraded).
        flannelInterface = "enp3s0";
        tokenFile = ../secrets/k3s-token.age;
        # The nodes, and the API's virtual IP (kube-vip, k8s/kube-vip.nix)
        # with its names.
        tlsSans = concatMap
          (node: [ node.hostname "${node.hostname}.homelab.tel" node.address ])
          (attrValues config.virtualisation.ganeti.nodes)
        ++ [ k8sApiVip k8sApiName "k8s" ];
        # etcd on the NVMe rather than the HDD-backed /var.
        etcdVolume.volumeGroup = vgGaneti;
      };
      # Add-ons (KubeVirt, CDI, Piraeus, ...), applied by k3s on every boot.
      services.k3s.manifests = import ../../k8s {
        inherit pkgs;
        apiVip = k8sApiVip;
        replicationAddresses = mapAttrs (_: node: node.secondaryAddress)
          config.virtualisation.ganeti.nodes;
      };
      # KubeVirt's virt-launcher with this image's qemu-minimal (Ganeti's
      # QEMU), imported into containerd by k3s at startup; virt-operator is
      # pointed at it in k8s/kubevirt.nix. No registry: the image changes
      # with the node image, i.e. with every nixpkgs bump.
      # Same for the LINSTOR image, used in k8s/piraeus.nix.
      services.k3s.images = [
        pkgs.virt-launcher-homelab
        pkgs.piraeus-server-homelab
      ];

      # DRBD resource/connection/disk states and statistics for Prometheus.
      services.drbd-reactor = {
        enable = true;
        drbdPackage = pkgs.drbd-utils-9;
        prometheus = {
          enable = true;
          openFirewall = true;
        };
      };

      services.prometheus.exporters.ganeti = {
        enable = true;
        settings.ganeti.api = "https://127.0.0.1:5080";
        settings.ganeti.user = prometheusExporterUser.user;
        settings.ganeti.password = prometheusExporterUser.password;
      };

      boot = {
        # For DHCP in stage 1.
        initrd = {
          kernelModules = [
            "igc"
            # LVM autoactivates pool_gnt in stage 1; without the thin-pool
            # target it fails on linstor_thin (lvm-activate-pool_gnt.service
            # left failed, though stage 2 activates the pool later).
            "dm_thin_pool"
          ];

          # NIC takes time to initialize. systemd-networkd retries DHCP with
          # backoff automatically; the netboot module bumps
          # systemd-networkd-wait-online's --timeout to cover it.
        };

        kernelParams = [
          "console=tty0"
          "console=ttyS1,19200" # serial over LAN
          # IPv6 off by default on every interface, in the host and in every
          # network namespace (each pod gets default.disable_ipv6 from this
          # parameter; no sysctl can change that for new namespaces). The
          # IPv6 module stays loaded (unlike ipv6.disable=1). Without it a
          # KubeVirt migration target pod, whose lan98/lan99 interface ovs-cni
          # creates with the VM's own MAC, sends IPv6 DAD/MLD frames from that
          # MAC while it is being prepared: the switch moves the MAC to the
          # target node and the still-running VM loses its traffic until the
          # switchover (0.5-8 s gaps). networkd keeps it off on the host links
          # too (LinkLocalAddressing=no in the Ganeti module).
          "ipv6.disable_ipv6=1"
        ];

        # TCP optimizations from https://linbit.com/blog/independent-performance-testing-of-drbd-by-e4/.
        kernel.sysctl = {
          "net.ipv4.tcp_slow_start_after_idle" = 0;
          "net.core.rmem_max" = 56623104;
          "net.core.wmem_max" = 56623104;
          "net.core.rmem_default" = 56623104;
          "net.core.wmem_default" = 56623104;
          "net.core.optmem_max" = 56623104;
          "net.ipv4.tcp_rmem" = "4096 87380 56623104";
          "net.ipv4.tcp_wmem" = "4096 65536 56623104";
          # Forwarding for Kubernetes pod and service traffic.
          "net.ipv4.ip_forward" = 1;
          # Post-copy live migration (KubeVirt allowPostCopy, like Ganeti's
          # migration_caps=postcopy-ram) needs userfaultfd in QEMU, which
          # KubeVirt runs unprivileged; without this every KubeVirt migration
          # fails ("Postcopy is not supported: Userfaultfd not available").
          # Trade-off: any unprivileged process on the node (containers
          # included) may use userfaultfd, a common kernel-exploit helper.
          "vm.unprivileged_userfaultfd" = 1;
        };
        extraModulePackages = [
          (pkgs.drbd-kernel-module config.boot.kernelPackages) # DRBD 9.x
        ];

        # The LINSTOR satellite runs without the Piraeus drbd-module-loader
        # (DRBD comes from the host, see above), so it cannot load modules
        # itself. Load everything it needs at boot.
        kernelModules = [
          "drbd_transport_tcp"
          "dm_thin_pool"
          "dm_snapshot"
          "dm_crypt"
        ];
      };

      # LINSTOR DRBD resources use ports from 7000 (LINSTOR's default
      # TcpPortAutoRange is 7000-7999); 7788 and up are already open for
      # Ganeti, whose own DRBD port pool is 11000-14999.
      # LINSTOR satellites run in the host network: the controller (on any
      # node) connects to them on 3366 (plain) / 3367 (SSL).
      networking.firewall.allowedTCPPortRanges = [
        { from = 3366; to = 3367; }
        { from = 7000; to = 7787; }
      ];

      # Thin pool for LINSTOR in the Ganeti VG. Deliberately not part of the
      # disko layout: disko only formats with homelab.provision_disks=true
      # (which wipes Ganeti's volumes), whereas this has to appear on the
      # existing nodes too. Idempotent; never resizes or removes the pool.
      systemd.services.provision-linstor-thinpool = {
        description = "Create the LVM thin pool for LINSTOR";
        after = [ "provision-disks.service" ];
        requires = [ "provision-disks.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [ pkgs.lvm2 ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          set -eu -o pipefail
          if lvs "${vgGaneti}/${linstorThinPool}" >/dev/null 2>&1; then
            echo "Thin pool ${vgGaneti}/${linstorThinPool} already exists."
          else
            echo "Creating thin pool ${vgGaneti}/${linstorThinPool} (${linstorThinPoolSize})..."
            lvcreate --yes --type thin-pool -L ${linstorThinPoolSize} \
              --poolmetadatasize ${linstorThinPoolMetadataSize} \
              -n ${linstorThinPool} ${vgGaneti}
          fi
          lvchange -a y "${vgGaneti}/${linstorThinPool}"
        '';
      };

      systemd.services."serial-getty@ttyS1" = {
        enable = true;
        wantedBy = [ "getty.target" ];
        serviceConfig.Restart = "always";
      };

      documentation = {
        enable = true;
        man = {
          cache.enable = false;
          enable = true;
        };
      };

      services.fwupd.enable = true;
      services.fstrim.enable = true;

      disko.devices = {
        disk = {
          ssd = {
            device = nvmeDevice;
            type = "disk";
            name = "ssd";
            content = {
              type = "lvm_pv";
              vg = vgGaneti;
            };
          };
          hdd = {
            device = hddDevice;
            type = "disk";
            name = "hdd";
            content = {
              type = "gpt";
              partitions = {
                # EFI system partition cannot be a LV
                ESP = {
                  type = "EF00";
                  start = "1M";
                  end = "100M";
                  content = {
                    type = "filesystem";
                    format = "vfat";
                    mountpoint = "/boot";
                  };
                };
                pool_host = {
                  size = "100%";
                  content = {
                    type = "lvm_pv";
                    vg = vgHost;
                  };
                };
              };
            };
          };
        };

        lvm_vg = {
          "${vgHost}" = {
            type = "lvm_vg";
            lvs = {
              swap = {
                size = "32G";
                content = {
                  type = "swap";
                };
              };
              home = {
                size = "100G";
                content = {
                  type = "filesystem";
                  format = "xfs";
                  mountpoint = "/home";
                };
              };
              var = {
                size = "100%FREE";
                content = {
                  type = "filesystem";
                  format = "xfs";
                  mountpoint = "/var";
                };
              };
            };
          };

          "${vgGaneti}" = {
            type = "lvm_vg";
            lvs = { };
          };
        };
      };

      provisioning.disks.enable = true;
      # Leave the 32G swap LV off: kubelet (k3s) refuses to start with swap
      # on unless fail-swap-on is disabled.
      provisioning.disks.swap = false;

      environment.systemPackages = with pkgs;
        [
          cluster-verify
          python3
          git
          ethtool
          iperf3
          inetutils
          netcat
          linux-manual
          man-pages
          man-pages-posix
          nettools # arp
          arping
          vim
          swtpm # for TPM support
          vdo # for vdoformat
          thin-provisioning-tools # thin_check etc. for the LINSTOR thin pool
          iftop
          sysstat # iostat, sar
          pciutils # lspci
          smartmontools # smartctl
          nvme-cli
          fio
          stress-ng
          tcpdump
          lsof
        ];

      system.activationScripts.vdoSetup = {
        deps = [ "specialfs" ];
        text = ''
          ln -sf ${pkgs.vdo}/bin/vdoformat /usr/bin/vdoformat
        '';
      };

      # Recommended by Ganeti setup: prevent LVM from automatically scanning
      # DRBD devices for PV/VG/LV signatures. Note that this overwrites
      # `lvm.conf`, which is empty by default, unless you use snapshots, thin
      # volumes etc.
      # (see https://docs.ganeti.org/docs/ganeti/3.0/html/install.html#id24).
      #
      # Loop devices are rejected for the same reason: kubelet attaches every
      # block PVC (KubeVirt VM disks) to a loop device on the node running the
      # pod. Without this rule the host auto-activates the guest's own VG
      # (pool_state on every netbooted VM) through it, which keeps the loop
      # device busy, so the pod never finishes terminating on VM stop or
      # migration, and the host holds the LVs of a running guest.
      #
      # Because this is forced, the thin-provisioning-tools paths that
      # services.lvm.boot.thin would add are spelled out here: without
      # thin_check, LVM refuses to activate the LINSTOR thin pool.
      environment.etc."/lvm/lvm.conf".text = mkForce ''
        devices {
          filter = ["r|/dev/drbd[0-9]+|", "r|/dev/loop[0-9]+|"]
        }
        global {
        ${concatMapStringsSep "\n"
          (bin: "  ${bin}_executable = \"${pkgs.thin-provisioning-tools}/bin/${bin}\"")
          [ "thin_check" "thin_dump" "thin_repair" "cache_check" "cache_dump" "cache_repair" ]}
        }
      '';

      netboot-http = {
        cache = {
          # Physical boxes use a different VG for /var to virtual boxes.
          volumeGroup = "pool_host";
        };
        # We can't initialize enp0s31f6 (e1000e) NIC at boot because of AMT
        # weirdness ("reset blocked by ME"). Instead, we use the secondary NIC
        # enp3s0 (igc), and download the squashfs over a proxy (no default
        # gateway nor DNS for that network).
        httpProxy = "http://10.1.97.1:8080";
      };
    };
}
