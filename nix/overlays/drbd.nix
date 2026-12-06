# DRBD 9.x kernel module and matching drbd-utils.
self: super:
let
  kernelRev = "a08b0973a66c4dd567dca2eac0e1bacbf1dfcbbe";
  utilsRev = "1492091039bc59bc6d9782f3019c574e1a04d8e1";
in
{
  # Kernel module, built for whatever kernel package set the image uses:
  #   boot.extraModulePackages = [ (pkgs.drbd-kernel-module config.boot.kernelPackages) ];
  drbd-kernel-module = kernelPackages: kernelPackages.drbd.overrideAttrs (oldAttrs: {
    version = "9.3.5-unstable-2026-12-04";
    src = super.fetchgit {
      url = "https://github.com/LINBIT/drbd.git";
      rev = kernelRev;
      hash = "sha256-ER/soIYokZR2JnkZf2B+KLkYS9WJ0ggiUxpbipyE82U=";
      # drbd/drbd-headers (shared netlink/compat headers) is a submodule.
      fetchSubmodules = true;
    };
    patches = (oldAttrs.patches or [ ]) ++ [
      # In drbd8 compat mode, forget the address-derived node id when
      # the last connection is removed, so that pairing with a new
      # peer (gnt-instance replace-disks) can re-arbitrate node ids.
      ./drbd-9.3.3-compat84-forget-node-id.patch
      # With allow-two-primaries, a diskless Primary drops UUIDs that moved
      # past its exposed generation (another diskless Primary minted them
      # during a live migration) and later refuses a current peer's
      # promotion ("Refusing promotion, peer's data is older than ...").
      # Not upstream yet; see the patch for the analysis and a repro.
      ./drbd-9.3.5-diskless-primary-accept-newer-peer-uuids.patch
    ];
    preConfigure = ''
      ${oldAttrs.preConfigure or ""}
      echo -e 'GIT-hash: ${kernelRev}' > ./drbd/.drbd_git_revision
    '';
    # Ganeti drives DRBD with 8.4 command lines (DRBD9CmdGenerator), which
    # drbdsetup hands to drbdsetup-84; that needs the kernel to serve the
    # 8.4 ("drbd" v1) netlink family. Since 9.3.5 CONFIG_DRBD_COMPAT_84 only
    # covers 8.4 metadata and /proc/drbd; the netlink family is the separate
    # CONFIG_DRBD_NL_DRBD1 (implies COMPAT_84, needs kernel >= 6.13). Without
    # it Ganeti fails with "this is drbd-8.4 command line syntax, but the
    # DRBD kernel module does not serve the drbd-8.4 netlink family".
    # DRBD 9 tooling (drbd-utils >= 9.36, incl. the LINSTOR satellite's)
    # then talks to the module over the "drbd2" family instead.
    makeFlags = oldAttrs.makeFlags ++ [
      "CONFIG_DRBD_COMPAT_84=y"
      "CONFIG_DRBD_NL_DRBD1=y"
    ];
    # nixpkgs marks drbd broken on kernel 6.18.x, but LINBIT supports that
    # kernel (the compat system targets the newest upstream kernel), so clear
    # the flag.
    meta = (oldAttrs.meta or { }) // { broken = false; };
  });

  # Userland (drbdadm, drbdsetup, drbdmeta).
  drbd-utils-9 = super.drbd.overrideAttrs (oldAttrs: {
    version = "9.36.0";
    src = super.fetchgit {
      url = "https://github.com/LINBIT/drbd-utils.git";
      rev = utilsRev;
      hash = "sha256-9H2nSbjkPxHbqF2TcxNpyIF99PExKXgs0sLIYTZEjvE=";
      fetchSubmodules = true;
    };
    nativeBuildInputs = oldAttrs.nativeBuildInputs ++ (with super; [ autoconf automake git ]);
    preConfigure = ''
      ${oldAttrs.preConfigure or ""}
      ./autogen.sh
      echo -e '#define GITHASH "${utilsRev}"\n#define GITDIFF "0"' > ./user/shared/drbd_buildtag.h
    '';
  });
}
