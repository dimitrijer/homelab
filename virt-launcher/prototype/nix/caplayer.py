# usage: caplayer.py out.tar name file...  -> docker-archive with one layer whose files carry cap_net_bind_service=ep
import sys,tarfile,io,json,hashlib,struct,os
out,src=sys.argv[1:3]
cap=struct.pack("<IIIII",0x02000000|1,1<<10,0,0,0) # VFS_CAP_REVISION_2 | EFFECTIVE; permitted=1<<10
l=io.BytesIO()
t=tarfile.open(fileobj=l,mode="w",format=tarfile.PAX_FORMAT)
for d in ("usr","usr/bin"):
    i=tarfile.TarInfo(d); i.type=tarfile.DIRTYPE; i.mode=0o755; t.addfile(i)
i=tarfile.TarInfo("usr/bin/virt-launcher-monitor"); i.mode=0o755; i.size=os.path.getsize(src)
i.pax_headers={"SCHILY.xattr.security.capability":cap.decode("utf-8","surrogateescape")}
t.addfile(i,open(src,"rb")); t.close(); b=l.getvalue(); h=hashlib.sha256(b).hexdigest()
cfg=json.dumps({"architecture":"amd64","os":"linux","config":{},"rootfs":{"type":"layers","diff_ids":["sha256:"+h]},"history":[{"created":"1970-01-01T00:00:01Z"}]}).encode()
c=hashlib.sha256(cfg).hexdigest()+".json"
o=tarfile.open(out,"w")
def add(n,b):
    i=tarfile.TarInfo(n); i.size=len(b); o.addfile(i,io.BytesIO(b))
add(h+"/layer.tar",b); add(c,cfg); add("manifest.json",json.dumps([{"Config":c,"RepoTags":["capbase:1"],"Layers":[h+"/layer.tar"]}]).encode()); o.close()
