{ config, pkgs, ... }:

let
  mkLayout = (import ../layouts).mkLayout;
  port = 8080;
in
{
  imports = [
    ../modules/common-vm.nix
    ../modules/acme-nginx-reverse-proxy.nix
    ../modules/provisioning/disks.nix
  ];

  provisioning.disks.enable = true;

  disko.devices = mkLayout { };

  # Metadata in a local PostgreSQL: with SQLite, concurrent lookups from the
  # builders exhaust attic's connection pool (30s waits, then HTTP 500).
  # Peer authentication over the Unix socket, as the (dynamic) atticd user.
  services.postgresql = {
    enable = true;
    ensureDatabases = [ "atticd" ];
    ensureUsers = [{ name = "atticd"; ensureDBOwnership = true; }];
    # attic commits every statement on its own, and on DRBD each commit's
    # fsync waits for the peer's disk too. Without the synchronous flush a crash can lose the last fraction of a second of
    # commits (never corrupts), which for a cache only means re-uploading.
    settings.synchronous_commit = "off";
  };

  # Attic binary cache. Chunk storage lives under /var/lib/atticd (the
  # module's default), i.e. on the var LV.
  services.atticd = {
    enable = true;
    # ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64=...
    environmentFile = config.age.secrets.atticd-env.path;
    settings = {
      listen = "127.0.0.1:${toString port}";
      # The module orders atticd after postgresql.target for this URL. The
      # user must be explicit: inside the sandbox the client cannot look up
      # its own name and would connect as "anonymous". It goes in the query
      # string because `atticd@/` (user with empty host) is not a valid URL.
      database.url = "postgresql:///atticd?host=/run/postgresql&user=atticd";
      api-endpoint = "https://nix-cache.homelab.tel/";
      # No chunking (new uploads only; chunked NARs stay readable). The
      # module's default splits every NAR into ~64 KiB chunks, each costing
      # several database commits: a 3 GB compiler became 44725 chunks, and
      # pushes starved lookups of DB connections (HTTP 500). Chunking only
      # buys deduplication, which this cache does not need. The other sizes
      # are required by the config format but unused.
      chunking = {
        nar-size-threshold = 0;
        min-size = 16384;
        avg-size = 65536;
        max-size = 262144;
      };
      garbage-collection = {
        interval = "12 hours";
        # Drop paths nobody has pulled for this long.
        default-retention-period = "3 months";
      };
    };
  };

  age.secrets.atticd-env.file = ../secrets/atticd-env.age;

  systemd.services.atticd = {
    after = [ "agenix-install-secrets.service" ];
    requires = [ "agenix-install-secrets.service" ];
  };

  # `attic` CLI for cache administration (`atticd-atticadm` mints tokens).
  environment.systemPackages = [ pkgs.attic-client ];

  services.acme-nginx-reverse-proxy = {
    enable = true;
    domain = "nix-cache.homelab.tel";
    redirectDomains = [ "nix-cache" ];
    upstreamPort = port;
    # NAR uploads are unbounded in size and can take a while.
    extraConfig = ''
      client_max_body_size 0;
      proxy_request_buffering off;
      proxy_read_timeout 600s;
      proxy_send_timeout 600s;
    '';
  };
}
