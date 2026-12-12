"""A loopback relay between the claude CLI and its API (ANTHROPIC_BASE_URL),
for the test campaign: every request is passed through until it is told the
login is revoked, then each is answered as the API answers a revoked OAuth
token.  The operator's credentials are never touched: what the CLI sends is
passed on as it is, or refused here."""

import json
import threading
import urllib.error
import urllib.request

class Relay:
    """A loopback relay between the claude CLI and its API, passing every
    request through while revoked is false, then answering each as the API answers
    a revoked OAuth token.  The operator's credentials are never touched."""

    REVOKED = json.dumps({"type": "error", "error": {
        "type": "authentication_error",
        "message": "OAuth token has been revoked. Please obtain a new token "
                   "or refresh your existing token."}}).encode()

    def __init__(self, upstream):
        import http.server
        relay = self
        self.upstream = upstream.rstrip("/")
        self.revoked = False
        self.refused = 0
        self.passed = 0

        class H(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):
                pass

            def any(self):
                try:
                    self.relay()
                except (BrokenPipeError, ConnectionResetError):
                    pass

            def relay(self):
                n = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(n) if n else None
                if relay.revoked:
                    relay.refused += 1
                    self.send_response(401)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(Relay.REVOKED)))
                    self.end_headers()
                    self.wfile.write(Relay.REVOKED)
                    return
                relay.passed += 1
                hd = {k: v for k, v in self.headers.items() if k.lower() not in
                      ("host", "content-length", "connection", "accept-encoding",
                       "transfer-encoding")}
                rq = urllib.request.Request(relay.upstream + self.path, data=body,
                                            headers=hd, method=self.command)
                try:
                    r = urllib.request.urlopen(rq, timeout=300)
                except urllib.error.HTTPError as e:
                    r = e
                self.send_response(r.status if hasattr(r, "status") else r.code)
                for k, v in r.headers.items():
                    if k.lower() not in ("transfer-encoding", "connection",
                                         "content-length"):
                        self.send_header(k, v)
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                while True:
                    c = r.read1(65536) if hasattr(r, "read1") else r.read(65536)
                    if not c:
                        break
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(c), c))
                    self.wfile.flush()
                self.wfile.write(b"0\r\n\r\n")
            do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = any

        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.srv.daemon_threads = True
        self.srv.handle_error = lambda *a: None   # a CLI hanging up is no news
        self.url = "http://127.0.0.1:%d" % self.srv.server_address[1]
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
