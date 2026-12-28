# LINSTOR controller and satellite (Java). The jars and start scripts are
# LINBIT's release packages, the ones upstream's piraeus-server image installs;
# they are architecture independent and bring no Debian binaries along.
{ lib, stdenvNoCC, fetchurl, dpkg, makeWrapper, jre
, coreutils, findutils, gnused }:

let
  # Debian revision of the packages.
  revision = "1";
  hashes = {
    common = "sha256-y9oUrJwQ7xfIdX4/P197Tr3wKBWECtHQXmi048RfF8k=";
    controller = "sha256-ryoVD/hYaph3g3sMIhJCLba5DQAbxY2HGOrAoIv3B9A=";
    satellite = "sha256-YLBF/Z6VIdy0nazfUtiRmF7X6kjiYklQFOmLFhfxD+E=";
  };
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "linstor-server";
  version = "1.36.0";

  srcs = lib.mapAttrsToList (component: hash: fetchurl {
    url = "https://packages.linbit.com/public/dists/trixie/misc/pool/linstor-${component}_${finalAttrs.version}-${revision}_all.deb";
    inherit hash;
  }) hashes;

  nativeBuildInputs = [ dpkg makeWrapper ];

  unpackPhase = ''
    runHook preUnpack
    for src in $srcs; do dpkg-deb -x "$src" .; done
    runHook postUnpack
  '';

  # Log to files as well as to stdout, like upstream's image: SOS reports only
  # collect the files.
  postPatch = ''
    substituteInPlace usr/share/linstor-server/lib/conf/logback.xml \
      --replace-fail '<!-- <appender-ref ref="FILE" /> -->' '<appender-ref ref="FILE" />'
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out/share
    cp -r usr/share/linstor-server $out/share/
    patchShebangs $out/share/linstor-server/bin
    for prog in Controller Satellite linstor-config linstor-database; do
      wrapProgram $out/share/linstor-server/bin/$prog \
        --set JAVA_HOME ${jre} \
        --suffix PATH : ${lib.makeBinPath [ coreutils findutils gnused ]}
    done
    runHook postInstall
  '';

  meta = {
    description = "Replicated block storage management (controller and satellite)";
    homepage = "https://github.com/LINBIT/linstor-server";
    license = lib.licenses.gpl3Plus;
    sourceProvenance = [ lib.sourceTypes.binaryBytecode ];
    platforms = lib.platforms.linux;
  };
})
