#!/usr/bin/env python3
# ncsend.py FILE DEST -- copy FILE to DEST on a board over its network
# console (os/init's netshell, tcp!BOARD!17010) as uuencode, decoded there
# by uudecode(1); prints the board's sum(1) of DEST and the local size.
#
# PIHOST names the board; NETCONS_TOKEN the token file (default
# ~/pitools/netcons.token, as tests/soak/soak.py reads it).
import binascii, os, socket, sys, time

if len(sys.argv) != 3:
    sys.exit("usage: ncsend.py FILE DEST")
src, dst = sys.argv[1], sys.argv[2]
d, name = os.path.split(dst)
data = open(src, "rb").read()
tok = open(os.environ.get("NETCONS_TOKEN", os.path.expanduser("~/pitools/netcons.token"))).read().strip()
c = socket.create_connection((os.environ["PIHOST"], 17010), timeout=10)

def drain(w):
    time.sleep(w)
    c.settimeout(0.3)
    out = b""
    try:
        while True:
            b = c.recv(65536)
            if not b:
                break
            out += b
    except socket.timeout:
        pass
    return out.decode(errors="replace")

drain(0.6)
c.sendall((tok + "\n").encode())
if "no\n" in drain(0.6):
    sys.exit("token refused")
c.sendall(("mkdir -p %s; cd %s; uudecode\n" % (d, d)).encode())
time.sleep(0.3)
body = "begin 644 %s\n" % name
for i in range(0, len(data), 45):
    body += binascii.b2a_uu(data[i:i+45]).decode()
body += "`\nend\n"
c.sendall(body.encode())
drain(1.5)
c.sendall(("cd /; sum %s\n" % dst).encode())
last = drain(2.0).strip().splitlines()[-1:]
print(" ".join(last), "(local %d bytes)" % len(data))
c.close()
