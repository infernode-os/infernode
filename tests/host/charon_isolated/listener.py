#!/usr/bin/env python3
"""The outside world for charon_isolated_test.sh: an HTTP server on the
loopback that records every connection and request line it receives.

	listener.py PORT LOG

Each connection appends 'CONN <peer>' to LOG, then the request line.
Whatever is asked for gets a small answer of a plausible type, so a
browser that reaches it is never held up by it.
"""
import socket, sys, threading

port, log = int(sys.argv[1]), sys.argv[2]
lock = threading.Lock()

def record(line):
	with lock, open(log, "a") as f:
		f.write(line + "\n")

def serve(c, peer):
	try:
		c.settimeout(10)
		data = b""
		while b"\r\n\r\n" not in data and len(data) < 65536:
			b = c.recv(4096)
			if not b:
				break
			data += b
		first = data.split(b"\r\n", 1)[0].decode("latin-1")
		record("REQ " + first)
		path = first.split(" ")[1] if " " in first else "/"
		if path.endswith(".css"):
			body, ctype = b"body { color: red }\n", "text/css"
		elif path.endswith(".js"):
			body, ctype = b"var leaked = 1;\n", "application/javascript"
		else:
			body, ctype = b"<html><title>outside</title><body>the outside world</body></html>", "text/html"
		c.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: " + ctype.encode() +
			b"\r\nContent-Length: " + str(len(body)).encode() +
			b"\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n" + body)
	except OSError:
		pass
	finally:
		c.close()

s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(64)
record("LISTENING")
while True:
	c, a = s.accept()
	record("CONN %s:%d" % a)
	threading.Thread(target=serve, args=(c, a), daemon=True).start()
