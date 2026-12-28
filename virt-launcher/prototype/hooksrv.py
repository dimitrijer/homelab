import socket,sys,os
p=sys.argv[1]; s=socket.socket(socket.AF_UNIX); s.bind(p); os.chmod(p,0o777); s.listen(1); s.settimeout(120)
c,_=s.accept(); b=b""
while b"</domain>" not in b: b+=c.recv(65536)
c.sendall(b); c.close(); print("HOOK CALLED bytes",len(b),flush=True)
