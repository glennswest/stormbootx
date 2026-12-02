#!/usr/bin/env python3
"""One guest connection to a host TCP port, for QEMU's slirp
`guestfwd=tcp:ADDR:PORT-cmd:python3 tests/tcp-relay.py HOST HOSTPORT`.

slirp runs the command once per guest connection, with the connection as its
stdin and stdout; a `tcp:` chardev target instead would be one connection for
the VM's whole life. net-ovmf's second forge (#271) is reached this way: an
address (10.0.2.50) that exists only as these forwards, so a boot that reaches
it reached the forge its DHCP reservation named and no other.

usage: tcp-relay.py HOST PORT
"""
import os, select, socket, sys

host, port = sys.argv[1], int(sys.argv[2])
s = socket.create_connection((host, port))
fin, fout = sys.stdin.fileno(), sys.stdout.fileno()
open_in = True
while True:
    r, _, _ = select.select([s] + ([fin] if open_in else []), [], [])
    if fin in r:
        d = os.read(fin, 65536)
        if not d:
            open_in = False
            s.shutdown(socket.SHUT_WR)
        else:
            s.sendall(d)
    if s in r:
        d = s.recv(65536)
        if not d:
            break
        while d:
            n = os.write(fout, d)
            d = d[n:]
