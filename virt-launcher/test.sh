# Usage: test-virt-launcher <image> [<other image>]
#
# For each image: the file capability, the node labeller, the programs
# KubeVirt runs, a VMI booted by virt-launcher itself (standalone mode), and
# a Linux guest with a NIC. With two images it also diffs what libvirt, QEMU
# and the guest report. Then it live-migrates the guest between all
# combinations of the images. Containers have no network; the image must be
# loaded in podman. Results are kept in $OUT (default: a new directory).

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: $0 <image> [<other image>]" >&2
  exit 2
fi

A=$1
B=${2:-}
OUT=${OUT:-$(mktemp -d -t virt-launcher-test.XXXXXX)}
RUN=$OUT/run
UID_=11111111-2222-3333-4444-555555555555
PREFIX=virt-launcher-test-$$
DOMAIN=test_vm
PRIVATE=/var/run/kubevirt-private
failures=0

cleanup() {
  podman ps -aq --filter "name=^$PREFIX-" | xargs -r podman rm -f -t 0 >/dev/null
  podman unshare rm -rf "$RUN"
}
trap cleanup EXIT

mkdir -p "$RUN/cgroup/cpuset" "$RUN/shared"
chmod 0777 "$RUN/shared"
# virt-launcher reads the pod's CPU set; rootless podman has no cpuset. A
# plain directory looks like cgroup v1 to it.
echo "0-$(($(nproc) - 1))" > "$RUN/cgroup/cpuset/cpuset.cpus"

check() { # check <description> <command...>
  local what=$1
  shift
  if "$@"; then
    echo "ok      $what"
  else
    echo "FAILED  $what"
    failures=$((failures + 1))
  fi
}

vmi() { # vmi [<more firmware settings>]
  cat <<YAML
apiVersion: kubevirt.io/v1
kind: VirtualMachineInstance
metadata: { name: vm, namespace: test, uid: $UID_ }
spec:
  architecture: amd64
  domain:
    firmware:
      uuid: 5d307ca9-b3ef-428c-8861-06e72d69f223
      serial: e4686d2c-6e8d-4335-b8fd-81bee22f4815
      ${1:-}
    features: { acpi: { enabled: true } }
    machine: { type: q35 }
    cpu: { cores: 2, sockets: 1, threads: 1, model: Skylake-Client-v3 }
    memory: { guest: 512Mi }
    resources: { requests: { memory: 512Mi } }
    devices:
      autoattachPodInterface: false
      disableHotplug: true
      inputs: [ { name: tablet, type: tablet, bus: usb } ]
      disks:
      - { name: root, serial: vm-root, bootOrder: 1, errorPolicy: enospace,
          io: threads, disk: { bus: virtio } }
  networks: []
  volumes: [ { name: root, emptyDisk: { capacity: 64Mi } } ]
status: { runtimeUser: 107 }
YAML
}

