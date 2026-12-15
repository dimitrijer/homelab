# `gnt-cluster verify` for the k3s cluster: cluster-verify [-q].
{ writeShellApplication, kubectl, jq, coreutils, linstor-kubectl }:

writeShellApplication {
  name = "cluster-verify";
  runtimeInputs = [ kubectl jq coreutils linstor-kubectl ];
  text = builtins.readFile ./cluster-verify.sh;
  # get() assigns via printf -v; jq programs are single-quoted.
  excludeShellChecks = [ "SC2154" "SC2016" ];
}
