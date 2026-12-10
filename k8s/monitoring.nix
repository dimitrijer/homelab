# Cluster metrics for the Prometheus in the `metrics` VM (Grafana there too).
# Cluster-internal endpoints (pod IPs on flannel) are not reachable from the
# VM, so a Prometheus in agent mode (scrape + forward, no local TSDB) runs in
# the cluster and remote-writes to the VM's Prometheus, whose remote-write
# receiver accepts writes from the four nodes only (nixos/classes/metrics.nix;
# pod traffic leaving the cluster is masqueraded to the node's address).
#
# Scraped (all series get cluster="k3s"):
#   - kubelet /metrics/resource and /metrics/cadvisor: CPU, memory, I/O per
#     node, pod and container (= per virt-launcher, i.e. per VM)
#   - KubeVirt (service kubevirt-prometheus-metrics): kubevirt_vmi_* per VM
#     (vCPU, memory, disk and network I/O, migrations) and the components
#   - LINSTOR controller: linstor_storage_pool_capacity_{free,total}_bytes
#     per node, volume and resource state (a full thin pool fails every
#     LINSTOR volume on that node)
#   - kube-state-metrics: requests/limits, pod/PVC/node state
# Host metrics (incl. NVMe temperatures, node_hwmon_temp_celsius{chip=
# "nvme_nvme0"}) come from node_exporter, scraped by the VM directly.
{ fetchurl, runCommand, writeText, lib }:

let
  namespace = "monitoring";

  ksmVersion = "v2.20.0";
  ksmBase = "https://raw.githubusercontent.com/kubernetes/kube-state-metrics/${ksmVersion}/examples/standard";
  ksmFiles = [
    { name = "service-account"; hash = "sha256-kfJFiKxPiUS5IR/M79zp7nBDRnbopKVaFNabx/aK4KU="; }
    { name = "cluster-role"; hash = "sha256-REdUREOFm+f3Deykjky3XTCwt9oJDLnpFMnAj5f35iw="; }
    { name = "cluster-role-binding"; hash = "sha256-r9UTqdul/+GkEo5PYSeI3MzDFPtYr673pifFBiKVcN8="; }
    { name = "deployment"; hash = "sha256-CNV2gsARe9pQuOiUvhZpAB5Jzg/z5gwR/MxvVt+8ny4="; }
    { name = "service"; hash = "sha256-76mBP7amotEbUJz08usKsESTW0FTtCXml9SzHH9vQqQ="; }
  ];
  ksmFetched = map (f: fetchurl { url = "${ksmBase}/${f.name}.yaml"; inherit (f) hash; }) ksmFiles;

  prometheusImage = "quay.io/prometheus/prometheus:v3.16.0";
  remoteWriteUrl = "http://metrics.homelab.tel:9090/api/v1/write";

  saToken = "/var/run/secrets/kubernetes.io/serviceaccount/token";

  # k3s' kubelets serve self-signed certificates.
  kubeletJob = name: path: {
    job_name = name;
    scheme = "https";
    metrics_path = path;
    authorization.credentials_file = saToken;
    tls_config.insecure_skip_verify = true;
    kubernetes_sd_configs = [{ role = "node"; }];
    relabel_configs = [
      { source_labels = [ "__meta_kubernetes_node_name" ]; target_label = "node"; }
    ];
  };

  # Endpoints (EndpointSlices) of one service, with pod/node labels.
  serviceJob = { name, ns, service, port, scheme ? "http", extra ? { } }: {
    job_name = name;
    inherit scheme;
    kubernetes_sd_configs = [{ role = "endpointslice"; namespaces.names = [ ns ]; }];
    relabel_configs = [
      { source_labels = [ "__meta_kubernetes_service_name" "__meta_kubernetes_endpointslice_port_name" ];
        regex = "${service};${port}"; action = "keep"; }
      { source_labels = [ "__meta_kubernetes_pod_name" ]; target_label = "pod"; }
      { source_labels = [ "__meta_kubernetes_pod_node_name" ]; target_label = "node"; }
    ];
  } // extra;

  agentConfig = {
    global = {
      scrape_interval = "30s";
      external_labels.cluster = "k3s";
    };
    scrape_configs = [
      (kubeletJob "kubelet" "/metrics/resource")
      (kubeletJob "cadvisor" "/metrics/cadvisor")
      (serviceJob {
        name = "kubevirt"; ns = "kubevirt"; service = "kubevirt-prometheus-metrics";
        port = "metrics"; scheme = "https";
        extra.tls_config.insecure_skip_verify = true;
      })
      (serviceJob {
        name = "linstor"; ns = "piraeus-datastore"; service = "linstor-controller"; port = "api";
        # Error reports are a large, slow part of the default output.
        extra.params.error_reports = [ "false" ];
      })
      (serviceJob {
        name = "kube-state-metrics"; ns = "kube-system"; service = "kube-state-metrics";
        port = "http-metrics";
      })
    ];
    remote_write = [{ url = remoteWriteUrl; }];
  };
