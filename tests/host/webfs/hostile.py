#!/usr/bin/env python3
# hostile.py - an HTTP server for tools/webfs-fuzz: answers that are
# right, in every way a server sends them, and answers that are wrong.
#
#	/ok/N		N bytes, Content-Length
#	/chunked/N	N bytes, chunked, in uneven chunks
#	/gzip/N		N bytes, gzip encoded
#	/slow/N		N bytes, a piece every 50 ms
#	/redir/K/N	K redirects, then /ok/N
#	/status/C	status C, a short body
#	/trunc/N	says N bytes, sends half, hangs up
#	/reset		hangs up with nothing sent
#	/hang		never answers
#	/stall/N	the headers and half the body, then nothing more
#	/badchunk	a chunk whose size is not a number
#	/bighdr		a response with 300 headers of 500 bytes
#	/loop		a redirect to itself
#	/nolen/N	N bytes, no length, ended by hanging up
#	/echo		the request's body
#
# The body of N bytes is byte i = (i*7 + N) & 255, so a client can
# check every byte it is given.  Prints its port and serves until killed.
import gzip, socketserver, sys, time

def body(n):
    return bytes(((i * 7 + n) & 255) for i in range(n))

class H(socketserver.StreamRequestHandler):
    def send(self, status, headers, data=b""):
        h = "HTTP/1.1 %s\r\n" % status
        for k, v in headers:
            h += "%s: %s\r\n" % (k, v)
        self.wfile.write(h.encode() + b"\r\n" + data)
        self.wfile.flush()

    def handle(self):
        try:
            self.handle1()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass

    def handle1(self):
        line = self.rfile.readline().decode("latin-1")
        parts = line.split()
        if len(parts) < 2:
            return
        clen = 0
        while True:
            l = self.rfile.readline()
            if l in (b"\r\n", b"\n", b""):
                break
            if l.lower().startswith(b"content-length:"):
                try:
                    clen = min(int(l.split(b":", 1)[1]), 8 * 1024 * 1024)
                except ValueError:
                    clen = 0
        sent = self.rfile.read(clen) if clen > 0 else b""
        p = parts[1].split("?")[0].strip("/").split("/")
        kind = p[0]
        def num(i, d=0):
            try:
                return max(0, min(int(p[i]), 4 * 1024 * 1024))
            except (IndexError, ValueError):
                return d
        close = [("Connection", "close")]
        if kind == "ok":
            b = body(num(1))
            self.send("200 OK", [("Content-Type", "application/octet-stream"), ("Content-Length", len(b))] + close, b)
        elif kind == "echo":
            # what was posted, back: a POST of N bytes is checked as /ok/N is
            self.send("200 OK", [("Content-Type", "application/octet-stream"), ("X-Method", parts[0]), ("Content-Length", len(sent))] + close, sent)
        elif kind == "chunked":
            b = body(num(1))
            self.send("200 OK", [("Content-Type", "application/octet-stream"), ("Transfer-Encoding", "chunked")] + close)
            i, step = 0, 1
            while i < len(b):
                c = b[i:i + step]
                self.wfile.write(b"%x\r\n" % len(c) + c + b"\r\n")
                i += len(c)
                step = step * 3 + 1 if step < 20000 else 7
            self.wfile.write(b"0\r\n\r\n")
        elif kind == "gzip":
            b = gzip.compress(body(num(1)))
            self.send("200 OK", [("Content-Type", "application/octet-stream"), ("Content-Encoding", "gzip"), ("Content-Length", len(b))] + close, b)
        elif kind == "slow":
            b = body(num(1))
            self.send("200 OK", [("Content-Type", "application/octet-stream"), ("Content-Length", len(b))] + close)
            step = max(1, len(b) // 8)
            for i in range(0, len(b), step):
                self.wfile.write(b[i:i + step])
                self.wfile.flush()
                time.sleep(0.05)
        elif kind == "redir":
            k = num(1)
            to = "/ok/%d" % num(2) if k <= 1 else "/redir/%d/%d" % (k - 1, num(2))
            self.send("302 Found", [("Location", to), ("Content-Length", 0)] + close)
        elif kind == "status":
            b = b"said so\n"
            self.send("%d Whatever" % num(1, 500), [("Content-Type", "text/plain"), ("Content-Length", len(b))] + close, b)
        elif kind == "trunc":
            b = body(num(1, 1000))
            self.send("200 OK", [("Content-Type", "application/octet-stream"), ("Content-Length", len(b))] + close, b[:len(b) // 2])
        elif kind == "reset":
            return
        elif kind == "hang":
            time.sleep(3600)
        elif kind == "stall":
            b = body(num(1, 1000))
            self.send("200 OK", [("Content-Type", "application/octet-stream"), ("Content-Length", len(b))] + close, b[:len(b) // 2])
            time.sleep(3600)
        elif kind == "badchunk":
            self.send("200 OK", [("Content-Type", "text/plain"), ("Transfer-Encoding", "chunked")] + close, b"zz\r\nhello\r\n0\r\n\r\n")
        elif kind == "bighdr":
            b = body(100)
            self.send("200 OK", [("X-H%d" % i, "v" * 500) for i in range(300)] + [("Content-Length", len(b))] + close, b)
        elif kind == "loop":
            self.send("302 Found", [("Location", "/loop"), ("Content-Length", 0)] + close)
        elif kind == "nolen":
            self.send("200 OK", [("Content-Type", "application/octet-stream")] + close, body(num(1)))
        else:
            self.send("404 Not Found", [("Content-Length", 0)] + close)

class S(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
    request_queue_size = 256

s = S(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
