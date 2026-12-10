# kube-vip: a virtual IP for the Kubernetes API (port 6443), held by one of
# the k3s servers at a time and moved by ARP on br0 when that node goes away
# (leader election via a Lease in kube-system, ~15 s failover). Only the
# control plane: no LoadBalancer services (svc_enable is off).
#
# The DaemonSet is kube-vip's own output of
#   kube-vip manifest daemonset --interface br0 --address <vip> --inCluster \
#     --taint --controlplane --arp --leaderElection
# for this version; the RBAC is upstream's kube-vip.io/manifests/rbac.yaml.
# The VIP and its name are in the API server certificate (tls-san,
# ganeti-node.nix); kubeconfigs use https://<name or vip>:6443.
{ apiVip }:

let
  version = "v1.3.2";
  image = "ghcr.io/kube-vip/kube-vip:${version}@sha256:686f5858b7ed53fab58099424b048b680c5418084739a5d431d23a22a761b116";
  namespace = "kube-system";
in
{
  kube-vip-serviceaccount.content = {
    apiVersion = "v1";
    kind = "ServiceAccount";
    metadata = { name = "kube-vip"; inherit namespace; };
  };

  kube-vip-clusterrole.content = {
    apiVersion = "rbac.authorization.k8s.io/v1";
    kind = "ClusterRole";
    metadata.name = "system:kube-vip-role";
    rules = [
      { apiGroups = [ "" ]; resources = [ "services/status" ]; verbs = [ "update" ]; }
      { apiGroups = [ "" ]; resources = [ "services" "endpoints" ]; verbs = [ "list" "get" "watch" "update" ]; }
      { apiGroups = [ "" ]; resources = [ "nodes" ]; verbs = [ "list" "get" "watch" "update" "patch" ]; }
      { apiGroups = [ "coordination.k8s.io" ]; resources = [ "leases" ]; verbs = [ "list" "get" "watch" "update" "create" ]; }
      { apiGroups = [ "discovery.k8s.io" ]; resources = [ "endpointslices" ]; verbs = [ "list" "get" "watch" "update" ]; }
      { apiGroups = [ "" ]; resources = [ "pods" ]; verbs = [ "list" ]; }
    ];
  };

  kube-vip-clusterrolebinding.content = {
    apiVersion = "rbac.authorization.k8s.io/v1";
    kind = "ClusterRoleBinding";
    metadata.name = "system:kube-vip-binding";
    roleRef = { apiGroup = "rbac.authorization.k8s.io"; kind = "ClusterRole"; name = "system:kube-vip-role"; };
    subjects = [{ kind = "ServiceAccount"; name = "kube-vip"; inherit namespace; }];
  };

  kube-vip.content = {
    apiVersion = "apps/v1";
    kind = "DaemonSet";
    metadata = {
      name = "kube-vip-ds";
      inherit namespace;
      labels = { "app.kubernetes.io/name" = "kube-vip-ds"; "app.kubernetes.io/version" = version; };
    };
    spec = {
      selector.matchLabels."app.kubernetes.io/name" = "kube-vip-ds";
      template = {
        metadata.labels = { "app.kubernetes.io/name" = "kube-vip-ds"; "app.kubernetes.io/version" = version; };
        spec = {
          # All four nodes are k3s servers (control-plane).
          affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms = [{
            matchExpressions = [{ key = "node-role.kubernetes.io/control-plane"; operator = "Exists"; }];
          }];
          hostNetwork = true;
          serviceAccountName = "kube-vip";
          tolerations = [
            { effect = "NoSchedule"; operator = "Exists"; }
            { effect = "NoExecute"; operator = "Exists"; }
          ];
          containers = [{
            name = "kube-vip";
            inherit image;
            imagePullPolicy = "IfNotPresent";
            args = [ "manager" ];
            env = (map (e: { name = builtins.elemAt e 0; value = builtins.elemAt e 1; }) [
              [ "vip_arp" "true" ]
              [ "port" "6443" ]
              [ "vip_interface" "br0" ]
              [ "vip_subnet" "32" ]
              [ "dns_mode" "first" ]
              [ "dhcp_mode" "ipv4" ]
              [ "cp_enable" "true" ]
              [ "cp_namespace" namespace ]
              [ "vip_leaderelection" "true" ]
              [ "vip_leasename" "plndr-cp-lock" ]
              [ "vip_leaseduration" "15" ]
              [ "vip_renewdeadline" "10" ]
              [ "vip_retryperiod" "2" ]
              [ "address" apiVip ]
              [ "prometheus_server" ":2112" ]
            ]) ++ [{
              name = "vip_nodename";
              valueFrom.fieldRef.fieldPath = "spec.nodeName";
            }];
            securityContext.capabilities = {
              add = [ "NET_ADMIN" "NET_RAW" ];
              drop = [ "ALL" ];
            };
          }];
        };
      };
    };
  };
}
