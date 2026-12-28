# mig.sh <label> <srcname> <srcimg> <dstname> <dstimg> <hookserver yes|no> [extra dst opts]
. /tmp/opencode/vl-study/run.sh; cd $B; NM="-v /nix/store:/nix/store:ro"; nm(){ case $1 in *skel*) echo $NM;; esac; }
l=$1 s=$2 si=$3 d=$4 di=$5 hk=$6; shift 6
VMI="$(cat vmi.yaml)" run $s $si $(nm $si); VMI= run $d $di $(nm $di) "$@"; sleep 14
podman exec vlstudy-$s sh -c "mkdir -p /allrun/$d/lv/empty-disks; cp -r /var/run/libvirt/empty-disks/. /allrun/$d/lv/empty-disks/"
[ $hk = yes ] && { timeout 120 python3 -I hooksrv.py run/$d/pub/migration-hook-socket > $l.hook 2>&1 & } || : > $l.hook
sleep 1; podman exec vlstudy-$s rm -f /shared/mig.sock
echo "### $l"; podman exec vlstudy-$s virsh migrate --live --p2p --persistent --unsafe --parallel --parallel-connections 8 --bandwidth 200 $PC vlstudy_t1 "qemu+unix:///session?socket=/allrun/$d/lv/virtqemud-sock" --migrateuri unix:///shared/mig.sock 2>&1 | tail -3
sleep 2; echo "src: $(podman exec vlstudy-$s virsh domstate vlstudy_t1 2>&1|head -1)  dst: $(podman exec vlstudy-$d virsh domstate vlstudy_t1 2>&1|head -1)  $(cat $l.hook)"
podman logs vlstudy-$d 2>&1 | grep -iE 'hook|unsupported|load of migration' | cut -c1-260 | tail -4