# start <name> <image> [<vmi>]: virt-launcher as in a VM pod (non-root, no
# capabilities but NET_BIND_SERVICE, no new privileges, Kubernetes' default of
# no seccomp profile: podman's blocks the userfaultfd of post-copy).
start() {
  local name=$1 image=$2 vmi=${3:-} dir=$RUN/$1
  podman rm -f -t 0 "$PREFIX-$name" >/dev/null 2>&1 || true
  podman unshare rm -rf "$dir"
  mkdir -p "$dir"/{private,public,ephemeral,libvirt}
  chmod 0777 "$dir"/*
  podman run -d --name "$PREFIX-$name" --network none --user 107:107 \
    --cap-drop all --cap-add net_bind_service \
    --security-opt no-new-privileges --security-opt seccomp=unconfined \
    --device /dev/kvm --device /dev/net/tun \
    -v "$RUN/cgroup:/sys/fs/cgroup:ro" -v "$GUEST:/guest:ro" \
    -v "$RUN:/test" \
    -v "$dir/private:$PRIVATE" -v "$dir/public:/var/run/kubevirt" \
    -v "$dir/ephemeral:/var/run/kubevirt-ephemeral-disks" \
    -v "$dir/libvirt:/var/run/libvirt" \
    -e XDG_CACHE_HOME=$PRIVATE -e XDG_CONFIG_HOME=$PRIVATE \
    -e XDG_RUNTIME_DIR=/var/run -e POD_NAME="$name" \
    ${vmi:+-e STANDALONE_VMI="$vmi"} \
    --entrypoint /usr/bin/virt-launcher-monitor "$image" \
    --qemu-timeout 300s --name vm --uid $UID_ --namespace test \
    --kubevirt-share-dir /var/run/kubevirt \
    --ephemeral-disk-dir /var/run/kubevirt-ephemeral-disks \
    --container-disk-dir /var/run/kubevirt/container-disks \
    --grace-period-seconds 15 --hook-sidecars 0 \
    --ovmf-path /usr/share/edk2/ovmf --disk-memory-limit 2097152000 \
    --hypervisor kvm --run-as-nonroot >/dev/null
}

in_pod() { podman exec "$PREFIX-$1" "${@:2}"; }
virsh_() { in_pod "$1" virsh -q -c "qemu+unix:///session?socket=/var/run/libvirt/virtqemud-sock" "${@:2}"; }
wait_for() { # wait_for <seconds> <command...>
  local deadline=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [ $SECONDS -lt $deadline ] || return 1
    sleep 0.5
  done
}
is_running() { [ "$(virsh_ "$1" domstate $DOMAIN 2>/dev/null)" = running ]; }
serial() { podman unshare cat "$RUN/$1/private/$UID_/virt-serial0-log" | tr -d '\r'; }
serial_has() { serial "$1" | grep -q "$2"; }
qemu_command() {
  # shellcheck disable=SC2016
  in_pod "$1" bash -c 'tr "\0" "\n" < /proc/$(pgrep -f ^/usr/libexec/qemu-kvm)/cmdline'
}

monitor_capability() {
  # shellcheck disable=SC2016
  podman unshare bash -c '
    root=$(podman image mount "$1") && getcap "$root/usr/bin/virt-launcher-monitor"
    podman image unmount "$1" >/dev/null' - "$1"
}

programs() { # what other containers run from the image
  podman run --rm --network none --user 107 --cap-drop all \
    --security-opt no-new-privileges --entrypoint /bin/sh "$1" -c '
    set -e
    mkdir -p /tmp/init /tmp/disks
    /usr/bin/cp --preserve=all /usr/bin/container-disk /tmp/init/
    [ -f /tmp/init/container-disk ] && [ ! -L /tmp/init/container-disk ]
    /tmp/init/container-disk --no-op
    /usr/bin/container-disk --copy-path /tmp/disks/hp & sleep 1
    [ -S /tmp/disks/hp.sock ]; kill $!
    for program in virt-freezer virt-probe virt-tail; do
      /usr/bin/$program --help 2>&1 | grep -q Usage
    done
    echo test > /tmp/disks/file
    xorrisofs -quiet -o /tmp/iso -volid cidata -joliet -rock /tmp/disks/file
    qemu-img info --output json /tmp/iso | grep -q raw
    bash -c "ulimit -t 10 && ulimit -v 2048000 && /usr/bin/qemu-img info /tmp/iso" >/dev/null
    tar -C /tmp -cf /tmp/file.tar disks/file
    /usr/bin/sync /tmp/iso; /bin/bash -c "exit 0"; ls /var/run/ >/dev/null'
}

# The init container of virt-handler: privileged root. Rootless podman may not
# chmod /dev/kvm, so that line is skipped.
labeller() {
  mkdir -p "$2"
  # shellcheck disable=SC2016
  podman run --rm --network none --user 0 --privileged \
    -e PREFERRED_VIRTTYPE=kvm -e HYPERVISOR_DEVICE=kvm \
    -v "$2:/var/lib/kubevirt-node-labeller" \
    --entrypoint /bin/sh "$1" -c \
    'sed "s/^ *chmod/: &/" "$(command -v node-labeller.sh)" | /bin/bash' \
    >"$2.log" 2>&1 &&
    grep -q "<cpu>" "$2/virsh_domcapabilities.xml" &&
    grep -q "<feature" "$2/supported_features.xml" &&
    grep -q "<host>" "$2/capabilities.xml"
}

# guest <name> <domain XML>: starts the Linux guest in a running virt-launcher.
guest() {
  local name=$1 xml=$2
  prepare_guest "$name"
  cp "$xml" "$RUN/shared/domain.xml"
  virsh_ "$name" create /test/shared/domain.xml >/dev/null
}
prepare_guest() { # what virt-handler does for a pod: the disk and the tap
  in_pod "$1" mkdir -p /var/run/libvirt/empty-disks "$PRIVATE/$UID_"
  in_pod "$1" qemu-img create -q -f qcow2 /var/run/libvirt/empty-disks/root.qcow2 64M
  podman unshare nsenter --net="/proc/$(podman inspect -f '{{.State.Pid}}' "$PREFIX-$1")/ns/net" \
    ip tuntap add dev tap0 mode tap user 107 vnet_hdr
}

# The standalone VMI plus what standalone mode cannot set up: a NIC like the
# VMs in k8s/vms, and the test guest's kernel.
guest_xml() {
  sed -e "s|</os>|<kernel>/guest/kernel</kernel><initrd>/guest/initrd</initrd><cmdline>console=ttyS0 quiet panic=-1</cmdline></os>|" \
    -e "s|</devices>|<interface type='ethernet'><mac address='aa:00:00:00:00:01'/><target dev='tap0' managed='no'/><model type='virtio-non-transitional'/><mtu size='1500'/><boot order='2'/><alias name='ua-lan'/><acpi index='1'/></interface></devices>|"
}

migrate() { # migrate <label> <source image> <target image> [<virsh option>...]
  local hook=$OUT/$1.hook pid
  start source "$2"
  start target "$3"
  wait_for 60 virsh_ source list && wait_for 60 virsh_ target list || return 1
  guest source "$OUT/a/guest.xml" || return 1
  prepare_guest target
  wait_for 60 serial_has source "^tick" || return 1
  timeout 90 python3 -I "$HOOK_SERVER" "$RUN/target/public/migration-hook-socket" >"$hook" 2>&1 &
  pid=$!
  sleep 1
  podman unshare rm -f "$RUN/shared/migrate.sock"
  virsh_ source migrate --live --p2p --persistent --unsafe --parallel \
    --parallel-connections 8 --bandwidth 200 "${@:4}" $DOMAIN \
    "qemu+unix:///session?socket=/test/target/libvirt/virtqemud-sock" \
    --migrateuri unix:///test/shared/migrate.sock || return 1
  wait $pid
  grep -q called "$hook" || { echo "        the libvirt hook was not called"; return 1; }
  is_running target || return 1
  sleep 2
  serial target > "$OUT/$1.serial"
  # The guest's own clock stops while it is paused, its tick count must not
  # restart or skip.
  sed -n 's/^tick \([0-9]*\) .*/\1/p' "$OUT/$1.serial" | sed '1d;$d' |
    awk 'NR > 1 && $1 != last + 1 { bad = 1 } { last = $1 } END { exit bad || NR < 10 }' || {
      echo "        the guest did not keep running"; return 1; }
  virsh_ target dumpxml $DOMAIN > "$OUT/$1.xml"
}

