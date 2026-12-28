# The `linstor` command line client and its Python API library.
{ lib, python3Packages, fetchgit }:

let
  # Client and library are released together.
  version = "1.30.2";

  python-linstor = python3Packages.buildPythonPackage {
    pname = "python-linstor";
    inherit version;
    pyproject = true;

    src = fetchgit {
      url = "https://github.com/LINBIT/linstor-api-py.git";
      rev = "v${version}";
      hash = "sha256-JQ+Q2N9l4QRunm4FoBtiM3v0sn4HNeC/aTbf3k15SLM=";
      # linstor-common: the constants shared with the server, from which the
      # build generates Python modules.
      fetchSubmodules = true;
    };

    postPatch = "patchShebangs linstor-common";
    build-system = [ python3Packages.setuptools ];
    pythonImportsCheck = [ "linstor" "linstor.sharedconsts" ];
  };
in
python3Packages.buildPythonApplication {
  pname = "linstor-client";
  inherit version;
  pyproject = true;

  src = fetchgit {
    url = "https://github.com/LINBIT/linstor-client.git";
    rev = "v${version}";
    hash = "sha256-Kx7MOAkFtb1cE4Tj59M7C71/6b/O6FJrSvVaUPXhps0=";
  };

  # setup.py and pyproject.toml both install bin/linstor; keep the latter's.
  postPatch = ''
    substituteInPlace setup.py --replace-fail 'scripts=["scripts/linstor"],' ""
  '';

  build-system = [ python3Packages.setuptools ];
  dependencies = [ python-linstor python3Packages.argcomplete ];
  pythonImportsCheck = [ "linstor_client_main" ];

  passthru = { inherit python-linstor; };

  meta = {
    description = "Command line client for LINSTOR";
    homepage = "https://github.com/LINBIT/linstor-client";
    license = lib.licenses.gpl3Only;
    mainProgram = "linstor";
  };
}
