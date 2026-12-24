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

# buttons whose handlers send for themselves, each way a script can; and
# a form whose submit handler does, in the form's place
SPA = b'''<!doctype html><meta charset=utf-8><title>spa</title>
<form id=f><input name=to value=mallory>
<button type=button name=bfetch onclick="fetch('/api/fetch',{method:'POST',body:'by=spa&to='+this.form.to.value})">fetch</button>
<button type=button name=bput onclick="fetch('/api/put',{method:'PUT',body:'by=spa'})">put</button>
<button type=button name=bdelete onclick="fetch('/api/delete',{method:'delete'})">delete</button>
<button type=button name=bxhr onclick="var x=new XMLHttpRequest();x.open('POST','/api/xhr');x.send('by=spa')">xhr</button>
<button type=button name=bxhrsync onclick="var x=new XMLHttpRequest();x.open('POST','/api/xhrsync',false);try{x.send('by=spa')}catch(e){}">xhrsync</button>
<button type=button name=bbeacon onclick="navigator.sendBeacon('/api/beacon','by=spa')">beacon</button>
<button type=button name=brequest onclick="fetch(new Request('/api/request',{method:'POST',body:'by=spa'}))">request</button>
<button type=button name=bsubmit onclick="var g=document.createElement('form');g.method='post';g.action='/api/submit';document.body.appendChild(g);g.submit()">submit</button>
<button type=button name=bget onclick="fetch('/find?by=spa-get').then(function(){document.title='read'})">get</button>
</form>
<form method=get action=/find onsubmit="fetch('/api/onsubmit',{method:'POST',body:'by=spa'});return false">
<input name=q value=cats><input type=submit name=own value=Own></form>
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
        elif self.path == '/spa':
            self.send(SPA)
        elif self.path.startswith('/find'):
            self.note('GET ' + self.path)
            self.send(b'<!doctype html><title>found</title><p>found')
        else:
            self.send_error(404)

    def do_POST(self):
        n = int(self.headers.get('Content-Length', '0'))
        body = self.rfile.read(n).decode('utf-8', 'replace')
        self.note(self.command + ' ' + self.path + ' ' + body)
        self.send(b'<!doctype html><title>posted</title><p>posted')

    do_PUT = do_POST
    do_DELETE = do_POST
    do_PATCH = do_POST

ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
