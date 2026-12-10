# Tools to operate the k3s cluster from a workstation:
#
#   nix-shell        # kubectl, virtctl, linstor
#   kubectl -n vms get vm
#   virtctl -n vms vnc navidrome
#   linstor sp l
#
# Uses ~/.kube/config unless KUBECONFIG is set (setup: CLAUDE.md, "k3s",
# remote access). Pinned nixpkgs from nix/, like the images.
{ pkgs ? import ./nix { } }:

let
  inherit (import ./k8s/versions.nix) kubevirt;

  # virtctl matching the cluster's KubeVirt (nixpkgs' `kubevirt` package
  # lags behind): KubeVirt's static release binary. Update the hash together
  # with k8s/versions.nix.
  virtctl = pkgs.runCommand "virtctl-${kubevirt}" { } ''
    install -Dm755 ${pkgs.fetchurl {
      url = "https://github.com/kubevirt/kubevirt/releases/download/${kubevirt}/virtctl-${kubevirt}-linux-amd64";
      hash = "sha256-9pFCf0F9UrQr35XAcExjyUp8X6Cbzl2078xTsSCZ5mw=";
      executable = true;
    }} $out/bin/virtctl
  '';

  # The LINSTOR API (linstor-controller:3370) is only reachable inside the
  # cluster: run the controller pod's own client, which always matches the
  # controller's version.
  linstor = pkgs.writeShellScriptBin "linstor" ''
    tty=()
    if [ -t 0 ] && [ -t 1 ]; then tty=(-it); else tty=(-i); fi
    exec ${pkgs.kubectl}/bin/kubectl -n piraeus-datastore exec "''${tty[@]}" \
      deploy/linstor-controller -- linstor "$@"
  '';
in
pkgs.mkShell {
  packages = [ pkgs.kubectl virtctl linstor ];

  shellHook = ''
    export KUBECONFIG="''${KUBECONFIG:-$HOME/.kube/config}"
    if [ ! -r "$KUBECONFIG" ]; then
      echo "No kubeconfig at $KUBECONFIG; see CLAUDE.md (k3s, remote access)." >&2
    fi
  '';
}
