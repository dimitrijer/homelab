#!/usr/bin/env bash
#
# Set up a workstation (Arch, multi-user Nix) as a client of nix-cache and,
# optionally, of the remote builder (mackinaw, see setup-builder.sh). Safe to
# run again.
#
# Usage: sudo ./setup.sh [cache] [builders]
#   Enables the named parts and disables the others; no argument disables both.
#   For a single command: `nix-build --builders ""` builds locally.
#
# Needs, once:
# - the attic client:
#     nix-env -p /nix/var/nix/profiles/attic-client -iA nixpkgs.attic-client
# - a push token: XDG_CONFIG_HOME=/etc/nix/attic attic login homelab \
#     https://nix-cache.homelab.tel <token>   (`atticd-atticadm make-token` on
#     nix-cache)
# - for the builders: /root/.ssh/nixbuild, without a passphrase, its public key
#   in setup-builder.sh

set -euo pipefail
cd "$(dirname "$0")"

cache= builders=
for arg in "$@"; do
  case "$arg" in
    cache) cache=1 ;;
    builders) builders=1 ;;
    *) echo "Usage: $0 [cache] [builders]" >&2; exit 1 ;;
  esac
done

[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 1; }
if [[ -n $cache ]]; then
  [[ -x /nix/var/nix/profiles/attic-client/bin/attic ]] || { echo "attic client missing, see the top of $0" >&2; exit 1; }
  [[ -f /etc/nix/attic/attic/config.toml ]] || { echo "attic is not logged in, see the top of $0" >&2; exit 1; }
fi
if [[ -n $builders ]]; then
  [[ -f /root/.ssh/nixbuild ]] || { echo "/root/.ssh/nixbuild missing, see the top of $0" >&2; exit 1; }
fi

# nix.conf keeps its own settings; ours are optional includes at its end, so
# they win over earlier lines.
conf=/etc/nix/nix.conf
if ! grep -qxF '!include nix-cache.conf' "$conf"; then
  cp -a "$conf" "$conf.before-homelab"
  printf '\n# Managed by nix-client/setup.sh in the homelab repo.\n!include nix-cache.conf\n!include nix-builders.conf\n' >>"$conf"
fi

if [[ -n $cache ]]; then
  install -d -m 700 /var/spool/attic-push
  install -D -m 755 attic-push /usr/local/libexec/attic-push
  install -m 755 attic-push-hook /etc/nix/attic-push-hook
  install -m 644 attic-push.service attic-push.timer /etc/systemd/system/
  systemctl daemon-reload
  systemctl enable --now attic-push.timer
  install -m 644 nix-cache.conf /etc/nix/nix-cache.conf
else
  rm -f /etc/nix/nix-cache.conf
  systemctl disable --now attic-push.timer 2>/dev/null || true
fi

if [[ -n $builders ]]; then
  install -m 644 machines /etc/nix/machines
  install -m 644 nix-builders.conf /etc/nix/nix-builders.conf
else
  rm -f /etc/nix/nix-builders.conf
fi

systemctl restart nix-daemon.service
status() { [[ -n $1 ]] && echo on || echo off; }
echo "cache: $(status "$cache"), builders: $(status "$builders")"
