# site.py - what tests/host/charon_frames_test.sh frames: one server,
# two sites to a browser (127.0.0.1 and localhost).
import http.server, os, urllib.parse

CSS = '<style>html,body{margin:0}iframe{border:0;vertical-align:top}</style>'
def box(colour, more=''):
    return '<!doctype html><title>t</title>' + CSS + '<style>body{background:%s}</style>%s' % (colour, more)

PAGES = {
    '/outer': '<!doctype html><title>outer</title>' + CSS + '<body style="padding:10px"><iframe src=/one width=100 height=100></iframe>'
              '<iframe srcdoc="<p>words of its own" width=100 height=100></iframe>',
    '/one': box('#0f0', '<div>one</div><a id=next href=/two style="display:block;height:40px">next</a>'),
    '/two': box('#00f', 'two'),
    '/tall': '<!doctype html>' + CSS + '<body style="padding:10px;width:50%;box-sizing:border-box"><iframe src=/red style="width:100%" height=100></iframe><div style="height:900px">',
    '/red': box('#fff', '<div style="height:120px;background:red"></div><div style="height:300px;background:#00f"></div>'),
    '/targets': '<!doctype html>' + CSS + '<iframe name=here src=/one width=100 height=100></iframe><iframe src=/top width=100 height=100></iframe>'
                '<iframe sandbox="allow-forms" src=/top width=100 height=100></iframe><br><a id=named target=here href=/two>open</a>',
    '/top': box('#fff', '<a id=top target=_top href=/two>top</a>'),
    '/formframe': '<!doctype html>' + CSS + '<iframe src=/form width=150 height=100></iframe><iframe sandbox src=/form width=150 height=100></iframe>',
    '/form': box('#fff', '<form method=post action=/post><input type=hidden name=a value=1><input type=submit id=go value=go></form>'),
    '/many': '<!doctype html>' + CSS + '<div style="font-size:0">' + ''.join('<iframe src="/one?%d" width=40 height=40 scrolling=no></iframe>' % i for i in range(20)) + '</div>',
    '/scripted': '<!doctype html>' + CSS + '<iframe id=a src=/one width=100 height=100></iframe><iframe id=b src=/one width=100 height=100></iframe>'
                 '<script>setTimeout(() => { a.src = "/two"; b.remove(); const c = document.createElement("iframe");'
                 ' c.width = c.height = 100; c.src = "/script"; document.body.append(c); }, 300);</script>',
    '/script': box('#fff', '<div id=x>script did not run</div><script>x.textContent = "script ran"</script>'),
}

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def reply(self, body, *headers, status=200):
        b = body.encode()
        self.send_response(status)
        self.send_header('Content-Type', 'text/html;charset=utf-8')
        self.send_header('Content-Length', str(len(b)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(b)
    def do_GET(self):
        path, _, q = self.path.partition('?')
        q = urllib.parse.unquote(q)
        if path in PAGES:
            return self.reply(PAGES[path])
        if path == '/frame':
            return self.reply('<!doctype html>' + CSS + '<iframe src="%s" width=200 height=100></iframe>' % q)
        if path == '/xfo':
            return self.reply(box('#fff', 'framed'), ('X-Frame-Options', q))
        if path == '/csp':
            return self.reply(box('#fff', 'framed'), ('Content-Security-Policy', "default-src *; frame-ancestors " + q))
        if path == '/both':	# (the policy is what counts: HTML 7.6)
            return self.reply(box('#fff', 'framed'), ('Content-Security-Policy', 'frame-ancestors *'), ('X-Frame-Options', 'DENY'))
        if path == '/reach':
            here = os.path.dirname(os.path.abspath(__file__))
            return self.reply(open(here + '/reach.html').read().replace('// OTHER is', 'const OTHER = %r;\n// OTHER is' % q))
        if path == '/run':
            here = os.path.dirname(os.path.abspath(__file__))
            return self.reply(open(here + '/run.html').read().replace('// OTHER is', 'const OTHER = %r;\n// OTHER is' % q))
        if path in ('/runs', '/runscsp'):
            here = os.path.dirname(os.path.abspath(__file__))
            return self.reply(open(here + '/runs.html').read(), *([('Content-Security-Policy', "default-src * 'unsafe-inline'")] if path == '/runscsp' else []))
        if path == '/runsup':
            return self.reply('<!doctype html><script>parent.reached = 1</script>')
        if path == '/runs.js':
            return self.reply('said.push(%r)' % q)
        if path == '/setcookie':
            return self.reply(box('#fff', 'set'), ('Set-Cookie', 'c=1; Path=/'))
        if path == '/cookie':
            return self.reply(box('#fff', self.headers.get('Cookie') or 'none'))
        if path == '/hop':
            return self.reply('', ('Location', q), status=302)
        if path == '/nest':
            return self.reply('<!doctype html>' + CSS + '%s<iframe src="/nest?%d" width=200 height=100></iframe>' % (q, int(q) + 1))
        self.reply('no such page', status=404)
    def do_POST(self):
        n = int(self.headers.get('Content-Length', 0))
        self.reply(box('#fff', 'posted ' + self.rfile.read(n).decode()))

class S(http.server.ThreadingHTTPServer):
    address_family = __import__('socket').AF_INET
s = S(('127.0.0.1', 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
