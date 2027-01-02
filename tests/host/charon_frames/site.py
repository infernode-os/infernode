# site.py - what tests/host/charon_frames_test.sh frames: one server,
# two sites to a browser (127.0.0.1 and localhost).
import base64, hashlib, http.server, os, time, urllib.parse

CSS = '<style>html,body{margin:0}iframe{border:0;vertical-align:top}</style>'
def box(colour, more=''):
    return '<!doctype html><title>t</title>' + CSS + '<style>body{background:%s}</style>%s' % (colour, more)

# a page whose script, if it runs, says so to the page at the top
def says(name):
    return '<!doctype html><title>s</title><body><script>(parent.ran || top.ran).push(%r)</script>' % name

SUMMED = b'parent.ran.push("summed")'
ASKED = []	# how often /ask has been
POSTED = []	# what has been posted, and where

PAGES = {
    '/outer': '<!doctype html><title>outer</title>' + CSS + '<body style="padding:10px"><iframe src=/one width=100 height=100></iframe>'
              '<iframe srcdoc="<p>words of its own" width=100 height=100></iframe>',
    '/named': '<!doctype html><iframe src=/one></iframe><iframe name=sub></iframe><iframe name=close></iframe><iframe name=then></iframe>',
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
    def reply(self, body, *headers, status=200, type='text/html;charset=utf-8'):
        b = body.encode()
        self.send_response(status)
        self.send_header('Content-Type', type)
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
        if path == '/ask':
            ASKED.append(q)
            return self.reply(box('#fff', 'asked'))
        if path == '/asked':
            return self.reply(str(len(ASKED)), type='text/plain')
        if path == '/frame':
            return self.reply('<!doctype html>' + CSS + '<iframe src="%s" width=200 height=100></iframe>' % q)
        if path == '/xfo':
            return self.reply(box('#fff', 'framed'), ('X-Frame-Options', q))
        if path == '/xfo404':
            return self.reply(box('#fff', 'framed'), ('X-Frame-Options', 'DENY'), status=404)
        if path == '/csp':
            return self.reply(box('#fff', 'framed'), ('Content-Security-Policy', "default-src *; frame-ancestors " + q))
        if path == '/both':	# (the policy is what counts: HTML 7.6)
            return self.reply(box('#fff', 'framed'), ('Content-Security-Policy', 'frame-ancestors *'), ('X-Frame-Options', 'DENY'))
        if path == '/reach':
            here = os.path.dirname(os.path.abspath(__file__))
            return self.reply(open(here + '/reach.html').read().replace('// OTHER is', 'const OTHER = %r;\n// OTHER is' % q))
        if path in ('/objects', '/objectscsp'):
            here = os.path.dirname(os.path.abspath(__file__))
            return self.reply(open(here + '/objects.html').read().replace('// OTHER is', 'const OTHER = %r, ASKED = %r;\n// OTHER is' % (q, str(len(ASKED)))),
                              *([('Content-Security-Policy', "object-src 'self'")] if path == '/objectscsp' else []))
        if path == '/drawn.svg':
            return self.reply('<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40"><rect width="80" height="40" fill="#0f0"/></svg>', type='image/svg+xml')
        if path == '/own':
            here = os.path.dirname(os.path.abspath(__file__))
            return self.reply(open(here + '/own.html').read().replace('// OTHER is', 'const OTHER = %r;\n// OTHER is' % q))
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
        if path == '/guard':
            here = os.path.dirname(os.path.abspath(__file__))
            return self.reply(open(here + '/guard.html').read().replace('// OTHER is', 'const OTHER = %r;\n// OTHER is' % q))
        if path == '/says':
            return self.reply(says(q))
        if path == '/policy':
            if q == 'meta':
                return self.reply('<!doctype html><meta http-equiv=Content-Security-Policy content="script-src \'none\'">' + says(q))
            return self.reply(says(q), ('Content-Security-Policy' + ('-Report-Only' if q == 'report' else ''),
                {'sandbox': 'sandbox allow-same-origin', 'self': "script-src 'self'", 'report': "script-src 'none'"}[q]))
        if path == '/missing':
            if q == 'meta':
                return self.reply('<!doctype html><meta http-equiv=Content-Security-Policy content="default-src \'none\'">' + says(q), status=404)
            return self.reply(says(q), ('Content-Security-Policy', "default-src 'self'"), status=404)
        if path == '/summed':
            return self.reply('<!doctype html><title>i</title><script src=/summed.js integrity="sha256-%s"></script>' %
                              base64.b64encode(hashlib.sha256(SUMMED if q == 'good' else b'another').digest()).decode())
        if path == '/summed.js':
            return self.reply(SUMMED.decode(), type='text/javascript')
        if path == '/inner':
            return self.reply('<!doctype html><title>i</title><body><div id=d></div><script>parent.ran.push("first");'
                              'd.innerHTML = "<script>parent.ran.push(\\"made\\")<\\/script>"</script><script>parent.ran.push("second")</script>')
        if path == '/adds':	# (a policy its own script puts in it, and what is after)
            how = {'write': 'document.write("<meta http-equiv=Content-Security-Policy content=\\"script-src none\\">")',
                   'append': 'const m = document.createElement("meta"); m.httpEquiv = "Content-Security-Policy"; m.content = "script-src none"; document.head.append(m)',
                   'gone': 'const m = document.createElement("meta"); m.httpEquiv = "Content-Security-Policy"; m.content = "script-src none"; document.head.append(m); m.remove()'}[q]
            return self.reply('<!doctype html><head><script>parent.ran.push("first"); setTimeout("parent.ran.push(\\"string\\")", 0);' + how + '</script></head>'
                              '<body><script>parent.ran.push("second")</script><p id=d onclick="parent.ran.push(\'handler\')">d</p>')
        if path == '/attached':
            return self.reply('<!doctype html><title>a</title><script>parent.ran.push("attached")</script>', ('Content-Disposition', q))
        if path == '/noscript':
            return self.reply('<!doctype html><div id=d></div><script>d.innerHTML = "<noscript><b id=in>x</b></noscript>"; parent.ran.push(document.getElementById("in") ? "markup" : "words")</script>')
        if path == '/moves':
            return self.reply('<!doctype html><form id=g action=/one target=_self></form><script>parent.ran.push("moves"); g.submit(); top.location = "/one"</script>')
        if path == '/holds':
            return self.reply('<!doctype html><title>h</title><iframe src="%s"></iframe>' % q)
        if path == '/leaves':
            return self.reply('<!doctype html><title>l</title><body><script>parent.ran.push("leaving"); location.href = %r</script>'
                              '<script src="/slow.js"></script><script>parent.ran.push("late")</script>' % q)
        if path == '/slow.js':
            time.sleep(1)
            return self.reply('parent.ran.push("slow")', type='text/javascript')
        if path == '/strict':
            return self.reply('<!doctype html><title>s</title><iframe srcdoc="<script>top.ran.push(1)</script>"></iframe><script>parent.ran.push(2)</script>',
                              ('Content-Security-Policy', "script-src 'nonce-x'"))
        if path == '/typed':
            return self.reply(says('typed'), type=q)
        if path == '/badscript':
            return self.reply('<!doctype html><title>b</title><script src="/bad.js?%s"></script>' % q)
        if path == '/bad.js':
            return self.reply('parent.ran.push("bad")', *([('X-Content-Type-Options', 'nosniff')] if q == 'nosniff' else []), type='text/plain' if q == 'nosniff' else q)
        if path == '/again':
            return self.reply('<!doctype html><title>a</title><script>parent.ran.push(1); location.href = "/again?%d"</script>' % (int(q) + 1))
        if path == '/gated':
            here = os.path.dirname(os.path.abspath(__file__))
            return self.reply(open(here + '/gated.html').read())
        if path == '/strictpage':	# (however its words are framed: q is what the policy says besides its nonce)
            return self.reply('<!doctype html><title>s</title><p id=p>waiting</p><iframe srcdoc="<script>parent.ran = 1</script><img src=x onerror=parent.ran=2>"></iframe>'
                              '<iframe src="javascript:window.ran=3"></iframe><iframe id=b></iframe><iframe id=w></iframe>'
                              '<script nonce=x>b.src = URL.createObjectURL(new Blob(["<script>parent.ran = 4</" + "script>"], {type: "text/html"}));'
                              'w.contentDocument.write("<script>parent.ran = 5</" + "script><script src=/ran.js></" + "script>"); w.contentDocument.close();'
                              'onload = () => setTimeout(() => { p.textContent = window.ran ? "a frame\'s script ran: " + ran : "no frame\'s script ran"; }, 700)</script>',
                              ('Content-Security-Policy', "script-src 'nonce-x' " + q))
        if path == '/ran.js':
            return self.reply('parent.ran = 6', type='text/javascript')
        if path == '/boxed':
            return self.reply('<!doctype html><title>b</title><p id=p>waiting</p><iframe srcdoc="<script>parent.p.textContent = parent.mine</script>"></iframe><script>var mine = "both ran"</script>',
                              ('Content-Security-Policy', 'sandbox ' + q))
        if path == '/posts':
            return self.reply('\n'.join(p for p in POSTED if p != '/post a=1') or 'none')	# (that one is a person's, before)
        if path == '/alone':
            return self.reply('<!doctype html><title>a</title><iframe src=/aloneframe></iframe>')
        if path == '/aloneframe':
            return self.reply('<!doctype html><p id=p>not run</p><script>p.textContent = "ran"</script>')
        if path == '/hears':	# (what a person does in a frame, its scripts are told)
            return self.reply(CSS + '<iframe src=/heard width=300 height=200></iframe><script>1</script>')
        if path == '/heard':
            return self.reply(CSS + '<p id=out>-</p><a id=go href=/one>go</a> <a id=stay href=/two>stay</a><form action=/one><input id=t name=t><input type=submit id=s value=s></form><script>'
                              'const say = (e) => out.textContent += e.type + ":" + e.target.id + " ";'
                              'for (const i of [go, stay, t, s]) { i.onclick = say; i.onmousedown = say; }'
                              'stay.addEventListener("click", (e) => e.preventDefault()); t.oninput = (e) => out.textContent += "input:" + t.value + " ";'
                              'document.querySelector("form").onsubmit = (e) => { out.textContent += "submit:" + t.value; e.preventDefault() }</script>')
        if path == '/ends':
            return self.reply('<!doctype html><title>e</title><p id=p>waiting</p><iframe src=/spins></iframe><script>setTimeout(() => { p.textContent = "went on" }, 100)</script>')
        if path == '/spins':
            return self.reply('<!doctype html><script>parent.began = 1; for (;;);</script>')
        if path == '/setcookie':
            return self.reply(box('#fff', 'set'), ('Set-Cookie', 'c=1; Path=/'))
        if path == '/cookie':
            return self.reply(box('#fff', self.headers.get('Cookie') or 'none'))
        if path == '/mod/a.js':
            return self.reply('import {b} from "./b.js"; self.saw = b + (typeof mine) + (this === undefined); self.own = 5; export const url = import.meta.url;', type='text/javascript')
        if path == '/mod/b.js':
            return self.reply('self.bs = (self.bs || 0) + 1; export const b = "b";', type='text/javascript')
        if path == '/mod/says.js':	# (its imports are by its own address, however it makes them)
            return self.reply('eval("import(\\"./b.js\\")").then((m) => { self.evald = m.b; }); setTimeout("import(\\"./b.js\\").then((m) => { timed = m.b; })", 0);'
                              'Function("return import(\\"./b.js\\")")().then((m) => { made = m.b; });', type='text/javascript')
        if path == '/nothing':	# (no page: what is shown stays)
            return self.reply('', status=204)
        if path == '/hop':
            return self.reply('', ('Location', q), status=302)
        if path == '/nest':
            return self.reply('<!doctype html>' + CSS + '%s<iframe src="/nest?%d" width=200 height=100></iframe>' % (q, int(q) + 1))
        self.reply('no such page', status=404)
    def do_POST(self):
        n = int(self.headers.get('Content-Length', 0))
        body = self.rfile.read(n).decode()
        POSTED.append(self.path + ' ' + body)
        self.reply(box('#fff', 'posted ' + body))
    do_PUT = do_POST

class S(http.server.ThreadingHTTPServer):
    address_family = __import__('socket').AF_INET
s = S(('127.0.0.1', 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
