"""Write an image (docker-archive) whose only layer is virt-launcher-monitor
with the file capability cap_net_bind_service=ep.

Neither the Nix store nor dockerTools' own layers can hold the
security.capability xattr, so the layer is written here and used as the base
image: dockerTools copies base layers unchanged.

Usage: monitor-layer.py <virt-launcher-monitor> <output.tar>
"""
import hashlib
import io
import json
import struct
import sys
import tarfile

CAP_NET_BIND_SERVICE = 10
VFS_CAP_REVISION_2 = 0x02000000
VFS_CAP_FLAGS_EFFECTIVE = 1


def add(tar, name, data, **attrs):
    info = tarfile.TarInfo(name)
    info.size = len(data)
    for key, value in attrs.items():
        setattr(info, key, value)
    tar.addfile(info, io.BytesIO(data))


def main(monitor, output):
    # struct vfs_cap_data: magic, then permitted and inheritable, low word
    # before high word.
    capability = struct.pack(
        "<5I",
        VFS_CAP_REVISION_2 | VFS_CAP_FLAGS_EFFECTIVE,
        1 << CAP_NET_BIND_SERVICE, 0, 0, 0)

    layer = io.BytesIO()
    with tarfile.open(fileobj=layer, mode="w", format=tarfile.PAX_FORMAT) as tar:
        for directory in ("usr", "usr/bin"):
            add(tar, directory, b"", type=tarfile.DIRTYPE, mode=0o755)
        with open(monitor, "rb") as f:
            add(tar, "usr/bin/virt-launcher-monitor", f.read(), mode=0o755,
                pax_headers={"SCHILY.xattr.security.capability":
                             capability.decode("ascii")})

    layer = layer.getvalue()
    layer_id = hashlib.sha256(layer).hexdigest()
    config = json.dumps({
        "architecture": "amd64",
        "os": "linux",
        "config": {},
        "rootfs": {"type": "layers", "diff_ids": ["sha256:" + layer_id]},
        "history": [{"created": "1970-01-01T00:00:01Z"}],
    }).encode()
    config_name = hashlib.sha256(config).hexdigest() + ".json"
    manifest = json.dumps([{
        "Config": config_name,
        "RepoTags": ["virt-launcher-monitor:latest"],
        "Layers": [layer_id + "/layer.tar"],
    }]).encode()

    with tarfile.open(output, "w") as tar:
        add(tar, layer_id + "/layer.tar", layer)
        add(tar, config_name, config)
        add(tar, "manifest.json", manifest)


main(*sys.argv[1:])
