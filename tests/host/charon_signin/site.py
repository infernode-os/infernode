#!/usr/bin/env python3
"""Sign-in pages for charon_signin_test.sh.  Every request that sends a
form is written to the log given: "POST path body" or "GET path?query".

    site.py port log [cert key]     (with a certificate, over TLS)
"""
import sys, ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = sys.argv[2]
PORT = int(sys.argv[1])

def page(title, body):
    return ('<!doctype html><meta charset=utf-8><title>%s</title>%s' % (title, body)).encode()

LOGIN = '<form method=post action=/post><input name=user><input type=password name=pass><input type=submit name=go value=Sign></form>'
PAGES = {
    '/login': page('login', LOGIN),
    '/loginget': page('loginget', '<form method=get action=/find><input name=user><input type=password name=pass></form>'),
    '/other': page('other', '<form method=post action=https://localhost:%d/post><input name=user><input type=password name=pass></form>' % PORT),
    '/buttons': page('buttons', '<form method=post action=/post><input name=user><input type=password name=pass>'
        '<input type=submit name=ok value=Sign>'
        '<input type=submit name=get value=Get formmethod=get>'
        '<input type=submit name=away value=Away formaction=https://localhost:%d/post>'
        '<input type=submit name=plain value=Plain formaction=http://127.0.0.1:%d/post></form>' % (PORT, PORT)),
    # a page of another host that says it is this one's
    '/base': page('base', '<base href="https://127.0.0.1:%d/"><form method=post action=/post><input name=user><input type=password name=pass><input type=submit name=go value=Sign></form>' % PORT),
    '/otherport': page('otherport', '<form method=post action=https://127.0.0.1:%d/post><input name=user><input type=password name=pass></form>' % (PORT + 1)),
    # a sign-in form with the page's own show-password button
    '/toggle': page('toggle', '<form method=post action=/post><input name=user><input type=password id=pw name=pass>'
        '<button type=button name=eye onclick="var p=document.getElementById(\'pw\');p.type=(p.type==\'password\'?\'text\':\'password\')">show</button>'
        '<input type=submit name=go value=Sign></form>'),
    # one whose show-password button puts a new text field in the old
    # one's place
    '/swap': page('swap', '<form method=post action=/post><input name=user><input type=password id=pw name=pass>'
        '<button type=button name=eye onclick="var p=document.getElementById(\'pw\');var t=document.createElement(\'input\');'
        't.type=\'text\';t.name=\'shown\';t.value=p.value;p.parentNode.insertBefore(t,p)">show</button>'
        '<input type=submit name=go value=Sign></form>'),
    # a sign-in page that leaves in two seconds for one whose node of
    # the password field's number is a select
    '/leave': page('leave', '<meta http-equiv=refresh content="2;url=/select">' + LOGIN),
    '/select': page('select', '<meta name=generator content=none><form method=post action=/post><input name=user><select name=pick><option>a<option>b</select><input type=submit name=go value=Sign></form>'),
    '/two': page('two',
 '<form method=post action=/post><input name=user><input type=password name=pass><input type=password name=again></form>'),
}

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
        p = self.path.split('?')[0]
        if '?' in self.path:
            self.note('GET ' + self.path)
        if p in PAGES:
            self.send(PAGES[p])
        else:
            self.send(page('got', '<p>got'))

    def do_POST(self):
        n = int(self.headers.get('Content-Length', '0'))
        body = self.rfile.read(n).decode('utf-8', 'replace')
        self.note('POST ' + self.path + ' ' + body)
        self.send(page('posted', '<p>posted'))

srv = ThreadingHTTPServer(('127.0.0.1', PORT), H)
if len(sys.argv) > 4:
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(sys.argv[3], sys.argv[4])
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
