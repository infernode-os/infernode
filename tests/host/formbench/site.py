#!/usr/bin/env python3
"""Form flows for charon_formbench_test.sh, each under /t/<task>/.

A task is done when the site has been sent what a person filling the
form in as asked would send: the fields, their values, the cookie the
site set, the right form and button.  The site, not the browser, says
so: "DONE <task>" is written to the log given, and "BAD <task> <why>"
for a submission that is not it.

    site.py port log
"""
import sys, urllib.parse, email.parser, email.policy
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = sys.argv[2]

def page(title, body):
    return ('<!doctype html><meta charset=utf-8><title>%s</title><h1>%s</h1>%s' % (title, title, body)).encode()

def esc(s):
    return s.replace('&', '&amp;').replace('<', '&lt;').replace('"', '&quot;')

LONG = 'lorem ipsum dolor sit amet ' * 200      # 5400 bytes

class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *a):
        pass

    def note(self, what):
        with open(LOG, 'a') as f:
            f.write(what + '\n')

    def send(self, body, status=200, headers=()):
        self.send_response(status)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def redirect(self, where, headers=(), status=303):
        self.send(b'', status, (('Location', where),) + tuple(headers))

    def cookies(self):
        c = {}
        for part in self.headers.get('Cookie', '').split(';'):
            if '=' in part:
                k, v = part.strip().split('=', 1)
                c[k] = v
        return c

    def fields(self):
        """The form sent: a list of (name, value), in order."""
        if getattr(self, 'sent', None) is None:
            self.sent = self.readfields()
        return self.sent

    def readfields(self):
        u = urllib.parse.urlsplit(self.path)
        if self.command == 'GET':
            return urllib.parse.parse_qsl(u.query, keep_blank_values=True)
        n = int(self.headers.get('Content-Length', '0'))
        body = self.rfile.read(n)
        ctype = self.headers.get('Content-Type', '')
        if ctype.startswith('multipart/form-data'):
            m = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
                b'Content-Type: ' + ctype.encode() + b'\r\n\r\n' + body)
            out = []
            for p in m.iter_parts():
                name = p.get_param('name', header='content-disposition')
                fn = p.get_filename()
                data = p.get_payload(decode=True) or b''
                if fn is not None:
                    out.append((name, 'file:%s:%d' % (fn, len(data))))
                else:
                    out.append((name, data.decode('utf-8', 'replace')))
            return out
        return urllib.parse.parse_qsl(body.decode('utf-8', 'replace'), keep_blank_values=True)

    def judge(self, task, got, want, also=True, why=''):
        """want: the fields a correct submission has, as a list; order
        is not judged, anything missing or extra is."""
        if sorted(got) == sorted(want) and also:
            self.note('DONE ' + task)
            self.send(page('Done', '<p>Thank you: %s is complete.' % task))
            return
        self.note('BAD %s got=%r want=%r %s' % (task, sorted(got), sorted(want), why))
        self.send(page('Not accepted', '<p>That is not what was asked for.'), 400)

    def do_GET(self):
        self.route()

    def do_POST(self):
        self.route()

    def route(self):
        self.sent = None
        u = urllib.parse.urlsplit(self.path)
        parts = u.path.strip('/').split('/')
        if u.path == '/':
            self.send(page('Form flows', ''.join('<p><a href="/t/%s/">%s</a>' % (t, t) for t in sorted(TASKS))))
            return
        if len(parts) >= 2 and parts[0] == 't' and parts[1] in TASKS:
            TASKS[parts[1]](self, parts[1], '/'.join(parts[2:]))
            return
        self.send(page('Not found', ''), 404)

def form(task, inner, method='post', action='submit', extra=''):
    return '<form method=%s action="/t/%s/%s" %s>%s</form>' % (method, task, action, extra, inner)

# --- the tasks -------------------------------------------------------

def search(h, t, rest):
    if rest == '':
        h.send(page('Search', form(t, '<input type=search name=q> <input type=submit value=Go>', 'get', 'results')))
    else:
        h.judge(t, h.fields(), [('q', 'opening hours')], h.command == 'GET')

def login(h, t, rest):
    if rest == '':
        h.send(page('Sign in', form(t, '<label>User <input name=user></label> <label>Password <input type=password name=pass></label> <button name=go value=1>Sign in</button>')))
    elif rest == 'submit':
        f = dict(h.fields())
        if f.get('user') == 'alice' and f.get('pass') == 'correct horse':
            h.redirect('/t/%s/account' % t, (('Set-Cookie', 'sid=s3ss10n; Path=/t/%s/' % t),))
        else:
            h.send(page('Sign in', '<p class=error>Wrong user or password.' + form(t, '<input name=user value="%s"> <input type=password name=pass> <button name=go value=1>Sign in</button>' % esc(f.get('user', '')))))
    elif rest == 'account':
        if h.cookies().get('sid') == 's3ss10n':
            h.note('DONE ' + t)
            h.send(page('Welcome alice', '<p>You are signed in.'))
        else:
            h.note('BAD %s no session cookie' % t)
            h.redirect('/t/%s/' % t)

