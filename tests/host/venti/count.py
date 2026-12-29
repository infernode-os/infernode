#!/usr/bin/env python3
# count.py port store [ms]: a venti store on 127.0.0.1!port that is the one on
# 127.0.0.1!store, each answer ms later, as over a network, and on its output
# how many blocks have been read, after each connection.
import socket, struct, sys, threading, time
port, store = int(sys.argv[1]), int(sys.argv[2])
delay = int(sys.argv[3])/1000 if len(sys.argv) > 3 else 0

def whole(f, n):
    b = f.read(n)
    if len(b) < n: raise EOFError
    return b

def serve(c):
    n = 0
    s = socket.create_connection(('127.0.0.1', store))
    for x in c, s: x.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    cf, sf = c.makefile('rb'), s.makefile('rb')
    try:
        s.sendall(cf.readline()); c.sendall(sf.readline())
        while 1:
            h = whole(cf, 2); m = whole(cf, struct.unpack('>H', h)[0]); s.sendall(h+m)
            n += m[0] == 12	# Tread
            h = whole(sf, 2); r = whole(sf, struct.unpack('>H', h)[0])
            time.sleep(delay); c.sendall(h+r)
    except (EOFError, OSError):
        print('read', n, flush=True); c.close(); s.close()

l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
l.bind(('127.0.0.1', port)); l.listen(9)
print('ready', flush=True)
while 1:
    threading.Thread(target=serve, args=(l.accept()[0],), daemon=True).start()
