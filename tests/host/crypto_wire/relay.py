#!/usr/bin/env python3
# A relay between two nodes on the loopback, for crypto_wire_test.sh:
# what crosses it is written to DIR/N.c2s and DIR/N.s2c, connection N
# from 1, and it can change what the client sends:
#
#   relay.py LISTENPORT TARGETPORT DIR [MODE]
#
#   pass        nothing changed
#   ver2        the client's authentication version, Keyring's first
#               message ("0001\n3"), sent as version 2
#   flip=K      one byte of the client's K-th Keyring message (from 1)
#               changed, its framing kept
#
# It prints its port once listening.
import os, socket, sys, threading

lport, tport, d = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
mode = sys.argv[4] if len(sys.argv) > 4 else "pass"
os.makedirs(d, exist_ok=True)
n = 0
lk = threading.Lock()

class Frames:
	"""Keyring's framing ("dddd\\n" data, "!ddd\\n" error) of a stream, to
	find the K-th message's bytes; bytes after the framing ends (the
	records once a cipher is pushed) are passed as they are"""
	def __init__(self, k):
		self.k, self.buf, self.idx, self.done = k, b"", 0, False
	def feed(self, data):
		if self.done:
			return data
		self.buf += data
		out = b""
		while not self.done:
			if len(self.buf) < 5:
				break
			h = self.buf[:5]
			if h[4:5] != b"\n" or not (h[:4].isdigit() or (h[:1] == b"!" and h[1:4].isdigit())):
				self.done = True
				out += self.buf; self.buf = b""
				break
			ln = int(h[1:4]) if h[:1] == b"!" else int(h[:4])
			if len(self.buf) < 5 + ln:
				break
			body = bytearray(self.buf[5:5+ln])
			self.idx += 1
			if self.idx == self.k and ln > 0:
				body[ln // 2] ^= 0x01
			out += h + bytes(body)
			self.buf = self.buf[5+ln:]
		return out

def pump(src, dst, log, change):
	try:
		while True:
			b = src.recv(65536)
			if not b:
				break
			if change:
				b = change(b)
			log.write(b); log.flush()
			if b:
				dst.sendall(b)
	except OSError:
		pass
	for s in (src, dst):
		try:
			s.shutdown(socket.SHUT_RDWR)
		except OSError:
			pass

def serve(c):
	global n
	with lk:
		n += 1
		i = n
	t = socket.create_connection(("127.0.0.1", tport))
	change = None
	if mode == "ver2":
		state = {"done": False}
		def change(b, state=state):
			if not state["done"] and b.startswith(b"0001\n3"):
				state["done"] = True
				return b"0001\n2" + b[6:]
			return b
	elif mode.startswith("flip="):
		change = Frames(int(mode[5:])).feed
	threading.Thread(target=pump, args=(c, t, open(f"{d}/{i}.c2s", "wb"), change), daemon=True).start()
	threading.Thread(target=pump, args=(t, c, open(f"{d}/{i}.s2c", "wb"), None), daemon=True).start()

s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", lport))
s.listen(16)
print(s.getsockname()[1], flush=True)
while True:
	c, _ = s.accept()
	threading.Thread(target=serve, args=(c,), daemon=True).start()