test_image() { # test_image <image> <output directory>
  local image=$1 dir=$2
  mkdir -p "$dir"
  echo "== $image"
  check "virt-launcher-monitor has cap_net_bind_service=ep" \
    grep -q "cap_net_bind_service=ep" <(monitor_capability "$image")
  check "programs run in other containers" programs "$image"
  check "node labeller" labeller "$image" "$dir/labeller"

  start vmi "$image" "$(vmi)"
  check "virt-launcher boots a VMI" wait_for 60 is_running vmi
  # shellcheck disable=SC2016
  check "virtqemud has CAP_NET_BIND_SERVICE" in_pod vmi bash -c \
    'grep -q "^CapEff:.*0400$" /proc/$(pgrep -x virtqemud)/status'
  virsh_ vmi dumpxml $DOMAIN > "$dir/vmi.xml"
  virsh_ vmi dumpxml --inactive $DOMAIN | guest_xml > "$dir/guest.xml"
  qemu_command vmi > "$dir/vmi.cmdline"
  podman stop -t 30 "$PREFIX-vmi" >/dev/null
  check "SIGTERM shuts it down" \
    [ "$(podman inspect -f '{{.State.ExitCode}}' "$PREFIX-vmi")" = 0 ]

  start efi "$image" "$(vmi 'bootloader: { efi: { secureBoot: false } }')"
  check "EFI firmware runs" wait_for 60 serial_has efi BdsDxe
  podman rm -f -t 0 "$PREFIX-efi" >/dev/null

  start guest "$image"
  wait_for 60 virsh_ guest list
  check "guest with a NIC starts" guest guest "$dir/guest.xml"
  check "guest boots" wait_for 60 serial_has guest "^tick"
  serial guest | sed -n '/^=== guest/,/^=== end/p' > "$dir/guest.hardware"
  qemu_command guest > "$dir/guest.cmdline"
  podman rm -f -t 0 "$PREFIX-guest" >/dev/null
}

echo "results in $OUT"
test_image "$A" "$OUT/a"
if [ -n "$B" ]; then
  test_image "$B" "$OUT/b"
  echo "== differences: - $A, + $B"
  for file in labeller/{virsh_domcapabilities,supported_features,capabilities}.xml \
    {vmi,guest}.cmdline vmi.xml guest.hardware; do
    diff -u --label "$file" --label "$file" "$OUT/a/$file" "$OUT/b/$file" || true
  done
fi

migrations() { # migrations <label> [<virsh option>...]
  local label=$1
  shift
  check "$label: $A to itself" migrate "$label-a-to-a" "$A" "$A" "$@"
  if [ -n "$B" ]; then
    check "$label: $A to $B" migrate "$label-a-to-b" "$A" "$B" "$@"
    check "$label: $B to $A" migrate "$label-b-to-a" "$B" "$A" "$@"
    check "$label: $B to itself" migrate "$label-b-to-b" "$B" "$B" "$@"
  fi
}

echo "== live migration"
migrations pre-copy
# As the nodes do for KubeVirt's allowPostCopy.
if [ "$(cat /proc/sys/vm/unprivileged_userfaultfd)" = 1 ]; then
  migrations post-copy --postcopy --postcopy-after-precopy
else
  echo "skipped post-copy: needs vm.unprivileged_userfaultfd=1"
fi

if [ $failures -gt 0 ]; then
  echo "$failures checks failed" >&2
  exit 1
fi
