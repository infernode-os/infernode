#!/usr/bin/env python3
# ports.py: other programs of the host at the ports an emulator holds to be the
# one that updates (lib/sh/dist, lock).
#	take port	listens there, and says nothing, or something, to who calls
#	all lockfile	the same at every port made from that key
#	flood port n	n connections to it that show no key, for 25 seconds,
#			made again when hung up on; what it said is printed
import hashlib, socket, sys, threading, time

def take(port):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try: s.bind(('127.0.0.1', port))
    except OSError: return	# another has it already
    s.listen(9)
    keep = []
    while 1:
        c = s.accept()[0]; keep.append(c)
        if len(keep) % 2: c.send(b'*\n')

def flood(port, n):
    end = time.time() + 25
    said = set()
    cs = []
    while time.time() < end:
        live = []
        for c in cs:
            try:
                d = c.recv(4096)
                if d: said.add(d); live.append(c)
                else: c.close()
            except BlockingIOError: live.append(c)
            except OSError: c.close()
        cs = live
        for _ in range(min(n - len(cs), 300)):
            try:
                c = socket.create_connection(('127.0.0.1', port), 5)
                c.setblocking(False); cs.append(c)
            except OSError: break
        print('open', len(cs), flush=True)
        time.sleep(.2)
    for d in said: print(d.decode('latin-1'))

op = sys.argv[1]
if op == 'take': take(int(sys.argv[2]))
elif op == 'flood': flood(int(sys.argv[2]), int(sys.argv[3]))
else:
    h = hashlib.sha1(open(sys.argv[2], 'rb').read()).hexdigest()
    for i in range(3):
        threading.Thread(target=take, args=(20000 + int(h[4*i:4*i+4], 16) % 12000,)).start()
