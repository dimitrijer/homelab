{ config, ... }:

let
  mkLayout = (import ../layouts).mkLayout;
  dataDir = "/var/lib/paperless";
in
{
  imports = [
    ../modules/common-vm.nix
    ../modules/acme-nginx-reverse-proxy.nix
    ../modules/provisioning/disks.nix
  ];

  provisioning.disks = {
    enable = true;
    ensureDirs = [{
      path = dataDir;
      owner = "paperless";
      group = "paperless";
    }];
  };

  disko.devices = mkLayout { };

  services.paperless = {
    inherit dataDir;
    enable = true;
    port = 8080;
    consumptionDirIsPublic = true;
    passwordFile = config.age.secrets.paperless-admin-password.path;
    settings = {
      PAPERLESS_URL = "https://paperless.homelab.tel";
      # Serbian, Latin script ("srp" is Cyrillic).
      PAPERLESS_OCR_LANGUAGE = "srp_latn";
      # Bulk imports: process the whole tree dropped into the consume
      # directory and turn each folder in the path into a tag.
      PAPERLESS_CONSUMER_RECURSIVE = true;
      PAPERLESS_CONSUMER_SUBDIRS_AS_TAGS = true;
      PAPERLESS_CONSUMER_IGNORE_PATTERN = [ ".DS_Store" "desktop.ini" ];
    };
    # Setting PAPERLESS_OCR_LANGUAGE would otherwise shrink the Tesseract
    # build to just that language, which is not binary-cached and gets
    # built locally (tesseract, ocrmypdf and paperless-ngx all depend on
    # it). Keep the full language pack -- it already contains srp and
    # srp_latn -- and pick the runtime language via the setting above.
    tesseractLanguages = null;
  };

  age.secrets.paperless-admin-password =
    {
      file = ../secrets/paperless-admin-password.age;
      owner = config.services.paperless.user;
    };

  systemd.services.paperless-scheduler = {
    after = [ "agenix-install-secrets.service" ];
    requires = [ "agenix-install-secrets.service" ];
  };

  services.acme-nginx-reverse-proxy = {
    enable = true;
    domain = "paperless.homelab.tel";
    redirectDomains = [ "paperless" "paperless-ng" ];
    upstreamPort = config.services.paperless.port;
  };
}