in
{
  # Upstream's standard example (namespace kube-system), pinned by hash.
  kube-state-metrics.source = runCommand "kube-state-metrics-${ksmVersion}.yaml" { } ''
    for f in ${toString ksmFetched}; do
      echo "---"
      cat "$f"
      echo
    done > $out
  '';

  # One JSON document per object (JSON is valid YAML).
  prometheus-agent.source = writeText "prometheus-agent.yaml" (lib.concatMapStringsSep "\n---\n" builtins.toJSON [
      { apiVersion = "v1"; kind = "Namespace"; metadata.name = namespace; }
      {
        apiVersion = "v1";
        kind = "ServiceAccount";
        metadata = { name = "prometheus-agent"; inherit namespace; };
      }
      {
        apiVersion = "rbac.authorization.k8s.io/v1";
        kind = "ClusterRole";
        metadata.name = "prometheus-agent";
        rules = [
          { apiGroups = [ "" ]; resources = [ "nodes" "nodes/metrics" "services" "pods" ];
            verbs = [ "get" "list" "watch" ]; }
          { apiGroups = [ "discovery.k8s.io" ]; resources = [ "endpointslices" ];
            verbs = [ "get" "list" "watch" ]; }
          { nonResourceURLs = [ "/metrics" ]; verbs = [ "get" ]; }
        ];
      }
      {
        apiVersion = "rbac.authorization.k8s.io/v1";
        kind = "ClusterRoleBinding";
        metadata.name = "prometheus-agent";
        roleRef = { apiGroup = "rbac.authorization.k8s.io"; kind = "ClusterRole"; name = "prometheus-agent"; };
        subjects = [{ kind = "ServiceAccount"; name = "prometheus-agent"; inherit namespace; }];
      }
      {
        apiVersion = "v1";
        kind = "ConfigMap";
        metadata = { name = "prometheus-agent"; inherit namespace; };
        # JSON is valid YAML.
        data."prometheus.yml" = builtins.toJSON agentConfig;
      }
      {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = { name = "prometheus-agent"; inherit namespace; };
        spec = {
          replicas = 1;
          selector.matchLabels.app = "prometheus-agent";
          template = {
            metadata = {
              labels.app = "prometheus-agent";
              # Restart on config changes (k3s re-applies the manifest).
              annotations."homelab/config-hash" = builtins.hashString "sha256" (builtins.toJSON agentConfig);
            };
            spec = {
              serviceAccountName = "prometheus-agent";
              securityContext = { runAsNonRoot = true; runAsUser = 65534; fsGroup = 65534; };
              containers = [{
                name = "prometheus";
                image = prometheusImage;
                args = [
                  "--agent"
                  "--config.file=/etc/prometheus/prometheus.yml"
                  "--storage.agent.path=/prometheus"
                  "--web.listen-address=:9090"
                ];
                ports = [{ name = "http"; containerPort = 9090; }];
                readinessProbe.httpGet = { path = "/-/ready"; port = "http"; };
                resources = {
                  requests = { cpu = "50m"; memory = "128Mi"; };
                  limits.memory = "512Mi";
                };
                volumeMounts = [
                  { name = "config"; mountPath = "/etc/prometheus"; }
                  { name = "wal"; mountPath = "/prometheus"; }
                ];
              }];
              volumes = [
                { name = "config"; configMap.name = "prometheus-agent"; }
                # Write-ahead log of samples not yet sent; lost on restart.
                { name = "wal"; emptyDir.sizeLimit = "2Gi"; }
              ];
            };
          };
        };
      }
  ]);
}
