# cluster-verify: health check of the k3s cluster in the spirit of
# `gnt-cluster verify`. Exit 1 if any ERROR was found.

# `... | report` must update the counters in this shell.
shopt -s lastpipe

usage() {
  echo "usage: cluster-verify [-q|--quiet]" >&2
  echo "  -q  print only problems" >&2
}

quiet=0
case "${1:-}" in
  "") ;;
  -q|--quiet) quiet=1 ;;
  -h|--help) usage; exit 0 ;;
  *) usage; exit 2 ;;
esac

# On a node the admin kubeconfig is root-only (and KUBECONFIG points at it).
if [ ! -r "${KUBECONFIG:-$HOME/.kube/config}" ] && [ -e /etc/rancher/k3s/k3s.yaml ]; then
  if [ -r /etc/rancher/k3s/k3s.yaml ]; then
    export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
  else
    exec /run/wrappers/bin/sudo "$0" "$@"
  fi
fi

errfile=$(mktemp)
trap 'rm -f "$errfile"' EXIT

errors=0
warnings=0
section=""
section_shown=0

begin() {
  section="$1"
  section_shown=0
  if [ "$quiet" = 0 ]; then
    echo "* Verifying $section"
    section_shown=1
  fi
}

show_section() {
  if [ "$section_shown" = 0 ]; then
    echo "* Verifying $section"
    section_shown=1
  fi
}

# Reads "LEVEL<TAB>message" lines (ERROR, WARNING, INFO).
report() {
  local level msg
  while IFS=$'\t' read -r level msg; do
    case "$level" in
      ERROR) errors=$((errors + 1)); show_section; echo "  ERROR: $msg" ;;
      WARNING) warnings=$((warnings + 1)); show_section; echo "  WARNING: $msg" ;;
      INFO) [ "$quiet" = 1 ] || echo "  $msg" ;;
      "") ;;
      *) show_section; echo "  $level $msg" ;;
    esac
  done
}

# get VAR CMD...: stores CMD's output (JSON) in VAR; on failure reports
# an ERROR and returns 1.
get() {
  local var=$1 out
  shift
  if ! out=$("$@" </dev/null 2>"$errfile"); then
    printf 'ERROR\t%s: %s\n' "$*" "$(tail -1 "$errfile")" | report
    return 1
  fi
  printf -v "$var" '%s' "$out"
}

# Timestamps: strip fractional seconds, which fromdateiso8601 rejects.
jqdefs='def ts: sub("\\.[0-9]+"; "") | fromdateiso8601;
        def age: now - ts;
        def out(level; msg): "\(level)\t\(msg)";'

kjq() {
  jq -r "$jqdefs $1"
}

begin "API server"
if ! readyz=$(kubectl get --raw='/readyz?verbose' 2>&1); then
  printf 'ERROR\t/readyz failed: %s\n' "$(echo "$readyz" | grep -v '\] ok' | tr '\n' ' ')" | report
  echo "* API server not ready, nothing else can be checked"
  exit 1
fi

