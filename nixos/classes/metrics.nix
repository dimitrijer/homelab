{ config, lib, pkgs, ... }:

let
  mkLayout = (import ../layouts).mkLayout;
  dataDir = "/var/lib/grafana";
  domain = "metrics.homelab.tel";
  # Primary addresses of aleph, bet, gimel, dalet (k3s node IPs).
  k3sNodeAddresses = [ "10.1.100.2" "10.1.100.3" "10.1.100.4" "10.1.100.5" ];
  # uptime-kuma.homelab.tel, which monitors Prometheus and Alertmanager.
  uptimeKumaAddress = "10.1.98.6";
  credentials = "/run/credentials/alertmanager.service";

  # UID of the (hand-made) default Prometheus datasource in grafana.db.
  # Filled in for dashboards that only have a ''${DS_PROMETHEUS} import
  # placeholder; the others select a datasource through a variable.
  prometheusDatasourceUid = "deox6rmgrpr0ga";
  # Base clock of the nodes' i5-6500T, the KubeVirt VM dashboard's fallback
  # when node_cpu_frequency_hertz is not available.
  nodeCpuMhz = 2500;

  grafanaDotCom = id: revision: hash: pkgs.fetchurl {
    name = "grafana-dashboard-${toString id}-${toString revision}.json";
    url = "https://grafana.com/api/dashboards/${toString id}/revisions/${toString revision}/download";
    inherit hash;
  };

  # Provisioned dashboards, one folder per directory.
  dashboards = {
    # Node Exporter Full: the hosts (nodes and VMs) from the `node` job,
    # NVMe temperatures included (Hardware Misc). Replaces the copy imported
    # by hand in 2025 (unchanged, same UID rYdddlPWk).
    Hosts = {
      "node-exporter-full.json" = grafanaDotCom 1860 46 "sha256-5Y3cXcU11MkB+U2pZIvD49Wue2946Y4YW86LKJlhzqM=";
    };
    # Kubernetes / Views by dotdc: cluster, namespaces, nodes, pods (from
    # kube-state-metrics, kubelet/cAdvisor; cluster="k3s").
    Kubernetes = {
      "k8s-views-global.json" = grafanaDotCom 15757 47 "sha256-Tk+fxEt2K0C3nR7QPgiqzOFaN7X9t2CMgpB2w+VMgQA=";
      "k8s-views-namespaces.json" = grafanaDotCom 15758 48 "sha256-kuVRfWLL10DxaUSF+kTIgj7YY29z4lp8CEN0YdwH0Ys=";
      "k8s-views-nodes.json" = grafanaDotCom 15759 40 "sha256-mseUOBDODFRIey6xVBOcZBPUflYDne8cMumJnzZ97vY=";
      "k8s-views-pods.json" = grafanaDotCom 15760 43 "sha256-ycwiPCN3JwwYg3LZQpwI93d9jyPAR9wg8ak5qiC0Y5U=";
    };
    KubeVirt = {
      # Official, but unchanged since 2022. KubeVirt's client-go metrics
      # have since been renamed rest_client_* -> kubevirt_rest_client_*.
      # Still empty here: scheduler and etcd panels (k3s serves those
      # metrics on localhost only), and panels for events that did not
      # happen recently (phase transitions, pod starts, storage errors).
      "kubevirt-control-plane.json" = {
        src = pkgs.fetchurl {
          url = "https://raw.githubusercontent.com/kubevirt/monitoring/8e5747515aa4584e6cb7a83701798a55b7db2e1c/dashboards/grafana/kubevirt-control-plane.json";
          hash = "sha256-ETC1wpK2IYHU+93+ybfcoetO6oW/0ym6YhGoTC0FEzc=";
        };
        filter = ''
          walk(if type == "object" and (.expr | type) == "string" then
            .expr |= (gsub("\\brest_client_request_latency_seconds"; "kubevirt_rest_client_request_latency_seconds")
              | gsub("\\brest_client_rate_limiter_duration_seconds"; "kubevirt_rest_client_rate_limiter_duration_seconds")
              | gsub("\\brest_client_requests_total(?<s>\\{[^}]*pod=~)"; "kubevirt_rest_client_requests_total\\(.s)"))
          else . end)
        '';
      };
      # Per VM: CPU, memory, disk and network I/O (kubevirt_vmi_*).
      "kubevirt-vm.json" = grafanaDotCom 25834 1 "sha256-RXy4H+wdWNOJXzmbPgxRrFXW5tXVhbyP22b8tMRCyNk=";
      # Official: top 5 VMs by CPU, memory, storage, network. Its panels use
      # $datasource without defining the variable.
      "kubevirt-top-consumers.json" = {
        src = pkgs.fetchurl {
          url = "https://raw.githubusercontent.com/kubevirt/monitoring/0f72c98dc87d3e71a0a753e9f6673b9766bb3734/dashboards/openshift/kubevirt-top-consumers.json";
          hash = "sha256-mTqZqyYJKIhnmhuwh0Zrn9LSlzk0bZpNniLNxz6WxZs=";
        };
        filter = ''walk(if . == "$datasource" then "${prometheusDatasourceUid}" else . end)'';
      };
      # Cozystack's per-VM dashboard: CPU user/system, vCPU wait/steal,
      # memory, disk IOPS/throughput/latency per drive, network per NIC.
      "cozystack-virtual-machines.json" = pkgs.fetchurl {
        url = "https://raw.githubusercontent.com/cozystack/cozystack/20d437509858130e8b05fa4529bc0a008a86a439/dashboards/vm/virtual-machines.json";
        hash = "sha256-AY+rVeBbygyL6MGSsSQtvQcC9nJrbsJPIIMt+nnoeFo=";
      };
    };
    Storage = {
      # Piraeus' own dashboard for the operator version in k8s/piraeus.nix:
      # LINSTOR nodes, resources, storage pool capacity; DRBD state from
      # drbd-reactor (needs the `node` label, see the drbd job below).
      # It was derived from LINBIT's DRBD dashboard below and kept its UID
      # (f_tZtVlMz); a UID used twice blocks the whole provider.
      "piraeus-datastore.json" = {
        uid = "piraeus-datastore";
        src = pkgs.fetchurl {
          url = "https://raw.githubusercontent.com/piraeusdatastore/piraeus-operator/v2.12.1/config/extras/monitoring/piraeus-dashboard.json";
          hash = "sha256-QB185QEIu1KhN7vTO57tZue1eKsR1Qg/spDKr5e4zYE=";
        };
      };
      # LINBIT's drbd-reactor dashboard: all DRBD resources, Ganeti's too.
      "drbd.json" = grafanaDotCom 14339 2 "sha256-gj48Bw4478f3xOBXW9lI8fjU410CBlghSJL7GR00SnY=";
    };
  };

  # A dashboard is a file, or { src; uid?; filter?; }: uid overrides its
  # UID (UIDs must be unique across all provisioned dashboards), filter is a
  # jq filter applied to it. Import placeholders are filled in; every file
  # is checked to be valid JSON.
  dashboardsDir = pkgs.runCommand "grafana-dashboards" { nativeBuildInputs = [ pkgs.jq ]; }
    (lib.concatStrings (lib.mapAttrsToList
      (folder: files: ''
        mkdir -p "$out/${folder}"
      '' + lib.concatStrings (lib.mapAttrsToList
        (file: d:
          let
            src = d.src or d;
            uidFilter = if d ? uid then ".uid = \"${d.uid}\"" else ".";
            filterFile = pkgs.writeText "${file}.jq" "${uidFilter} | ${d.filter or "."}";
          in
          ''
            sed -e 's/''${DS_PROMETHEUS}/${prometheusDatasourceUid}/g' \
              -e 's/''${VAR_DEFAULT_CPU_FREQUENCY_MEGA_HERTZ}/${toString nodeCpuMhz}/g' \
              ${src} | jq -f ${filterFile} > "$out/${folder}/${file}"
          '')
        files))
      dashboards) + ''
      dups=$(jq -r .uid $(find $out -name '*.json') | sort | uniq -d)
      if [ -n "$dups" ]; then echo "duplicate dashboard UIDs: $dups" >&2; exit 1; fi
    '');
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
    # Dashboards from `dashboards` above, re-provisioned on every boot. They
    # can't be saved over in the UI ("Save as" makes an editable copy).
    provision = {
      enable = true;
      dashboards.settings.providers = [{
        name = "homelab";
        disableDeletion = true;
        options = {
          path = dashboardsDir;
          foldersFromFilesStructure = true;
        };
      }];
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
    k3sNodeAddresses + ''
    iptables -A nixos-fw -p tcp -s ${uptimeKumaAddress} -m multiport --dports 9090,9093 -j nixos-fw-accept
  '';

  age.secrets = {
    telegram-bot-token.file = ../secrets/telegram-bot-token.age;
    telegram-chat-id.file = ../secrets/telegram-chat-id.age;
    betterstack-heartbeat-url.file = ../secrets/betterstack-heartbeat-url.age;
    uptime-kuma-metrics-key = {
      file = ../secrets/uptime-kuma-metrics-key.age;
      owner = "prometheus";
    };
  };

  # Telegram for every alert; the always-firing Watchdog goes to the Better
  # Stack heartbeat instead (every minute), which alerts when it stops.
  services.prometheus.alertmanager = {
    enable = true;
    listenAddress = "0.0.0.0";
    webExternalUrl = "http://${domain}:9093";
    configuration = {
      route = {
        receiver = "telegram";
        group_by = [ "alertname" "cluster" ];
        group_wait = "30s";
        group_interval = "5m";
        repeat_interval = "4h";
        routes = [{
          matchers = [ ''alertname="Watchdog"'' ];
          receiver = "betterstack";
          group_wait = "0s";
          group_interval = "1m";
          repeat_interval = "1m";
        }];
      };
      receivers = [
        {
          name = "telegram";
          telegram_configs = [{
            bot_token_file = "${credentials}/telegram-bot-token";
            chat_id_file = "${credentials}/telegram-chat-id";
            parse_mode = "HTML";
            send_resolved = true;
          }];
        }
        {
          name = "betterstack";
          webhook_configs = [{
            url_file = "${credentials}/betterstack-heartbeat-url";
            send_resolved = false;
          }];
        }
      ];
    };
  };

  # amtool (silences, test alerts).
  environment.systemPackages = [ pkgs.prometheus-alertmanager ];

  # Alertmanager runs as a DynamicUser: hand it the root-owned secrets.
  systemd.services.alertmanager = {
    after = [ "agenix-install-secrets.service" ];
    requires = [ "agenix-install-secrets.service" ];
    serviceConfig.LoadCredential = map
      (name: "${name}:${config.age.secrets.${name}.path}")
      [ "telegram-bot-token" "telegram-chat-id" "betterstack-heartbeat-url" ];
  };
  systemd.services.prometheus = {
    after = [ "agenix-install-secrets.service" ];
    requires = [ "agenix-install-secrets.service" ];
  };

  services.prometheus = {
    enable = true;
    listenAddress = "0.0.0.0";
    extraFlags = [ "--web.enable-remote-write-receiver" ];
    alertmanagers = [{
      static_configs = [{ targets = [ "localhost:${toString config.services.prometheus.alertmanager.port}" ]; }];
    }];
    rules = [
      (builtins.toJSON (import ./metrics/alert-rules.nix))
      (builtins.toJSON {
        groups = [{
          name = "kubevirt-compat";
          rules = [{
            # Dropped by KubeVirt (1.10 has none); the KubeVirt VM dashboard
            # divides CPU time by it. One kubevirt_vmi_vcpu_seconds_total
            # series per vCPU (label id).
            record = "kubevirt_vmi_vcpu_count";
            expr = "count by (cluster, namespace, name, node) (count by (cluster, namespace, name, node, id) (kubevirt_vmi_vcpu_seconds_total))";
          }];
        }];
      })
    ];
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
        # node="aleph" etc., which the Piraeus dashboard filters DRBD by.
        relabel_configs = [{
          source_labels = [ "__address__" ];
          regex = "([^.]+)\\..*";
          target_label = "node";
        }];
      }
      # Uptime Kuma's own metrics (up = it is alive), API key as password.
      {
        job_name = "uptime-kuma";
        scrape_interval = "60s";
        scheme = "https";
        static_configs = [{ targets = [ "uptime-kuma.homelab.tel" ]; }];
        basic_auth = {
          username = "prometheus";
          password_file = config.age.secrets.uptime-kuma-metrics-key.path;
        };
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
