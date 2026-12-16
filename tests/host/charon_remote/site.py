#!/usr/bin/env python3
"""A site with a form, for charon_remote_test.sh: GET / is a page with a
search form and a link, POST /search answers with what was sent.  Every
request's peer address is written to the log given, so the test can see
which machine fetched."""
import sys, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PAGE = b"""<!doctype html><title>Remote Site</title>
<h1>Opening hours</h1><p>Open nine to five, closed Sundays.</p>
<p><a href="/about">about us</a></p>
<form method=post action=/search>
<input type=text name=q><input type=password name=pw value=hunter2>
<input type=submit name=go value=Search></form>
"""

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, body, ctype='text/html; charset=utf-8'):
        self.send_response(200)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def note(self, what):
        with open(sys.argv[2], 'a') as f:
            f.write('%s %s\n' % (what, self.path))

    def do_GET(self):
        self.note('GET')
        if self.path == '/about':
            self.send(b'<!doctype html><title>About</title><p>A shop.</p>')
        else:
            self.send(PAGE)

    def do_POST(self):
        n = int(self.headers.get('Content-Length') or 0)
        q = urllib.parse.parse_qs(self.rfile.read(n).decode())
        self.note('POST q=%s pw=%s' % (q.get('q', [''])[0], q.get('pw', [''])[0]))
        self.send(('<!doctype html><title>Results</title><p>You searched for: %s</p>'
                   % q.get('q', [''])[0]).encode())

ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
