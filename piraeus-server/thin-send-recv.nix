# Streams LVM thin volumes and snapshots; LINSTOR uses it to copy snapshots
# between nodes. Finds the LVM and thin-provisioning tools in PATH.
{ lib, stdenv, fetchgit, flex }:

stdenv.mkDerivation rec {
  pname = "thin-send-recv";
  version = "1.1.4";

  src = fetchgit {
    url = "https://github.com/LINBIT/thin-send-recv.git";
    rev = "v${version}";
    hash = "sha256-ADlPK1+/14d/nI3xNPq2RkUzpIYmwzZhG0C21/9s444=";
  };

  nativeBuildInputs = [ flex ];
  # The Makefile's default has a typo (-o2).
  env.CFLAGS = "-O2 -Wall";

  installPhase = ''
    runHook preInstall
    install -D thin_send_recv $out/bin/thin_send_recv
    ln -s thin_send_recv $out/bin/thin_send
    ln -s thin_send_recv $out/bin/thin_recv
    runHook postInstall
  '';

  meta = {
    description = "Send and receive LVM thin volumes and snapshots";
    homepage = "https://github.com/LINBIT/thin-send-recv";
    license = lib.licenses.gpl2Plus;
    platforms = lib.platforms.linux;
  };
}
