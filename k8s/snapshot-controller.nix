# CSI volume snapshot CRDs and the snapshot controller (kube-system).
# k3s does not ship them; Piraeus' CSI snapshotter sidecar and KubeVirt VM
# snapshots both need them. The upstream kustomizations are plain resource
# lists, so the files are just concatenated.
{ fetchurl, runCommand }:

let
  version = "v8.7.1";
  base = "https://raw.githubusercontent.com/kubernetes-csi/external-snapshotter/${version}";

  files = [
    { path = "client/config/crd/snapshot.storage.k8s.io_volumesnapshotclasses.yaml"; hash = "sha256-deZWWqwsDylJ7RPqiEu6o4jLe+V2tVi3Cc8RaOARgo0="; }
    { path = "client/config/crd/snapshot.storage.k8s.io_volumesnapshotcontents.yaml"; hash = "sha256-iVo8HnO2Dwag3rVm3RI9Ab3xsu/F1f9SMf+LvPQtr8c="; }
    { path = "client/config/crd/snapshot.storage.k8s.io_volumesnapshots.yaml"; hash = "sha256-sDIRbph/sdfZPOx9lCgzreudlcm9x+AMELKAwv5KbDM="; }
    { path = "client/config/crd/groupsnapshot.storage.k8s.io_volumegroupsnapshotclasses.yaml"; hash = "sha256-CsGyTGKOc/vjNSwhx5KXB0UyUqZAchhHJ6gtLzxC/FE="; }
    { path = "client/config/crd/groupsnapshot.storage.k8s.io_volumegroupsnapshotcontents.yaml"; hash = "sha256-3BSLl5jkqggKs+LcBoHgKe91yjGt/fls8KFOwwnqnHk="; }
    { path = "client/config/crd/groupsnapshot.storage.k8s.io_volumegroupsnapshots.yaml"; hash = "sha256-Wausy+noWmEYSEidpT2FXbSrYGiUsMTKsQmldLSpWxA="; }
    { path = "deploy/kubernetes/snapshot-controller/rbac-snapshot-controller.yaml"; hash = "sha256-mcSsSAtslWO+DYVZninMe2iyWoLSULDniXJnJ1UejTg="; }
    { path = "deploy/kubernetes/snapshot-controller/setup-snapshot-controller.yaml"; hash = "sha256-VLk0KnQzw3e4Omcbq/QWZgB4pxbsLmP2WKd6pineVYE="; }
  ];

  fetched = map (f: fetchurl { url = "${base}/${f.path}"; inherit (f) hash; }) files;
in
{
  snapshot-controller.source = runCommand "snapshot-controller-${version}.yaml" { } ''
    for f in ${toString fetched}; do
      echo "---"
      cat "$f"
      echo
    done > $out
  '';
}
