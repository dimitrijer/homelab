{ config, lib, pkgs, ... }:

let
  mkLayout = (import ../layouts).mkLayout;
  kumaPort = config.services.uptime-kuma.settings.PORT;

  # One AutoKuma static file per monitor/group/notification.
  staticMonitors = pkgs.linkFarm "autokuma-static-monitors"
    (lib.mapAttrsToList
      (id: entity: {
        name = "${id}.json";
        path = pkgs.writeText "${id}.json" (builtins.toJSON entity);
      })
      (import ./uptime-kuma/monitors.nix));
in
{
  imports = [
    ../modules/common-vm.nix
    ../modules/acme-nginx-reverse-proxy.nix
    ../modules/provisioning/disks.nix
  ];

  provisioning.disks.enable = true;

  disko.devices = mkLayout { };

  services.uptime-kuma = {
    enable = true;
    settings = {
      HOST = "127.0.0.1";
      PORT = "3001";
    };
  };

  age.secrets.autokuma-env = {
    file = ../secrets/autokuma-env.age;
    mode = "0400";
  };

  # Monitors are edited in uptime-kuma/monitors.nix only: AutoKuma
  # overwrites UI changes to the monitors it manages (tag "AutoKuma").
  systemd.services.autokuma = {
    description = "AutoKuma (Uptime Kuma monitors from Nix)";
    wantedBy = [ "multi-user.target" ];
    after = [ "uptime-kuma.service" "agenix-install-secrets.service" ];
    requires = [ "uptime-kuma.service" "agenix-install-secrets.service" ];
    environment = {
      AUTOKUMA__KUMA__URL = "http://127.0.0.1:${kumaPort}";
      AUTOKUMA__DOCKER__ENABLED = "false";
      AUTOKUMA__STATIC_MONITORS = "${staticMonitors}";
      AUTOKUMA__FILES__FOLLOW_SYMLINKS = "true";
      AUTOKUMA__DATA_PATH = "/var/lib/autokuma";
      AUTOKUMA__ON_DELETE = "delete";
    };
    restartTriggers = [ staticMonitors ];
    serviceConfig = {
      ExecStart = "${pkgs.autokuma}/bin/autokuma";
      EnvironmentFile = config.age.secrets.autokuma-env.path;
      DynamicUser = true;
      StateDirectory = "autokuma";
      Restart = "on-failure";
      RestartSec = 30;
    };
  };

  services.acme-nginx-reverse-proxy = {
    enable = true;
    domain = "uptime-kuma.homelab.tel";
    redirectDomains = [ "uptime-kuma" "uptime" "status" ];
    upstreamPort = lib.toInt kumaPort;
  };
}
