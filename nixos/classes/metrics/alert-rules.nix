# Prometheus alert rules (Alertmanager -> Telegram, Watchdog -> Better
# Stack). A curated subset of kubernetes-mixin, KubeVirt and Piraeus rules,
# adapted to the labels here: cluster="k3s" series come from the agent in
# k8s/monitoring.nix; LINSTOR series name the satellite in `exported_node`
# (`node` is the controller pod's node).
let
  rule = alert: severity: for: expr: summary: {
    inherit alert expr for;
    labels.severity = severity;
    annotations.summary = summary;
  };
  runbook = name: r: r // {
    annotations = r.annotations // { runbook_url = "https://runbooks.prometheus-operator.dev/runbooks/${name}"; };
  };
in
{
  groups = [
    {
      name = "meta";
      rules = [
        # Always firing: Alertmanager pings the Better Stack heartbeat with
        # it. Silence = Prometheus, rule evaluation or Alertmanager is dead.
        {
          alert = "Watchdog";
          expr = "vector(1)";
          labels.severity = "none";
          annotations.summary = "Alerting pipeline is alive";
        }
        (rule "TargetDown" "warning" "10m" "up == 0"
          "{{ $labels.job }} target {{ $labels.instance }} is down")
        (rule "ClusterMetricsMissing" "critical" "10m" ''absent(up{cluster="k3s"})''
          "No metrics from the k3s cluster (prometheus-agent or remote write broken)")
      ];
    }
    {
      name = "nodes";
      rules = [
        (rule "FilesystemAlmostFull" "warning" "15m"
          ''node_filesystem_avail_bytes{fstype!~"tmpfs|ramfs|squashfs|overlay|fuse.*"} / node_filesystem_size_bytes < 0.15''
          "{{ $labels.instance }} {{ $labels.mountpoint }}: {{ $value | humanizePercentage }} free")
        (rule "FilesystemFull" "critical" "5m"
          ''node_filesystem_avail_bytes{fstype!~"tmpfs|ramfs|squashfs|overlay|fuse.*"} / node_filesystem_size_bytes < 0.05''
          "{{ $labels.instance }} {{ $labels.mountpoint }}: {{ $value | humanizePercentage }} free")
        (rule "MemoryLow" "warning" "15m"
          "node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes < 0.10"
          "{{ $labels.instance }}: {{ $value | humanizePercentage }} memory available")
        # Composite sensor (temp1); idle-to-busy is 58-76 °C here.
        (rule "NvmeTemperatureHigh" "warning" "15m"
          ''node_hwmon_temp_celsius{chip="nvme_nvme0",sensor="temp1"} > 80''
          "{{ $labels.instance }} NVMe at {{ $value }} °C")
        (rule "NvmeTemperatureCritical" "critical" "5m"
          ''node_hwmon_temp_celsius{chip="nvme_nvme0",sensor="temp1"} >= on (instance, chip, sensor) node_hwmon_temp_crit_celsius''
          "{{ $labels.instance }} NVMe at {{ $value }} °C, at or above its critical threshold")
        (runbook "kubernetes/kubenodenotready"
          (rule "KubeNodeNotReady" "critical" "5m"
            ''kube_node_status_condition{condition="Ready",status="true"} == 0''
            "Node {{ $labels.node }} is not Ready"))
        (rule "KubeNodePressure" "warning" "5m"
          ''kube_node_status_condition{condition=~"MemoryPressure|DiskPressure|PIDPressure",status="true"} == 1''
          "Node {{ $labels.node }}: {{ $labels.condition }}")
        (rule "KubeNodeUnschedulable" "warning" "1h"
          "kube_node_spec_unschedulable == 1"
          "Node {{ $labels.node }} cordoned for over an hour")
      ];
    }
    {
      name = "workloads";
      rules = [
        (runbook "kubernetes/kubepodcrashlooping"
          (rule "KubePodCrashLooping" "warning" "0m"
            "increase(kube_pod_container_status_restarts_total[15m]) >= 3"
            "{{ $labels.namespace }}/{{ $labels.pod }} ({{ $labels.container }}) restarted {{ $value | printf \"%.0f\" }} times in 15m"))
        (runbook "kubernetes/kubepodnotready"
          (rule "KubePodNotReady" "warning" "15m"
            ''kube_pod_status_phase{phase=~"Pending|Unknown"} == 1 or (kube_pod_status_ready{condition="true"} == 0 and on (cluster, namespace, pod) kube_pod_status_phase{phase="Running"} == 1)''
            "{{ $labels.namespace }}/{{ $labels.pod }} not ready for 15m"))
        (runbook "kubernetes/kubedeploymentreplicasmismatch"
          (rule "KubeDeploymentReplicasMismatch" "warning" "15m"
            "kube_deployment_spec_replicas != kube_deployment_status_replicas_available"
            "Deployment {{ $labels.namespace }}/{{ $labels.deployment }}: replicas not available"))
        (runbook "kubernetes/kubedaemonsetrolloutstuck"
          (rule "KubeDaemonSetNotReady" "warning" "15m"
            "kube_daemonset_status_number_ready < kube_daemonset_status_desired_number_scheduled"
            "DaemonSet {{ $labels.namespace }}/{{ $labels.daemonset }}: not ready on every node"))
        (runbook "kubernetes/kubejobfailed"
          (rule "KubeJobFailed" "warning" "15m"
            "kube_job_failed > 0"
            "Job {{ $labels.namespace }}/{{ $labels.job_name }} failed"))
        (rule "KubePVCPending" "warning" "15m"
          ''kube_persistentvolumeclaim_status_phase{phase="Pending"} == 1''
          "PVC {{ $labels.namespace }}/{{ $labels.persistentvolumeclaim }} pending")
        (runbook "kubernetes/kubeapidown"
          (rule "KubeAPIDown" "critical" "5m"
            ''absent(up{job="apiserver"} == 1)''
            "No API server is scraped successfully"))
        (runbook "kubernetes/kubeapierrorshigh"
          (rule "KubeAPIErrorsHigh" "warning" "15m"
            ''sum by (cluster) (rate(apiserver_request_total{code=~"5.."}[5m])) / sum by (cluster) (rate(apiserver_request_total[5m])) > 0.05''
            "API server: {{ $value | humanizePercentage }} of requests fail"))
      ];
    }
    {
      name = "kubevirt";
      rules = [
        # A VM stopped on purpose: kubectl -n vms label vm <name> homelab.tel/stopped-ok=true
        (rule "KubeVirtVMNotRunning" "critical" "10m"
          ''kubevirt_vm_info{status_group!~"running|migrating"} == 1 unless on (cluster, namespace, name) kubevirt_vm_labels{label_homelab_tel_stopped_ok="true"}''
          "VM {{ $labels.namespace }}/{{ $labels.name }} is {{ $labels.status }}")
        (rule "KubeVirtComponentNotReady" "warning" "10m"
          ''{__name__=~"kubevirt_virt_(api|controller|handler|operator)_ready_status"} == 0''
          "{{ $labels.pod }} on {{ $labels.node }} not ready")
        (rule "KubeVirtMigrationStuck" "warning" "30m"
          "kubevirt_vmi_migrations_in_running_phase > 0 or kubevirt_vmi_migrations_in_pending_phase > 0 or kubevirt_vmi_migrations_in_scheduling_phase > 0"
          "A live migration has not finished for 30m")
      ];
    }
    {
      name = "storage";
      rules = [
        # LINSTOR node states: 2 = ONLINE.
        (rule "LinstorNodeNotOnline" "critical" "5m"
          "linstor_node_state != 2"
          "LINSTOR satellite {{ $labels.exported_node }} is not online (state {{ $value }})")
        # Volume states: 1 = UpToDate, 4 = Diskless.
        (rule "LinstorVolumeNotUpToDate" "warning" "15m"
          ''linstor_volume_state{storage_pool!="DfltDisklessStorPool"} != 1''
          "{{ $labels.resource }} on {{ $labels.exported_node }}: not UpToDate (state {{ $value }})")
        (rule "LinstorStoragePoolLow" "warning" "15m"
          ''linstor_storage_pool_capacity_free_bytes{storage_pool!="DfltDisklessStorPool"} / linstor_storage_pool_capacity_total_bytes < 0.25''
          "{{ $labels.storage_pool }} on {{ $labels.exported_node }}: {{ $value | humanizePercentage }} free")
        (rule "LinstorStoragePoolFull" "critical" "5m"
          ''linstor_storage_pool_capacity_free_bytes{storage_pool!="DfltDisklessStorPool"} / linstor_storage_pool_capacity_total_bytes < 0.15''
          "{{ $labels.storage_pool }} on {{ $labels.exported_node }}: {{ $value | humanizePercentage }} free (a full thin pool fails every volume there)")
        (rule "LinstorErrorReports" "warning" "0m"
          "increase(linstor_error_reports_count[1h]) > 0"
          "New LINSTOR error reports ({{ $labels.exported_node }}{{ $labels.module }}): linstor err l")
        (rule "DrbdDiskFailed" "critical" "1m"
          "drbd_device_unintentionaldiskless == 1"
          "DRBD {{ $labels.name }} on {{ $labels.node }} lost its disk")
        (rule "DrbdQuorumLost" "critical" "1m"
          "drbd_device_quorum == 0"
          "DRBD {{ $labels.name }} on {{ $labels.node }} has no quorum")
        (rule "DrbdResourceSuspended" "critical" "1m"
          "drbd_resource_suspended == 1"
          "DRBD {{ $labels.name }} on {{ $labels.node }}: I/O suspended")
        (rule "DrbdOutOfSync" "warning" "30m"
          "drbd_peerdevice_outofsync_bytes > 0"
          "DRBD {{ $labels.name }} on {{ $labels.node }}: {{ $value | humanize1024 }}B out of sync with {{ $labels.conn_name }} for 30m")
      ];
    }
  ];
}
