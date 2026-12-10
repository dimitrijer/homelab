# KubeVirt VMs, applied by k3s like the other add-ons (re-applied on every
# boot). Each VM is a Ganeti-like netboot VM (CLAUDE.md, "Ganeti-like VMs"
# and "PXE-booted VMs"): the `ganeti` preference, disk boot order 1 and NIC
# boot order 2, so it netboots its NixOS class through the NIC's iPXE ROM
# exactly like a Ganeti instance.
#
# Each VM gets a disk PVC (`<name>-root`, linstor-vm, RWX Block). Never drop
# a VM's entry (or its disk) from here to retire it: k3s may prune objects
# that disappear from a manifest, and linstor-vm deletes the volume with the
# PVC. Delete a retired VM explicitly; production disks' PVs are also set to
# `persistentVolumeReclaimPolicy: Retain`.
#
# Rendered as JSON (valid YAML): YAML 1.1 reads an unquoted all-digit MAC
# (12:34:56:...) as a base-60 integer.
{ writeText }:

let
  namespace = "vms";

  toManifest = name: obj: { source = writeText "${name}.yaml" (builtins.toJSON obj); };

  mkVm =
    { name
    , cores
    , memory                 # guest memory, e.g. "1Gi"
    , mac                    # keeps the DHCP reservation, by-mac link, keys
    , network                # Multus network: "lan98" or "lan99"
    , diskSize               # e.g. "20Gi"; at least the old disk's size
    , diskSerial ? "${name}-root"  # Ganeti: first 20 chars of the disk UUID
    , uuid ? null            # SMBIOS UUID (Ganeti: instance UUID)
    }: {
      "vm-${name}-disk" = toManifest "vm-${name}-disk" {
        apiVersion = "v1";
        kind = "PersistentVolumeClaim";
        metadata = { name = "${name}-root"; inherit namespace; };
        spec = {
          accessModes = [ "ReadWriteMany" ];
          volumeMode = "Block";
          storageClassName = "linstor-vm";
          resources.requests.storage = diskSize;
        };
      };

      "vm-${name}" = toManifest "vm-${name}" {
        apiVersion = "kubevirt.io/v1";
        kind = "VirtualMachine";
        metadata = { inherit name namespace; };
        spec = {
          runStrategy = "Always";
          preference = { kind = "VirtualMachineClusterPreference"; name = "ganeti"; };
          template = {
            metadata.labels."kubevirt.io/vm" = name;
            spec = {
              architecture = "amd64";
              domain = {
                cpu = { inherit cores; };
                memory.guest = memory;
                resources = { };
                firmware = if uuid == null then { } else { inherit uuid; };
                devices = {
                  disks = [{
                    name = "root";
                    serial = diskSerial;
                    errorPolicy = "enospace";
                    bootOrder = 1;
                    disk.bus = "virtio";
                  }];
                  interfaces = [{
                    name = network;
                    bridge = { };
                    macAddress = mac;
                    acpiIndex = 1;
                    bootOrder = 2;
                  }];
                };
              };
              networks = [{ name = network; multus.networkName = "default/${network}"; }];
              volumes = [{ name = "root"; persistentVolumeClaim.claimName = "${name}-root"; }];
            };
          };
        };
      };
    };
in
{
  vms-namespace = toManifest "vms-namespace" {
    apiVersion = "v1";
    kind = "Namespace";
    metadata.name = namespace;
  };
}

# Moved from Ganeti on 2026-12-07 (Ganeti instance UUID, disk/0 serial and
# MAC kept).
// mkVm {
  name = "navidrome";
  cores = 2;
  memory = "1Gi";
  mac = "aa:00:00:00:74:87";
  network = "lan99";
  diskSize = "20Gi";
  diskSerial = "74cee2bf-8d13-423a-a";
  uuid = "0cbd2419-59ee-45af-9a27-0678e1f41bb8";
}

# Moved from Ganeti on 2026-12-07.
// mkVm {
  name = "calibre-web";
  cores = 2;
  memory = "1Gi";
  mac = "aa:00:00:23:b9:82";
  network = "lan99";
  diskSize = "10Gi";
  diskSerial = "92dec509-edc4-4cd4-9";
  uuid = "df68dbce-aa52-4aee-8de6-cbf881a82c1e";
}

