# virtctl, KubeVirt's CLI (vnc, console, migrate, start/stop, ...), at the
# version of the deployed KubeVirt release (k8s/versions.nix). nixpkgs'
# `kubevirt` lags behind it; upstream's release binary is a static Go
# binary, so nothing is built locally. Bump `hash` with the KubeVirt version.
{ lib, stdenvNoCC, fetchurl }:

let
  version = lib.removePrefix "v" (import ../k8s/versions.nix).kubevirt;
in
stdenvNoCC.mkDerivation {
  pname = "virtctl";
  inherit version;

  src = fetchurl {
    url = "https://github.com/kubevirt/kubevirt/releases/download/v${version}/virtctl-v${version}-linux-amd64";
    hash = "sha256-pGo0SRfnExxb3rzBhoBLFhJ7m2YGUl45vqz7ueMm5zc=";
  };

  dontUnpack = true;

  installPhase = ''
    install -Dm755 $src $out/bin/virtctl
  '';

  meta = {
    description = "KubeVirt command line client";
    homepage = "https://kubevirt.io";
    license = lib.licenses.asl20;
    platforms = [ "x86_64-linux" ];
    mainProgram = "virtctl";
  };
}
