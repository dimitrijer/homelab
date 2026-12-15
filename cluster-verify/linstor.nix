# The LINSTOR API (linstor-controller:3370) is only reachable inside the
# cluster: run the controller pod's own client, which always matches the
# controller's version.
{ writeShellScriptBin, kubectl }:

writeShellScriptBin "linstor" ''
  tty=()
  if [ -t 0 ] && [ -t 1 ]; then tty=(-it); else tty=(-i); fi
  exec ${kubectl}/bin/kubectl -n piraeus-datastore exec "''${tty[@]}" \
    deploy/linstor-controller -- linstor "$@"
''