begin "nodes"
if get nodes kubectl get nodes -o json; then
  kjq '
    .items[] | .metadata.name as $n |
    (.status.conditions[] |
      if .type == "Ready" then
        select(.status != "True") | out("ERROR"; "node \($n): not Ready (\(.reason // "")): \(.message // "")")
      elif (.type | IN("MemoryPressure", "DiskPressure", "PIDPressure", "NetworkUnavailable")) then
        select(.status == "True") | out("ERROR"; "node \($n): \(.type): \(.message // "")")
      else empty end),
    (select(.spec.unschedulable) | out("WARNING"; "node \($n): unschedulable (cordoned)")),
    (.spec.taints // [] | .[] | out("WARNING"; "node \($n): taint \(.key)=\(.value // ""):\(.effect)"))
  ' <<<"$nodes" | report
  kjq '
    [.items[] | {n: .metadata.name, v: .status.nodeInfo.kubeletVersion}] |
    select((map(.v) | unique | length) > 1) |
    out("WARNING"; "kubelet versions differ: " + (map("\(.n)=\(.v)") | join(", ")))
  ' <<<"$nodes" | report
fi

begin "workloads"
if get workloads kubectl get deployments,daemonsets,statefulsets -A -o json; then
  kjq '
    .items[] | "\(.kind | ascii_downcase) \(.metadata.namespace)/\(.metadata.name)" as $w |
    if .kind == "DaemonSet" then
      select((.status.numberReady // 0) < (.status.desiredNumberScheduled // 0)) |
      out("ERROR"; "\($w): \(.status.numberReady // 0)/\(.status.desiredNumberScheduled) ready")
    else
      select((.status.readyReplicas // 0) < (.spec.replicas // 1)) |
      out("ERROR"; "\($w): \(.status.readyReplicas // 0)/\(.spec.replicas // 1) ready")
    end
  ' <<<"$workloads" | report
fi

begin "pods"
if get pods kubectl get pods -A -o json; then
  kjq '
    .items[] | "pod \(.metadata.namespace)/\(.metadata.name)" as $p |
    (.metadata.ownerReferences // [] | map(.kind)) as $owners |
    if .status.phase == "Pending" then
      select(.metadata.creationTimestamp | age > 300) |
      out("ERROR"; "\($p): Pending: " + ([.status.conditions[]? | select(.status != "True") | .message // .reason // empty] | join("; ")))
    elif .status.phase == "Failed" then
      out(if ($owners | index("Job")) then "WARNING" else "ERROR" end; "\($p): Failed: \(.status.reason // "") \(.status.message // "")")
    elif .status.phase == "Unknown" then
      out("ERROR"; "\($p): phase Unknown (node \(.spec.nodeName // "?") unreachable?)")
    elif .status.phase == "Running" then
      ((.status.conditions[]? | select(.type == "Ready" and .status != "True" and (.lastTransitionTime | age > 120))) as $c |
        out("ERROR"; "\($p): not ready since \($c.lastTransitionTime): " +
          ([$c.message // empty] + [.status.containerStatuses[]? | select(.ready | not) | "\(.name) \(.state | keys[0])"] | join("; ")))),
      (.status.containerStatuses[]? |
        select(.lastState.terminated.finishedAt // null | if . then age < 3600 else false end) |
        out("WARNING"; "\($p): container \(.name) restarted at \(.lastState.terminated.finishedAt) (\(.lastState.terminated.reason // "?"), \(.restartCount) restarts)"))
    else empty end
  ' <<<"$pods" | report
fi

begin "operators"
for kind in kubevirt cdi; do
  if get cr kubectl get "$kind" -A -o json; then
    kind=$kind kjq '
      (if .items == [] then out("ERROR"; "no \($ENV.kind) resource found") else empty end),
      (.items[] | "\(.kind) \(.metadata.name)" as $k |
        (select(.status.phase != "Deployed") | out("ERROR"; "\($k): phase \(.status.phase // "none")")),
        (.status.conditions[]? | select((.type == "Degraded" and .status == "True") or (.type == "Available" and .status != "True")) |
          out("ERROR"; "\($k): \(.type)=\(.status): \(.message // .reason // "")")))
    ' <<<"$cr" | report
  fi
done
if get cr kubectl get linstorclusters,linstorsatellites -o json; then
  kjq '
    .items[] | "\(.kind) \(.metadata.name)" as $k |
    .status.conditions[]? | select(.status != "True") |
    out("ERROR"; "\($k): \(.type)=\(.status): \(.message // .reason // "")")
  ' <<<"$cr" | report
fi

begin "API VIP (kube-vip)"
if get lease kubectl -n kube-system get lease plndr-cp-lock -o json; then
  kjq '
    .spec | if (.holderIdentity // "") == "" then out("ERROR"; "lease plndr-cp-lock has no holder")
    elif (.renewTime | age) > 30 then out("ERROR"; "lease plndr-cp-lock (holder \(.holderIdentity)) not renewed since \(.renewTime)")
    else out("INFO"; "held by \(.holderIdentity)") end
  ' <<<"$lease" | report
fi

begin "LINSTOR"
if get lnodes linstor -m node list; then
  kjq '.[0][] | select(.connection_status != "ONLINE") | out("ERROR"; "node \(.name): \(.connection_status)")' <<<"$lnodes" | report
fi
if get pools linstor -m storage-pool list; then
  kjq '
    .[0][] | select(.provider_kind != "DISKLESS") | "pool \(.storage_pool_name) on \(.node_name)" as $p |
    (.reports // [] | .[] | out("ERROR"; "\($p): \(.message)")),
    ((.free_capacity / .total_capacity * 100) as $free |
      if $free < 15 then out("ERROR"; "\($p): only \($free | floor)% free")
      elif $free < 25 then out("WARNING"; "\($p): only \($free | floor)% free")
      else empty end)
  ' <<<"$pools" | report
fi
if get resources linstor -m resource list; then
  kjq '
    .[0][] | "\(.name) on \(.node_name)" as $r |
    ((.flags // []) | index("DISKLESS") != null) as $diskless |
    (.volumes[]?.state | select(. != null) |
      (.disk_state as $d | select($d != "UpToDate" and ($d != "Diskless" or ($diskless | not))) |
        out("ERROR"; "\($r): disk \($d // "unknown")")),
      (.replication_states // {} | to_entries[] | select(.value.replication_state != "Established") |
        out("WARNING"; "\($r): replication to \(.key) \(.value.replication_state)"))),
    (.layer_object.drbd.connections // {} | to_entries[] | select(.value.connected | not) |
      out("ERROR"; "\($r): no connection to \(.key) (\(.value.message))"))
  ' <<<"$resources" | report
fi
if get errs linstor -m error-reports list --since 24h; then
  kjq '
    select(length > 0) |
    out("WARNING"; "\(length) error report(s) in the last 24 h, latest: \(.[-1].node_name): \(.[-1].exception): \(.[-1].exception_message // "") (linstor err l)")
  ' <<<"$errs" | report
fi

begin "volumes"
if get pvcs kubectl get pvc -A -o json; then
  kjq '.items[] | select(.status.phase != "Bound") | out("ERROR"; "pvc \(.metadata.namespace)/\(.metadata.name): \(.status.phase)")' <<<"$pvcs" | report
fi
if get snaps kubectl get volumesnapshots -A -o json; then
  kjq '.items[] | select(.status.readyToUse != true) | out("ERROR"; "volumesnapshot \(.metadata.namespace)/\(.metadata.name): not ready \(.status.error.message // "")")' <<<"$snaps" | report
fi

begin "virtual machines"
if get vms kubectl get vm -A -o json; then
  kjq '
    .items[] | "vm \(.metadata.namespace)/\(.metadata.name)" as $v |
    select(.metadata.labels["homelab.tel/stopped-ok"] != "true") |
    select(.status.printableStatus != "Running" or ([.status.conditions[]? | select(.type == "Ready")][0].status != "True")) |
    out("ERROR"; "\($v): \(.status.printableStatus // "unknown") (kubectl label vm ... homelab.tel/stopped-ok=true if intended)")
  ' <<<"$vms" | report
fi
if get vmis kubectl get vmi -A -o json; then
  kjq '.items[] | select(.status.phase != "Running") | out("ERROR"; "vmi \(.metadata.namespace)/\(.metadata.name): \(.status.phase) on \(.status.nodeName // "?")")' <<<"$vmis" | report
fi
if get migrations kubectl get vmim -A -o json; then
  kjq '
    .items[] | "migration \(.metadata.namespace)/\(.metadata.name) (vm \(.spec.vmiName))" as $m |
    if .status.phase == "Failed" then
      select(.metadata.creationTimestamp | age < 3600) | out("WARNING"; "\($m): failed")
    elif .status.phase != "Succeeded" then
      select(.metadata.creationTimestamp | age > 600) | out("ERROR"; "\($m): \(.status.phase) since \(.metadata.creationTimestamp)")
    else empty end
  ' <<<"$migrations" | report
fi

begin "k3s manifests"
if get failed kubectl -n kube-system get events --field-selector reason=ApplyManifestFailed -o json; then
  kjq '
    [.items[] | select((.lastTimestamp // .eventTime // .metadata.creationTimestamp) | age < 300)] |
    group_by(.involvedObject.name)[] | .[-1] |
    out("ERROR"; "addon \(.involvedObject.name) fails to apply: \(.message | sub("^Applying manifest at \"[^\"]*\" failed: "; "") | .[:300])")
  ' <<<"$failed" | report
fi

begin "networks"
for nad in lan98 lan99; do
  if ! kubectl -n default get network-attachment-definitions "$nad" >/dev/null 2>&1; then
    printf 'ERROR\tNetworkAttachmentDefinition default/%s missing\n' "$nad" | report
  fi
done

if [ "$quiet" = 0 ]; then
  begin "recent events (informational)"
  if get events kubectl get events -A --field-selector type=Warning -o json; then
    kjq '
      [.items[] | select((.lastTimestamp // .eventTime // .metadata.creationTimestamp) | age < 3600)] |
      group_by([.involvedObject.namespace, .involvedObject.kind, .involvedObject.name, .reason]) |
      map({n: (map(.count // 1) | add), e: .[-1]}) | sort_by(-.n) | .[:15][] |
      out("INFO"; "\(.n)x \(.e.reason) \(.e.involvedObject.kind | ascii_downcase) \(.e.involvedObject.namespace)/\(.e.involvedObject.name): \(.e.message | gsub("\n"; " ") | .[:150])")
    ' <<<"$events" | report
  fi
  if [ -n "${pods:-}" ]; then
    kjq '
      [.items[] | select(.status.phase == "Succeeded")] | length | select(. > 0) |
      out("INFO"; "\(.) finished pods left over (kubectl delete pods -A --field-selector=status.phase=Succeeded)")
    ' <<<"$pods" | report
  fi
fi

if [ "$quiet" = 0 ] || [ $((errors + warnings)) -gt 0 ]; then
  echo "* $errors error(s), $warnings warning(s)"
fi
[ "$errors" = 0 ]
