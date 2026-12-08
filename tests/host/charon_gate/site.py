#!/usr/bin/env python3
"""Pages for charon_gate_test.sh and charon_watch_test.sh.  Every request that sends a form is
written to the log given, a line each: "POST path body" or "GET path?query".

    site.py port log
"""
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = sys.argv[2]

FORM = b'''<!doctype html><meta charset=utf-8><title>gate</title>
<form method=post action=/post>
<input name=user value=alice>
<input type=password name=pass value=s3cret-word>
<input type=submit name=go value=Send>
</form>
<form method=get action=/find>
<input name=q value=cats>
<input type=submit value=Find>
</form>
'''

SCRIPT = b'''<!doctype html><meta charset=utf-8><title>script</title>
<form method=post action=/post id=f><input name=by value=script></form>
<script>setTimeout(function(){ document.getElementById('f').submit(); }, 50);</script>
<p>a script posts this page's form</p>
'''

# charon_watch_test.sh: a form whose button is the top of the page, red,
# for a click on a window lent to the browser
WATCH = b'''<!doctype html><meta charset=utf-8><title>watch</title>
<body style="margin:0">
<form method=post action=/post><input type=hidden name=by value=person>
<button style="display:block;width:100%;height:320px;border:0;background:#c00000;color:#fff">Send</button>
</form></body>
'''

class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *a):
        pass

    def note(self, what):
        with open(LOG, 'a') as f:
            f.write(what + '\n')

    def send(self, body):
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == '/form':
            self.send(FORM)
        elif self.path == '/watch':
            self.send(WATCH)
        elif self.path == '/script':
            self.send(SCRIPT)
        elif self.path.startswith('/find'):
            self.note('GET ' + self.path)
            self.send(b'<!doctype html><title>found</title><p>found')
        else:
            self.send_error(404)

    def do_POST(self):
        n = int(self.headers.get('Content-Length', '0'))
        body = self.rfile.read(n).decode('utf-8', 'replace')
        self.note('POST ' + self.path + ' ' + body)
        self.send(b'<!doctype html><title>posted</title><p>posted')

ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
