#!/usr/bin/env python3
"""Two sites for csfilter_test.sh: the one the browser may reach (first
port) and one it may not (second port), each request logged as
"port path" in the log file.  The first's page points at the second
every way a page can: a link, a redirect, a picture and a frame."""
import http.server, socketserver, sys, threading

allowed, other, log = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
lock = threading.Lock()

PAGE = """<!doctype html><html><head><title>allowed</title></head><body>
<p>CSF-ALLOWED the page the browser may load.</p>
<p><a href="http://127.0.0.1:%d/direct">elsewhere</a></p>
<p><a href="/away">away</a></p>
<img src="http://127.0.0.1:%d/picture.png" alt="pic">
<iframe src="http://127.0.0.1:%d/frame"></iframe>
</body></html>""" % (other, other, other)

OTHER = "<!doctype html><html><head><title>reached</title></head><body>CSF-REACHED</body></html>"

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        port = self.server.server_address[1]
        with lock, open(log, "a") as f:
            f.write("%d %s\n" % (port, self.path))
        if port == allowed and self.path == "/away":
            self.send_response(302)
            self.send_header("Location", "http://127.0.0.1:%d/redir" % other)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = (PAGE if port == allowed else OTHER).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

servers = [S(("127.0.0.1", p), H) for p in (allowed, other)]
for s in servers[1:]:
    threading.Thread(target=s.serve_forever, daemon=True).start()
servers[0].serve_forever()