# Moved from Ganeti on 2026-12-07 (Ganeti had the MAC in upper case).
// mkVm {
  name = "paperless";
  cores = 2;
  memory = "2Gi";
  mac = "aa:00:00:a1:c6:f7";
  network = "lan99";
  diskSize = "10Gi";
  diskSerial = "9244cc99-bb21-4e9a-8";
  uuid = "c1a267d6-6923-47be-bf0e-28b0c532159a";
}

# Moved from Ganeti on 2026-12-07.
// mkVm {
  name = "uptime-kuma";
  cores = 2;
  memory = "2Gi";
  mac = "aa:00:00:0e:ce:3a";
  network = "lan98";
  diskSize = "10Gi";
  diskSerial = "61e5c6e7-b1db-4565-b";
  uuid = "39af8ccf-7148-46db-9325-7604bf62f9bc";
}

# Moved from Ganeti on 2026-12-07. DNS (port 53) for the LAN.
// mkVm {
  name = "adguard-home";
  cores = 2;
  memory = "1Gi";
  mac = "aa:00:00:8b:f4:00";
  network = "lan98";
  diskSize = "10Gi";
  diskSerial = "1470511b-2411-46da-8";
  uuid = "e5dd66f1-054d-4a1a-8746-f53a39935b03";
}

# Moved from Ganeti on 2026-12-07. Media library on its disk (/var).
// mkVm {
  name = "jellyfin";
  cores = 2;
  memory = "4Gi";
  mac = "aa:00:00:c8:99:07";
  network = "lan99";
  diskSize = "30Gi";
  diskSerial = "b1fab2a4-5a93-4292-9";
  uuid = "6cc22ff9-15e4-4f9a-b174-81df67175dac";
}

# Moved from Ganeti on 2026-12-08. Prometheus + Grafana.
// mkVm {
  name = "metrics";
  cores = 2;
  memory = "3Gi";
  mac = "aa:00:00:af:ee:57";
  network = "lan98";
  diskSize = "50Gi";
  diskSerial = "1d77b64b-b2a4-4552-8";
  uuid = "ee0504e0-bf7e-4102-aced-a0ae23aa9723";
}

# Moved from Ganeti on 2026-12-08. Attic binary cache (atticd + PostgreSQL).
// mkVm {
  name = "nix-cache";
  cores = 2;
  memory = "2Gi";
  mac = "aa:00:00:11:81:e8";
  network = "lan98";
  diskSize = "60Gi";
  diskSerial = "d5d560c0-d79b-4e1d-8";
  uuid = "d8f44797-0f20-48bd-b0be-f8243dee6060";
}

# Moved from Ganeti on 2026-12-08. Audiobook library on its disk (/var).
// mkVm {
  name = "audiobookshelf";
  cores = 2;
  memory = "1Gi";
  mac = "aa:00:00:66:49:fa";
  network = "lan99";
  diskSize = "80Gi";
  diskSerial = "0a4be40e-919b-42d5-8";
  uuid = "053275e6-117d-4efe-901a-800025e69c4b";
}

# Moved from Ganeti on 2026-12-09. Not a netboot VM: Arch Linux installed
# on its disk (/boot on vda1, LVM vg01), which it boots from (boot order 1).
# The 350G disk is thin: ~32G in use.
// mkVm {
  name = "mackinaw";
  cores = 4;
  memory = "24Gi";
  mac = "aa:00:00:1a:42:c5";
  network = "lan98";
  diskSize = "350Gi";
  diskSerial = "57689a29-6dc6-49eb-b";
  uuid = "36c9e562-cfea-4a2e-8929-09f5003a2717";
}

# Moved from Ganeti on 2026-12-10. Photo library and PostgreSQL on its disk.
// mkVm {
  name = "immich";
  cores = 2;
  memory = "2Gi";
  mac = "aa:00:00:18:1c:44";
  network = "lan99";
  diskSize = "100Gi";
  diskSerial = "5de0fb88-f348-4698-9";
  uuid = "025a439e-8b34-4270-a599-4b50d0bb03c1";
}

# Moved from Ganeti on 2026-12-10. Not a netboot VM: Arch Linux installed
# on its disk, which it boots from (boot order 1).
// mkVm {
  name = "endurance";
  cores = 4;
  memory = "8Gi";
  mac = "aa:00:00:4f:e0:42";
  network = "lan98";
  diskSize = "118272Mi"; # Ganeti's 115.5G exactly
  diskSerial = "d17b9019-6eec-4742-a";
  uuid = "a280abaa-96d1-4f64-a471-65fbfff6c6cf";
}
