{ config, lib, ... }:

let
  mkLayout = (import ../layouts).mkLayout;
  dataDir = "/var/lib/grafana";
  domain = "metrics.homelab.tel";
  # Primary addresses of aleph, bet, gimel, dalet (k3s node IPs).
  k3sNodeAddresses = [ "10.1.100.2" "10.1.100.3" "10.1.100.4" "10.1.100.5" ];
in
{
  imports = [
    ../modules/common-vm.nix
    ../modules/acme-nginx-reverse-proxy.nix
    ../modules/provisioning/disks.nix
  ];

  services.grafana = {
    inherit dataDir;
    enable = true;
    settings = {
      server = {
        inherit domain;
      };
      # Hard-coded former upstream default. Existing DB was encrypted with
      # this key; rotating would require the 3rd-party re-encryption tool
      # since 26.05 dropped the default with no in-tree migration path.
      security.secret_key = "SW2YcwTIb9zpOOhoPsMm";
    };
  };

  # Remote-write receiver for the Prometheus agent in the k3s cluster
  # (k8s/monitoring.nix: kubelet, KubeVirt, LINSTOR, kube-state-metrics,
  # cluster="k3s"). Port 9090 is reachable from the k3s nodes only: pod
  # traffic leaving the cluster is masqueraded to the node's address.
  networking.firewall.extraCommands = lib.concatMapStrings
    (ip: ''
      iptables -A nixos-fw -p tcp -s ${ip} --dport 9090 -j nixos-fw-accept
    '')
    k3sNodeAddresses;

  services.prometheus = {
    enable = true;
    listenAddress = "0.0.0.0";
    extraFlags = [ "--web.enable-remote-write-receiver" ];
    scrapeConfigs = [
      {
        job_name = "prometheus";
        scrape_interval = "15s";
        static_configs = [{
          targets = [ "localhost:9090" ];
        }];
      }
      {
        job_name = "node";
        scrape_interval = "15s";
        dns_sd_configs = [{
          names = [ "scrape-targets.homelab.tel" ];
          refresh_interval = "300s";
        }];
      }
      {
        job_name = "drbd";
        scrape_interval = "15s";
        static_configs = [{
          targets = map (node: "${node}.homelab.tel:9942") [ "aleph" "bet" "gimel" "dalet" ];
        }];
      }
      {
        job_name = "ganeti";
        scrape_interval = "15s";
        static_configs = [{
          targets = [ "gnt.homelab.tel:8000" ];
        }];
      }
    ];
  };

  provisioning.disks = {
    enable = true;
    ensureDirs = [{
      path = config.services.grafana.dataDir;
      owner = "grafana";
      group = "grafana";
    }];
  };

  disko.devices = mkLayout { };

  services.acme-nginx-reverse-proxy = {
    enable = true;
    inherit domain;
    redirectDomains = [ "metrics" "grafana" ];
    upstreamAddress = config.services.grafana.settings.server.http_addr;
    upstreamPort = config.services.grafana.settings.server.http_port;
  };
}
