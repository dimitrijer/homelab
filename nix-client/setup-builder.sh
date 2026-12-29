#!/usr/bin/env bash
#
# Make this machine (Arch, multi-user Nix, sshd) a remote Nix builder for the
# workstations set up with `setup.sh builders`. Safe to run again.
#
# Usage: sudo ./setup-builder.sh
#
# Clients log in as `nixbuild`, which can only talk to the Nix daemon. It is a
# trusted user (needed to receive unsigned build inputs), i.e. as good as root
# on this machine for whoever holds a client key.

set -euo pipefail

# root's /root/.ssh/nixbuild.pub on each client.
client_keys=(
  "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAN+vX8041z3Hy7GtfXJqJ8FpJTuUKi4Tcuzyym/7j88 nixbuild@skiff"
)
home=/var/lib/nixbuild

[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 1; }

getent passwd nixbuild >/dev/null ||
  useradd --system --user-group --create-home --home-dir "$home" --shell /bin/sh nixbuild

# Root-owned: the build user cannot change its own keys.
install -d -m 755 "$home/.ssh"
for key in "${client_keys[@]}"; do
  echo "restrict,command=\"$(command -v nix-daemon) --stdio\" $key"
done >"$home/.ssh/authorized_keys"
chmod 644 "$home/.ssh/authorized_keys"

cat >/etc/nix/nix-builder.conf <<'CONF'
# Installed by nix-client/setup-builder.sh in the homelab repo.
extra-trusted-users = nixbuild
CONF
grep -qxF '!include nix-builder.conf' /etc/nix/nix.conf ||
  printf '\n!include nix-builder.conf\n' >>/etc/nix/nix.conf

# Does not interrupt running builds (the unit has KillMode=process).
systemctl restart nix-daemon.service
echo "Builder ready."
