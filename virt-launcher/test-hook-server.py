"""Stands in for virt-launcher's pre-migration hook server on a migration
target: returns the domain XML it gets from the libvirt hook unchanged.

Usage: test-hook-server.py <socket>
"""
import os
import socket
import sys

with socket.socket(socket.AF_UNIX) as server:
    server.bind(sys.argv[1])
    os.chmod(sys.argv[1], 0o777)
    server.listen(1)
    server.settimeout(60)
    connection, _ = server.accept()
    with connection:
        data = b""
        while b"</domain>" not in data:
            chunk = connection.recv(65536)
            if not chunk:
                sys.exit("connection closed before the end of the XML")
            data += chunk
        connection.sendall(data)
print("called")
