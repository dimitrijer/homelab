# Secondary networks for pods and KubeVirt VMs: Multus (thick plugin) plus
# ovs-cni, attaching interfaces to the host's Open vSwitch bridge br0 with
# an access VLAN, i.e. onto the same lan98/lan99 networks as Ganeti
# instances. Layer 2 is the same on every node, so a VM keeps its address
# (and MAC) when it live-migrates.
#
# Both are adapted to k3s, which keeps CNI plugins and configs in its own
# directories instead of /opt/cni/bin and /etc/cni/net.d.
{ fetchurl, runCommand }:

let
  multusVersion = "v4.3.2";
  # ghcr.io/k8snetworkplumbingwg/multus-cni:v4.3.2-thick
  multusImage = "ghcr.io/k8snetworkplumbingwg/multus-cni@sha256:109b885d8752fe7a7bc3b2371750bfad6789b8b8e2d0b0820b337386ba9b93c9";
  # ghcr.io/k8snetworkplumbingwg/ovs-cni-plugin:v0.40.0
  ovsCniImage = "ghcr.io/k8snetworkplumbingwg/ovs-cni-plugin@sha256:e59f7ed19d305e0d99db5eb58be52b49394164f3eea0c6db66e6083df5b7d8f2";

  # k3s' containerd CNI settings (bin_dirs / conf_dir in
  # /var/lib/rancher/k3s/agent/etc/containerd/config.toml).
  k3sDataDir = "/var/lib/rancher/k3s/data";
  k3sCniBinDir = "${k3sDataDir}/cni";
  k3sCniConfDir = "/var/lib/rancher/k3s/agent/etc/cni/net.d";

  bridge = "br0";

  # VLAN networks, as NetworkAttachmentDefinitions in the default namespace
  # (reference them from other namespaces as "default/<name>").
  vlans = {
    lan98 = 98;
    lan99 = 99;
  };

  multusUpstream = fetchurl {
    url = "https://raw.githubusercontent.com/k8snetworkplumbingwg/multus-cni/${multusVersion}/deployments/multus-daemonset-thick.yml";
    hash = "sha256-XiU5OzgpMYNrSKd6CFxTaxM9VF3CoSVHAkQupMDy7XM=";
  };

  mkNetwork = name: vlan: {
    name = "network-${name}";
    value.content = {
      apiVersion = "k8s.cni.cncf.io/v1";
      kind = "NetworkAttachmentDefinition";
      metadata = {
        inherit name;
        namespace = "default";
        # Only schedule onto nodes whose ovs-cni marker reports the bridge.
        annotations."k8s.v1.cni.cncf.io/resourceName" = "ovs-cni.network.kubevirt.io/${bridge}";
      };
      # Access port (untagged in the guest), like Ganeti's vlan=.<id>. No
      # IPAM: the guest configures its address itself (cloud-init or DHCP
      # from the router).
      spec.config = builtins.toJSON {
        cniVersion = "0.4.0";
        type = "ovs";
        inherit bridge vlan;
      };
    };
  };
