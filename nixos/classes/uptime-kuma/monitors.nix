# Uptime Kuma monitors and notifications, synced by AutoKuma: one
# `<id>.json` static file per attribute (the attribute name is the AutoKuma
# id, `parent_name` refers to a group's id). Values are Tera templates;
# secrets come from `get_env` (AUTOKUMA__ENV__* in autokuma-env.age).
let
  # Single quotes: AutoKuma JSON-escapes double quotes before rendering.
  env = name: "{{ get_env(name='AUTOKUMA__ENV__${name}') }}";

  # Down after 3 failed checks (~3 min), then a Telegram message.
  check = {
    active = true;
    interval = 60;
    retry_interval = 60;
    max_retries = 2;
    notification_name_list = [ "telegram" ];
  };

  group = name: { type = "group"; inherit name; };

  http = parent: name: url: extra:
    check // { type = "http"; parent_name = parent; inherit name url; } // extra;

  ping = parent: name: hostname:
    check // { type = "ping"; parent_name = parent; inherit name hostname; };

  port = parent: name: hostname: port:
    check // { type = "port"; parent_name = parent; inherit name hostname port; };

  nodes = [ "aleph" "bet" "gimel" "dalet" ];

  mikrotiks = {
    foundation = { name = "Mikrotik Foundation"; hostname = "mikrotik.beograd"; };
    london = { name = "MikroTik London"; hostname = "mikrotik.london"; };
    london-livingroom = { name = "MikroTik London - Living Room"; hostname = "mikrotik-livingroom.london"; };
    preljina = { name = "MikroTik Preljina"; hostname = "mikrotik.preljina"; };
    preljina-switch = { name = "MikroTik Switch Preljina"; hostname = "mikrotik-switch.preljina"; };
    tivat = { name = "MikroTik Tivat"; hostname = "mikrotik.tivat"; };
    prodanova = { name = "MikroTik Prodanova"; hostname = "mikrotik.prodanova"; };
    homelab = { name = "MikroTik Homelab"; hostname = "mikrotik.homelab.tel"; };
  };
in
{
  telegram = {
    type = "notification";
    name = "Telegram";
    active = true;
    isDefault = true;
    config = {
      type = "telegram";
      telegramBotToken = env "TELEGRAM_BOT_TOKEN";
      telegramChatID = env "TELEGRAM_CHAT_ID";
      telegramSendSilently = false;
      telegramProtectContent = false;
      # Kuma stores it; without it AutoKuma sees a diff every sync.
      applyExisting = false;
    };
  };

  vms = group "Homelab VMs";
  navidrome = http "vms" "Navidrome" "https://navidrome.homelab.tel/ping" { };
  jellyfin = http "vms" "Jellyfin" "https://jellyfin.homelab.tel/health" { };
  grafana = http "vms" "Grafana" "https://metrics.homelab.tel/api/health" { };
  audiobookshelf = http "vms" "Audiobookshelf" "https://audiobookshelf.homelab.tel/ping" { };
  paperless = http "vms" "Paperless" "https://paperless.homelab.tel/api/status" { };
  calibre-web = http "vms" "Calibre Web" "https://calibre.homelab.tel" { };
  adguard-home = http "vms" "Adguard Home" "https://adguard-home.homelab.tel/" { };
  immich = http "vms" "Immich" "https://immich.homelab.tel/" { };
  nix-cache = http "vms" "Nix cache" "https://nix-cache.homelab.tel/homelab/nix-cache-info" { };
  mackinaw = ping "vms" "mackinaw" "mackinaw.homelab.tel";
  endurance = ping "vms" "endurance" "endurance.homelab.tel";
  adguard-home-dns = check // {
    type = "dns";
    parent_name = "vms";
    name = "Adguard Home DNS";
    hostname = "boot.homelab.tel";
    dns_resolve_server = "10.1.98.5";
    dns_resolve_type = "A";
    port = 53;
  };

  nodes = group "Homelab Nodes";

  kubernetes = group "Kubernetes";
  # Anonymous requests are refused: a 401 means the API server answers on the VIP.
  k8s-api = http "kubernetes" "API (k8s.homelab.tel)" "https://k8s.homelab.tel:6443/readyz" {
    ignore_tls = true;
    accepted_statuscodes = [ "401" ];
  };
  boot-server = http "kubernetes" "Boot server" "http://boot.homelab.tel/nixos/by-class/ganeti-node/ipxe" { };
  prometheus = http "kubernetes" "Prometheus" "http://metrics.homelab.tel:9090/-/ready" { };
  alertmanager = http "kubernetes" "Alertmanager" "http://metrics.homelab.tel:9093/-/ready" { };

  ganeti = group "Ganeti";
  ganeti-master = ping "ganeti" "Ganeti Master IP" "gnt.homelab.tel";
  ganeti-rapi = http "ganeti" "Ganeti RAPI" "https://gnt.homelab.tel:5080" {
    ignore_tls = true;
    authMethod = "basic";
    basic_auth_user = "uptime-kuma";
    basic_auth_pass = env "GANETI_RAPI_PASSWORD";
  };

  mikrotik = group "MikroTik";
}
// builtins.listToAttrs (builtins.concatMap
  (n: [
    { name = "node-${n}"; value = ping "nodes" n "${n}.homelab.tel"; }
    { name = "node-${n}-ssh"; value = port "nodes" "${n} SSH" "${n}.homelab.tel" 22; }
  ])
  nodes)
// builtins.listToAttrs (map
  (id: {
    name = "mikrotik-${id}";
    value = ping "mikrotik" mikrotiks.${id}.name mikrotiks.${id}.hostname;
  })
  (builtins.attrNames mikrotiks))