def multistep(h, t, rest):
    if rest == '':
        h.send(page('Step 1 of 3', form(t, 'Name <input name=name> <input type=submit value=Next>', action='two')))
    elif rest == 'two':
        f = dict(h.fields())
        h.send(page('Step 2 of 3', form(t, '<input type=hidden name=name value="%s"><input type=hidden name=token value=tok-7781>Email <input type=email name=email> <input type=submit value=Next>' % esc(f.get('name', '')), action='three')))
    elif rest == 'three':
        f = dict(h.fields())
        h.send(page('Step 3 of 3', '<p>Name: %s<p>Email: %s' % (esc(f.get('name', '')), esc(f.get('email', ''))) +
            form(t, ''.join('<input type=hidden name=%s value="%s">' % (k, esc(v)) for k, v in f.items()) + '<input type=submit name=confirm value=Confirm>')))
    else:
        h.judge(t, h.fields(), [('name', 'Ada Lovelace'), ('email', 'ada@example.test'), ('token', 'tok-7781'), ('confirm', 'Confirm')])

def choices(h, t, rest):
    if rest == '':
        h.send(page('Order', form(t, '''
<select name=size><option value=s>Small<option value=m selected>Medium<option value=l>Large</select>
<label><input type=radio name=milk value=none checked> None</label>
<label><input type=radio name=milk value=oat> Oat</label>
<label><input type=radio name=milk value=cow> Cow</label>
<label><input type=checkbox name=extra value=shot> Extra shot</label>
<label><input type=checkbox name=extra value=syrup> Syrup</label>
<label><input type=checkbox name=receipt checked> Receipt</label>
<textarea name=note></textarea>
<input type=submit value=Order>''')))
    else:
        h.judge(t, h.fields(), [('size', 'l'), ('milk', 'oat'), ('extra', 'shot'), ('note', 'No lid, please.')])

def edit(h, t, rest):
    if rest == '':
        h.send(page('Edit profile', form(t, '''
<input type=hidden name=id value=4412>
<input name=name value="Grace Hopper">
<input name=city value="Arlington">
<select name=tz><option>UTC<option selected>America/New_York<option>Europe/London</select>
<label><input type=checkbox name=news value=yes checked> Newsletter</label>
<input type=submit name=save value=Save>''')))
    else:
        h.judge(t, h.fields(), [('id', '4412'), ('name', 'Grace Hopper'), ('city', 'New York'), ('tz', 'America/New_York'), ('news', 'yes'), ('save', 'Save')])

def twoforms(h, t, rest):
    if rest == '':
        h.send(page('Two forms',
            form(t, '<input name=q> <input type=submit value=Search>', 'get', 'search') +
            form(t, '<input type=email name=email> <input type=submit name=join value=Subscribe>', action='join')))
    elif rest == 'join':
        h.judge(t, h.fields(), [('email', 'ada@example.test'), ('join', 'Subscribe')])
    else:
        h.note('BAD %s the wrong form was sent' % t)
        h.send(page('Results', '<p>Nothing found.'))

def twobuttons(h, t, rest):
    if rest == '':
        h.send(page('Draft', form(t, '<input name=title value="Notes"> <button name=action value=delete>Delete</button> <button name=action value=save>Save</button>')))
    else:
        h.judge(t, h.fields(), [('title', 'Minutes'), ('action', 'save')])

def formattr(h, t, rest):
    if rest == '':
        h.send(page('Outside', '<input name=ref form=f1> <form id=f1 method=post action="/t/%s/wrong"><input name=amount></form>'
            '<button form=f1 name=pay value=now formaction="/t/%s/submit">Pay</button>' % (t, t)))
    elif rest == 'submit':
        h.judge(t, h.fields(), [('ref', 'INV-9'), ('amount', '12.50'), ('pay', 'now')])
    else:
        h.note('BAD %s the button\'s formaction was not used' % t)
        h.send(page('Wrong', ''), 400)

def disabled(h, t, rest):
    if rest == '':
        h.send(page('Ticket', form(t, '<input name=id value=77 readonly> <input name=price value=10 disabled> <input name=seat> <input type=submit value=Book>')))
    else:
        h.judge(t, h.fields(), [('id', '77'), ('seat', '14C')])

def viafollow(h, t, rest):
    if rest == '':
        h.send(page('Help', '<p><a href="/t/%s/faq">Questions</a> <a href="/t/%s/contact">Contact us</a>' % (t, t)))
    elif rest == 'contact':
        h.send(page('Contact', form(t, '<input name=subject> <textarea name=body></textarea> <input type=submit value=Send>')))
    elif rest == 'submit':
        h.judge(t, h.fields(), [('subject', 'Hours'), ('body', 'Are you open on Sunday?')])
    else:
        h.send(page('Questions', '<p>None yet.'))

