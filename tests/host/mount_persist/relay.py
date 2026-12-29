#!/usr/bin/env python3
"""relay.py LISTENPORT SERVERPORT SEED EVERY LOG

Carries 9P between a mount and its server.  About once in EVERY messages
it loses one, a request before the server has it or a reply after, and
drops the connection; a line of LOG says which.  The next is taken when
the server has closed the last: a request it was still at could be done
after its repetition, as styxpersist(2) says under BUGS.
"""
import random
import socket
import sys
import threading

lport, sport, seed, every = map(int, sys.argv[1:5])
log = open(sys.argv[5], 'w', buffering=1)
rnd = random.Random(seed)
lock = threading.Lock()


def take(s, n):
    b = b''
    while len(b) < n:
        x = s.recv(n - len(b))
        if not x:
            return None
        b += x
    return b


def end(s, how):
    try:
        s.shutdown(how)
    except OSError:
        pass


def carry(a, b, what, count):
    try:
        while True:
            size = take(a, 4)
            if size is None:
                break
            m = take(a, int.from_bytes(size, 'little') - 4)
            if m is None:
                break
            with lock:
                count[0] += 1
                # the version exchange is let through
                lose = count[0] > 4 and rnd.randrange(every) == 0
            if lose:
                log.write('lost %s type %d\n' % (what, m[0]))
                break
            b.sendall(size + m)
    except OSError:
        pass
    # nothing more to the server, and what it still says is read and lost
    if what == 'request':
        end(b, socket.SHUT_WR)
        end(a, socket.SHUT_RD)
    else:
        end(a, socket.SHUT_RDWR)
        end(b, socket.SHUT_WR)
        try:
            while b.recv(65536):
                pass
        except OSError:
            pass


ls = socket.socket()
ls.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
ls.bind(('127.0.0.1', lport))
ls.listen(9)
while True:
    a, _ = ls.accept()
    b = socket.create_connection(('127.0.0.1', sport))
    for s in (a, b):
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    count = [0]
    ts = [threading.Thread(target=carry, args=x, daemon=True)
          for x in ((a, b, 'request', count), (b, a, 'reply', count))]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    b.close()
