#!/usr/bin/env python3
# mute.py port store [n]: a venti store on 127.0.0.1!port that is the one on
# 127.0.0.1!store until it has answered n reads (none: not even the version
# line).  From then it keeps the connection and says nothing, or with -t a byte
# every five seconds, of an answer that is never whole.
import socket, struct, sys, threading, time
trickle = '-t' in sys.argv
a = [int(x) for x in sys.argv[1:] if x != '-t']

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

def mute(c, m=b''):
    for i in range(0, len(m) if trickle else 0):
        c.sendall(m[i:i+1]); time.sleep(5)
    while c.recv(512): pass

def serve(c):
    try:
        if len(a) < 3: mute(c); return
        s = socket.create_connection(('127.0.0.1', a[1]))
        s.sendall(line(c)); c.sendall(line(s))
        k = 0
        while 1:
            m = msg(c); s.sendall(m); r = msg(s)
            if m[2] == 12:	# Tread
                k += 1
                if k > a[2]: mute(c, r); return
            c.sendall(r)
    except (EOFError, OSError):
        c.close()

l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
l.bind(('127.0.0.1', a[0])); l.listen(9)
print('ready', flush=True)
while 1:
    threading.Thread(target=serve, args=(l.accept()[0],), daemon=True).start()