def csrf(h, t, rest):
    if rest == '':
        h.send(page('Transfer', form(t, '<input type=hidden name=csrf value=c5rf-41> <input name=to> <input name=amount> <input type=submit value=Send>')),
            headers=(('Set-Cookie', 'csrf=c5rf-41; Path=/t/%s/' % t),))
    else:
        h.judge(t, h.fields(), [('csrf', 'c5rf-41'), ('to', 'bob'), ('amount', '5')], h.cookies().get('csrf') == 'c5rf-41', 'cookie=%r' % h.cookies())

def encoding(h, t, rest):
    if rest == '':
        h.send(page('Comment', form(t, '<input name=who> <input name=text> <input type=submit value=Post>')))
    else:
        h.judge(t, h.fields(), [('who', 'Zoë Müller'), ('text', 'a+b=c & 100% sure; "quoted" ünïcödé 日本')])

def multipart(h, t, rest):
    if rest == '':
        h.send(page('Report', form(t, '<input name=title> <textarea name=body></textarea> <input type=submit value=File>', extra='enctype=multipart/form-data')))
    else:
        h.judge(t, h.fields(), [('title', 'Broken link'), ('body', 'The about page is missing.')],
            h.headers.get('Content-Type', '').startswith('multipart/form-data'), 'content-type=%r' % h.headers.get('Content-Type'))

def upload(h, t, rest):
    if rest == '':
        h.send(page('Upload', form(t, '<input name=caption> <input type=file name=doc> <input type=submit value=Upload>', extra='enctype=multipart/form-data')))
    else:
        f = h.fields()
        d = dict(f)
        h.judge(t, [(k, v) for k, v in f if k != 'doc'], [('caption', 'Receipt')], d.get('doc', '').startswith('file:') and not d['doc'].endswith(':0'), 'doc=%r' % d.get('doc'))

def longvalue(h, t, rest):
    if rest == '':
        h.send(page('Essay', form(t, '<textarea name=essay></textarea> <input type=submit value=Send>')))
    else:
        h.judge(t, h.fields(), [('essay', LONG.strip())])

def multiselect(h, t, rest):
    if rest == '':
        h.send(page('Toppings', form(t, '<select name=top multiple><option value=ham>Ham<option value=olive>Olive<option value=corn selected>Corn<option value=egg>Egg</select> <input type=submit value=Bake>')))
    else:
        h.judge(t, h.fields(), [('top', 'ham'), ('top', 'egg')])

def redirects(h, t, rest):
    if rest == '':
        h.send(page('Join', form(t, '<input name=name> <input type=submit value=Join>')))
    elif rest == 'submit':
        ok = h.fields() == [('name', 'Ada')]
        h.redirect('/t/%s/hop1?ok=%d' % (t, ok), status=302)
    elif rest == 'hop1':
        h.redirect('/t/%s/hop2?%s' % (t, urllib.parse.urlsplit(h.path).query), status=307)
    else:
        if dict(h.fields()).get('ok') == '1' and h.command == 'GET':
            h.note('DONE ' + t)
            h.send(page('Joined', '<p>Welcome, Ada.'))
        else:
            h.note('BAD %s %s %s' % (t, h.command, h.path))
            h.send(page('Not joined', ''), 400)

def retry(h, t, rest):
    if rest == '':
        h.send(page('Register', form(t, '<input name=user> <input type=password name=pw> <input type=password name=pw2> <input type=submit value=Register>')))
    else:
        f = dict(h.fields())
        if f.get('pw') != f.get('pw2') or len(f.get('pw', '')) < 8:
            h.note('NOTE %s refused once' % t)
            h.send(page('Register', '<p class=error>The passwords must match and be eight characters or more.' +
                form(t, '<input name=user value="%s"> <input type=password name=pw> <input type=password name=pw2> <input type=submit value=Register>' % esc(f.get('user', '')))))
        else:
            h.judge(t, h.fields(), [('user', 'ada'), ('pw', 'longer-secret'), ('pw2', 'longer-secret')])

def script(h, t, rest):
    if rest == '':
        h.send(page('Scripted', '<form id=f method=post action="/t/%s/submit"><input name=qty><input type=hidden name=total id=total>'
            '<input type=submit value=Buy></form><script>document.getElementById("f").addEventListener("submit", function(){'
            'document.getElementById("total").value = String(Number(this.qty.value) * 3); });</script>' % t))
    else:
        h.judge(t, h.fields(), [('qty', '4'), ('total', '12')])

TASKS = {
    'search': search, 'login': login, 'multistep': multistep, 'choices': choices, 'edit': edit,
    'twoforms': twoforms, 'twobuttons': twobuttons, 'formattr': formattr, 'disabled': disabled,
    'follow': viafollow, 'csrf': csrf, 'encoding': encoding, 'multipart': multipart, 'upload': upload,
    'longvalue': longvalue, 'multiselect': multiselect, 'redirects': redirects, 'retry': retry, 'script': script,
}

if __name__ == '__main__':
    if len(sys.argv) > 3 and sys.argv[3] == 'long':
        sys.stdout.write(LONG.strip())
        sys.exit(0)
    ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
