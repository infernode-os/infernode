#!/usr/bin/env python3
# emptyerr.py port store: a venti store on 127.0.0.1!port that is the one on
# 127.0.0.1!store, but that each connection has one read answered with an error
# that says nothing, no text at all: the Nth connection its Nth, and from the
# 70th on in steps of 41.
import socket, struct, sys, threading

def whole(s, n):
    b = b''
    while len(b) < n:
        d = s.recv(n - len(b))
        if not d: raise EOFError
        b += d
    return b

def line(s):
    b = b''
    while not b.endswith(b'\n'): b += whole(s, 1)
    return b

def msg(s):
    h = whole(s, 2)
    return h + whole(s, struct.unpack('>H', h)[0])

RERROR, TREAD = 1, 12

def serve(c, n):
    if n > 70: n = 70 + 41*(n-70)
    try:
        s = socket.create_connection(('127.0.0.1', int(sys.argv[2])))
        s.sendall(line(c)); c.sendall(line(s))
        k = 0
        while 1:
            m = msg(c)
            if m[2] == TREAD:
                k += 1
                if k == n:
                    print('refused read', k, flush=True)
                    c.sendall(struct.pack('>HBBH', 4, RERROR, m[3], 0))
                    continue
            s.sendall(m); c.sendall(msg(s))
    except (EOFError, OSError):
        c.close(); s.close()

l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
l.bind(('127.0.0.1', int(sys.argv[1]))); l.listen(9)
n = 0
print('ready', flush=True)
while 1:
    c = l.accept()[0]; n += 1
    threading.Thread(target=serve, args=(c, n), daemon=True).start()
