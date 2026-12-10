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

  # Labels follow the Prometheus Operator's conventions (service, container,
  # metrics_path), which most dashboards (e.g. KubeVirt's) filter on.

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
      { target_label = "service"; replacement = "kubelet"; }
      { target_label = "metrics_path"; replacement = path; }
    ];
  };

  # Endpoints (EndpointSlices) of one service, with pod/node/container
  # labels. honorLabels: the metrics' own labels win over these (KubeVirt
  # reports node/namespace of the VM, not of the pod that exports them).
  serviceJob = { name, ns, service, port, scheme ? "http", honorLabels ? false, extra ? { } }: {
    job_name = name;
    inherit scheme;
    honor_labels = honorLabels;
    kubernetes_sd_configs = [{ role = "endpointslice"; namespaces.names = [ ns ]; }];
    relabel_configs = [
      { source_labels = [ "__meta_kubernetes_service_name" "__meta_kubernetes_endpointslice_port_name" ];
        regex = "${service};${port}"; action = "keep"; }
      { source_labels = [ "__meta_kubernetes_service_name" ]; target_label = "service"; }
      { source_labels = [ "__meta_kubernetes_pod_name" ]; target_label = "pod"; }
      { source_labels = [ "__meta_kubernetes_pod_container_name" ]; target_label = "container"; }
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
      # The kubelet's own metrics: pod start latency, volume/storage
      # operations, API client requests.
      (kubeletJob "kubelet-metrics" "/metrics")
      # 15s: the KubeVirt VM dashboard uses fixed rate(...[1m]) windows.
      (serviceJob {
        name = "kubevirt"; ns = "kubevirt"; service = "kubevirt-prometheus-metrics";
        port = "metrics"; scheme = "https"; honorLabels = true;
        extra = {
          scrape_interval = "15s";
          tls_config.insecure_skip_verify = true;
        };
      })
      (serviceJob {
        name = "linstor"; ns = "piraeus-datastore"; service = "linstor-controller"; port = "api";
      })
      # Its series describe other objects (their pod, namespace, node...).
      (serviceJob {
        name = "kube-state-metrics"; ns = "kube-system"; service = "kube-state-metrics";
        port = "http-metrics"; honorLabels = true;
      })
      # The API servers (k3s servers: aleph, bet, gimel, dalet). Not
      # scraped: etcd and the scheduler, which k3s serves on localhost only
      # (etcd only with etcd-expose-metrics).
      (serviceJob {
        name = "apiserver"; ns = "default"; service = "kubernetes"; port = "https"; scheme = "https";
        extra = {
          authorization.credentials_file = saToken;
          tls_config.insecure_skip_verify = true;
          # The largest histogram families, used by no dashboard here.
          metric_relabel_configs = [{
            source_labels = [ "__name__" ];
            regex = "apiserver_(request_sli_duration_seconds|request_body_size_bytes|response_sizes|watch_events_sizes|watch_list_duration_seconds|admission_.*)_bucket|etcd_request_duration_seconds_bucket";
            action = "drop";
          }];
        };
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