in
{
  # Upstream thick-plugin DaemonSet, pinned and pointed at k3s' CNI
  # directories. Multus runs delegate plugins chrooted into the host
  # (chrootDir), so binDir is the host path, and it looks plugins up inside
  # its own pod at that same path. k3s' plugins there are absolute symlinks
  # into /var/lib/rancher/k3s/data/<hash>/bin, which on NixOS point on into
  # /nix/store (k3s-cni-plugins), so the daemon gets all of
  # /var/lib/rancher/k3s/data and /nix/store (read-only, at the same paths)
  # rather than just cni/; otherwise every lookup fails ("failed to find
  # plugin"). The install init container still writes multus-shim into cni/.
  multus.source = runCommand "multus-${multusVersion}.yaml"
    {
      daemonCniMountOld = ''
        - name: cnibin
                      mountPath: /opt/cni/bin'';
      daemonCniMountNew = ''
        - name: k3s-data
                      mountPath: ${k3sDataDir}
                      readOnly: true
                    - name: nix-store
                      mountPath: /nix/store
                      readOnly: true'';
      # Multus looks pods up in an informer cache and falls back to live API
      # queries, which its client throttles (a few QPS). After all nodes
      # rebooted, client-go's streaming "watch-list" initial sync never got
      # its end-of-initial-events bookmark from the busy API server, so the
      # cache never synced, every CNI ADD/DEL queued behind throttled queries
      # for up to a minute, exceeded the kubelet's 2 min CRI timeout and was
      # retried: CoreDNS and the LINSTOR CSI pods stayed down for good. Use the
      # classic LIST+WATCH initial sync instead.
      envOld = ''
        env:
                    - name: MULTUS_NODE_NAME'';
      envNew = ''
        env:
                    - name: KUBE_FEATURE_WatchListClient
                      value: "false"
                    - name: MULTUS_NODE_NAME'';
      # Delegate plugins (flannel, ovs, ...) run as children of the daemon,
      # chrooted to the host but in the daemon's container cgroup, so they
      # count against its memory limit. Upstream's 50Mi/100m is enough for one
      # pod at a time; after a full-cluster boot each node sets up dozens of
      # sandboxes at once, the daemon was OOM-killed (memcg) mid-request,
      # in-flight CNI calls hung until the kubelet's timeouts, the node went
      # NotReady ("container runtime is down") and CoreDNS/CSI never started.
      resourcesOld = ''
        resources:
                    requests:
                      cpu: "100m"
                      memory: "50Mi"
                    limits:
                      cpu: "100m"
                      memory: "50Mi"'';
      resourcesNew = ''
        resources:
                    requests:
                      cpu: "100m"
                      memory: "100Mi"
                    limits:
                      memory: "1Gi"'';
      volumesOld = ''
        volumes:
                - name: cni'';
      volumesNew = ''
        volumes:
                - name: k3s-data
                  hostPath:
                    path: ${k3sDataDir}
                - name: nix-store
                  hostPath:
                    path: /nix/store
                - name: cni'';
    } ''
    cp ${multusUpstream} $out
    chmod +w $out
    substituteInPlace $out \
      --replace-fail "ghcr.io/k8snetworkplumbingwg/multus-cni:snapshot-thick" "${multusImage}" \
      --replace-fail '"chrootDir": "/hostroot",' '"chrootDir": "/hostroot",
            "binDir": "${k3sCniBinDir}",' \
      --replace-fail "$daemonCniMountOld" "$daemonCniMountNew" \
      --replace-fail "$volumesOld" "$volumesNew" \
      --replace-fail "$envOld" "$envNew" \
      --replace-fail "$resourcesOld" "$resourcesNew" \
      --replace-fail "path: /opt/cni/bin" "path: ${k3sCniBinDir}" \
      --replace-fail "path: /etc/cni/net.d" "path: ${k3sCniConfDir}"
  '';

  # ovs-cni: installs the "ovs" plugin into k3s' CNI bin dir and runs the
  # marker, which advertises each node's OVS bridges as node resources. The
  # upstream example manifest uses :latest, so it is written out here.
  ovs-cni-serviceaccount.content = {
    apiVersion = "v1";
    kind = "ServiceAccount";
    metadata = {
      name = "ovs-cni-marker";
      namespace = "kube-system";
    };
  };

  ovs-cni-clusterrole.content = {
    apiVersion = "rbac.authorization.k8s.io/v1";
    kind = "ClusterRole";
    metadata.name = "ovs-cni-marker-cr";
    rules = [{
      apiGroups = [ "" ];
      resources = [ "nodes" "nodes/status" ];
      verbs = [ "get" "update" "patch" ];
    }];
  };

  ovs-cni-clusterrolebinding.content = {
    apiVersion = "rbac.authorization.k8s.io/v1";
    kind = "ClusterRoleBinding";
    metadata.name = "ovs-cni-marker-crb";
    roleRef = {
      apiGroup = "rbac.authorization.k8s.io";
      kind = "ClusterRole";
      name = "ovs-cni-marker-cr";
    };
    subjects = [{
      kind = "ServiceAccount";
      name = "ovs-cni-marker";
      namespace = "kube-system";
    }];
  };

  ovs-cni.content = {
    apiVersion = "apps/v1";
    kind = "DaemonSet";
    metadata = {
      name = "ovs-cni";
      namespace = "kube-system";
      labels = {
        tier = "node";
        app = "ovs-cni";
      };
    };
    spec = {
      selector.matchLabels.app = "ovs-cni";
      updateStrategy = {
        type = "RollingUpdate";
        rollingUpdate.maxUnavailable = 1;
      };
      template = {
        metadata.labels = {
          tier = "node";
          app = "ovs-cni";
        };
        spec = {
          serviceAccountName = "ovs-cni-marker";
          hostNetwork = true;
          priorityClassName = "system-node-critical";
          nodeSelector."kubernetes.io/os" = "linux";
          tolerations = [{ operator = "Exists"; }];
          initContainers = [{
            name = "ovs-cni-plugin";
            image = ovsCniImage;
            command = [ "/bin/sh" "-c" ];
            args = [ "cp /ovs /host/cni/bin/ovs" ];
            securityContext = {
              privileged = true;
              readOnlyRootFilesystem = true;
            };
            resources.requests = {
              cpu = "10m";
              memory = "15Mi";
            };
            volumeMounts = [{
              name = "cnibin";
              mountPath = "/host/cni/bin";
            }];
          }];
          containers = [{
            name = "ovs-cni-marker";
            image = ovsCniImage;
            command = [ "/marker" ];
            args = [
              "-v"
              "3"
              "-logtostderr"
              "-node-name"
              "$(NODE_NAME)"
              "-ovs-socket"
              "unix:/host/run/openvswitch/db.sock"
              "-healthcheck-interval=60"
            ];
            env = [{
              name = "NODE_NAME";
              valueFrom.fieldRef.fieldPath = "spec.nodeName";
            }];
            securityContext = {
              privileged = true;
              readOnlyRootFilesystem = true;
            };
            resources.requests = {
              cpu = "10m";
              memory = "10Mi";
            };
            livenessProbe = {
              exec.command = [ "sh" "-c" "find /tmp/healthy -mmin -2 | grep -q /tmp/healthy" ];
              initialDelaySeconds = 60;
              periodSeconds = 60;
            };
            terminationMessagePolicy = "FallbackToLogsOnError";
            volumeMounts = [
              {
                name = "ovs-run";
                mountPath = "/host/run/openvswitch";
              }
              {
                name = "tmp";
                mountPath = "/tmp";
              }
            ];
          }];
          volumes = [
            {
              name = "cnibin";
              hostPath.path = k3sCniBinDir;
            }
            {
              # The stock nixpkgs Open vSwitch (Ganeti's br0).
              name = "ovs-run";
              hostPath.path = "/run/openvswitch";
            }
            {
              name = "tmp";
              emptyDir = { };
            }
          ];
        };
      };
    };
  };
} // builtins.listToAttrs (builtins.attrValues (builtins.mapAttrs mkNetwork vlans))
