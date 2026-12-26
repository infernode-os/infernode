#!/usr/bin/env python3
"""wptrun.py - run web-platform-tests reftests in Charon.

    tools/ref/wptrun.py [-j N] [-o outdir] [--chromium] wptroot path...

Each path (a directory or file under wptroot) is searched for reftests:
pages with <link rel=match href=...> (or rel=mismatch).  The test and its
reference are both rendered by Charon's engine at 800x600, as WPT does,
and compared pixel for pixel, within the test's <meta name=fuzzy>
allowance.  A test that needs script to reach its final state (class
reftest-wait, or any <script> but testharness) is loaded as a browser
session with its scripts run, and painted once its root has no class
reftest-wait (or after 3 s).  WPTJS=0 renders them without scripts and
reports them as needs-js, counted apart: a pass then would be luck.

The pages are served over HTTP from wptroot by a server this script
starts, so absolute paths in tests (/fonts/ahem.css, /css/support/...)
resolve as they do in WPT; Charon fetches through webfs.

--chromium also renders each failing test in headless Chromium, for the
triage page: test as Charon, reference as Charon, test as Chromium.

Results: outdir/results.txt (one "status path" line per test),
outdir/summary.txt (per directory), and outdir/index.html, a page of the
failures side by side.
"""
import argparse, html, os, re, shutil, subprocess, sys, threading, time
import functools, http.server, socketserver, urllib.parse, uuid
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import p9img

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
W, H = 800, 600
WPTROOT = None

LINKRE = re.compile(r'<(?:\w+:)?link\b[^>]*>', re.I)	# (<html:link> in an SVG file)
ATTR = lambda name: re.compile(r'\b' + name + r'\s*=\s*("([^"]*)"|\'([^\']*)\'|([^\s>]+))', re.I)
RELRE, HREFRE, NAMERE, CONTENTRE = ATTR('rel'), ATTR('href'), ATTR('name'), ATTR('content')
METARE = re.compile(r'<(?:\w+:)?meta\b[^>]*>', re.I)
SCRIPTRE = re.compile(r'<script\b([^>]*)>', re.I)
# an event handler in an attribute (<body onload=...>) is a script too
HANDLERRE = re.compile(r'<[a-zA-Z][^>]*\son[a-z]+\s*=', re.I)


def attr(rx, tag):
    m = rx.search(tag)
    if not m:
        return None
    return next(g for g in m.groups()[1:] if g is not None)


# another page beside this one: href against the path of the page, its
# query left as it is
def beside(path, href):
    href, q, query = href.partition('?')
    d = os.path.dirname(path)
    if href.startswith('/'):
        d, href = WPTROOT, href[1:]
    return os.path.normpath(os.path.join(d, href)) + q + query


def variants(path):
    """The queries <meta name=variant content="?..."> has a test asked
    for with, each a test of its own; [''] where it says none."""
    src = open(path, encoding='utf-8', errors='replace').read()
    if 'variant' not in src:
        return ['']
    return [html.unescape(attr(CONTENTRE, t) or '') for t in METARE.findall(src)
            if (attr(NAMERE, t) or '').lower() == 'variant'] or ['']


def iscrash(path):
    """A crash test, as WPT has it: one that passes if it is shown."""
    return '/crashtests/' in path or re.search(r'-crash(\.\w+)*\.\w+$', path) is not None


def parse(path):
    """(refs, fuzzy, needsjs): refs is [(kind, absolute path)]."""
    try:
        src = open(path, encoding='utf-8', errors='replace').read()
    except OSError:
        return [], None, False
    refs = []
    for tag in LINKRE.findall(src):
        rel = (attr(RELRE, tag) or '').lower()
        if rel in ('match', 'mismatch'):
            href = attr(HREFRE, tag)
            if href:
                # a URL's surrounding blanks are not part of it, and
                # about:blank is a page with nothing on it
                href = href.split('#')[0].strip()
                if href == 'about:blank':
                    refs.append((rel, os.path.join(WPTROOT, 'css/reference/blank.html')))
                else:
                    refs.append((rel, beside(path, href)))
    fuzzy = None
    for tag in METARE.findall(src):
        if (attr(NAMERE, tag) or '').lower() == 'fuzzy':
            fuzzy = attr(CONTENTRE, tag)
    needsjs = 'reftest-wait' in src or 'test-wait' in src or HANDLERRE.search(src) is not None
    # (scripts on, as a browser has them, where the page asks)
    needsjs = needsjs or '(scripting' in src or '<noscript' in src
    for a in SCRIPTRE.findall(src):
        if 'testharness' not in a and 'reftest-wait' not in a:
            needsjs = True
    return refs, fuzzy, needsjs


def fuzzyrange(spec):
    """(maxdiff range, totalpixels range) from a fuzzy meta."""
    md, tp = (0, 0), (0, 0)
    if not spec:
        return md, tp
    if ':' in spec.split(';')[0] and '=' not in spec.split(';')[0].split(':')[0]:
        spec = spec.split(':', 1)[1]	# "ref.html:..." applies to that ref; good enough
    parts = [p.strip() for p in spec.split(';') if p.strip()]

    def rng(s):
        s = s.split('=', 1)[-1]
        if '-' in s:
            a, b = s.split('-', 1)
            return int(a or 0), int(b)
        return int(s), int(s)
    for i, p in enumerate(parts):
        if p.startswith('maxDifference') or (i == 0 and '=' not in p):
            md = rng(p)
        elif p.startswith('totalPixels') or (i == 1 and '=' not in p):
            tp = rng(p)
    return md, tp


def pageranges(path, ref):
    """The pages of a print test, and of its reference, that are compared:
    <meta name=reftest-pages content="[ref:]1,3-4">, as WPT has it (with
    no name, the test's own); None: all."""
    src = open(path, encoding='utf-8', errors='replace').read()
    r = [None, None]
    for tag in METARE.findall(src):
        if (attr(NAMERE, tag) or '').lower() != 'reftest-pages':
            continue
        c = attr(CONTENTRE, tag) or ''
        which = 0
        if ':' in c:
            name, c = c.rsplit(':', 1)
            if ref.endswith(name):
                which = 1
            elif not path.endswith(name):
                continue
        out = set()
        for p in c.split(','):
            lo, dash, hi = p.strip().partition('-')
            out.update(range(int(lo or 1), int(hi or (1000 if dash else lo)) + 1))
        r[which] = out
    return r


def comparepages(a, b, fuzzy, wa, wb):
    """compare, a page at a time."""
    if wa:
        a = [p for i, p in enumerate(a) if i + 1 in wa]
    if wb:
        b = [p for i, p in enumerate(b) if i + 1 in wb]
    if len(a) != len(b):
        return False, 255, -1
    ok, mx, n = True, 0, 0
    for p, q in zip(a, b):
        o, m, k = compare(p, q, fuzzy)
        if k < 0:
            return False, 255, -1
        ok, mx, n = ok and o, max(mx, m), n + k
    return ok, mx, n


def compare(a, b, fuzzy):
    """(ok, maxdiff, npixels)."""
    if isinstance(a, list):
        return comparepages(a, b, fuzzy, None, None)
    if a.shape != b.shape:
        return False, 255, -1
    d = np.abs(a.astype(np.int16) - b.astype(np.int16)).max(axis=2)
    n = int((d > 0).sum())
    mx = int(d.max())
    (mdlo, mdhi), (tplo, tphi) = fuzzyrange(fuzzy)
    if n == 0:
        return True, 0, 0
    return mdlo <= mx <= mdhi and tplo <= n <= tphi, mx, n


# A page with a script is loaded with its scripts run (a browser
# session, as Charon shows it), and its test judged by its pixels like
# any other; WPTJS=0 leaves them out as needs-js
SCRIPTS = os.environ.get('WPTJS', '1') != '0'
SCRIPTED = set()


def findtests(root, paths):
    tests = []
    for p in paths:
        p = os.path.join(root, p)
        files = [p] if os.path.isfile(p) else [
            os.path.join(d, f) for d, _, fs in os.walk(p) for f in fs]
        for f in sorted(files):
            if not re.search(r'\.(html?|xht|xhtml|svg|xml)$', f):
                continue
            if '/support/' in f or '/reference/' in f or re.search(r'-(ref|notref)\.\w+$', f):
                continue
            refs, fuzzy, js = parse(f)
            if refs:
                for v in variants(f):	# (its references are asked for the same way)
                    tests.append((f + v, [(k, r if '?' in r else r + v) for k, r in refs], fuzzy, js))
            elif iscrash(f):
                tests.append((f, [], None, js))
    return tests


PRINT = '#print'


def isprint(t):
    return re.search(r'-print(\.\w+)*\.\w+$', t.split('?')[0]) is not None


def onhost(f):
    """The file a page is: less its query, and the mark of one printed."""
    return f.split('#print')[0].split('?')[0]


# WPT's runner tells a reftest-wait page it has been drawn with a
# TestRendered event at its root, once loaded and painted (the test may
# then change it and take the class off); pages that wait for it are
# given it the same way.  It bubbles, as wptrunner's test-wait.js has
# it, so a listener on the document hears it (has-display-none-checked)
RENDERED = (b'<script>/*<![CDATA[*/addEventListener("load", function () {'
            b' setTimeout(function () { var r = document.documentElement;'
            b' if (r.classList.contains("reftest-wait")) r.dispatchEvent(new Event("TestRendered", {bubbles: true})); }, 0); });'
            b'/*]]>*/</script>')


def testrendered(body):
    i = body.rfind(b'</html>')
    if i < 0:
        return body + RENDERED
    return body[:i] + RENDERED + body[i:]


# wptserve's ports: the pages are served on the first, the second is
# another origin (ports[http][1], for cross-origin requests)
PORTS = []
# and another host's: a second address of this machine, where it has one
# (Linux answers all of 127/8)
OTHERHOST = ['127.0.0.1']


# wptserve's {{...}} templates in a .sub. file: the request's location,
# the hosts and ports, the query's values
def substitute(body, handler):
    host = '127.0.0.1'
    port = handler.server.server_address[1]
    path, _, query = handler.path.partition('?')
    get = dict(urllib.parse.parse_qsl(query, keep_blank_values=True))
    server = 'http://%s:%d' % (host, port)
    loc = {'server': server, 'host': '%s:%d' % (host, port), 'hostname': host,
           'port': str(port), 'scheme': 'http', 'path': path, 'pathname': path,
           'query': '?' + query if query else '', 'href': server + handler.path}

    def one(m):
        k, a1, a2 = m.group(1), m.group(2), m.group(3)
        if k == 'location' and a1 in loc:
            return loc[a1]
        if k in ('host', 'domains', 'hosts'):
            other = k == 'hosts' and a1 == 'alt' or a1 not in (None, '') or a2 not in (None, '')
            return OTHERHOST[0] if other else host
        if k == 'ports' and a1 in ('http', 'ws', 'https', 'wss') and a2 is not None and a2.isdigit() and int(a2) < len(PORTS):
            return str(PORTS[int(a2)])
        if k == 'GET' and a1 in get:
            return get[a1]
        if k == 'uuid()':
            return str(uuid.uuid4())
        return m.group(0)
    t = body.decode('utf-8', 'surrogateescape')
    t = t.replace('https://{{', 'http://{{')    # (nothing here speaks TLS)
    t = re.sub(r'\{\{\s*(uuid\(\)|\w+)(?:\[([^\]]*)\])?(?:\[([^\]]*)\])?\s*\}\}', one, t)
    # (get-host-info.sub.js names the other host itself)
    t = t.replace("('www1.' + ORIGINAL_HOST)", "'" + OTHERHOST[0] + "'")
    return t.encode('utf-8', 'surrogateescape')


# A wptserve Python handler (a .py file with main(request, response)),
# run with as much of wptserve's interface as WPT's handlers use
class PyHeaders:
    def __init__(self, pairs=()):
        self.l = [(bytes_(k).lower(), bytes_(v)) for k, v in pairs]

    def get(self, k, d=None):
        k = bytes_(k).lower()
        for a, v in self.l:
            if a == k:
                return v
        return d

    def __getitem__(self, k):
        v = self.get(k)
        if v is None:
            raise KeyError(k)
        return v

    def __contains__(self, k):
        return self.get(k) is not None

    def get_list(self, k, d=None):
        k = bytes_(k).lower()
        return [v for a, v in self.l if a == k] or d

    def set(self, k, v):
        k = bytes_(k)
        self.l = [(a, x) for a, x in self.l if a != k.lower()] + [(k.lower(), bytes_(v))]

    def append(self, k, v):
        self.l.append((bytes_(k).lower(), bytes_(v)))

    update = None

    def items(self):
        return list(self.l)


def bytes_(v):
    if isinstance(v, bytes):
        return v
    return str(v).encode('latin-1')


class PyGet(dict):
    def first(self, k, d=None):
        v = dict.get(self, bytes_(k))
        return v[0] if v else d

    def get_list(self, k):
        return dict.get(self, k, [])

    def get(self, k, d=None):
        v = dict.get(self, bytes_(k))
        return v[0] if v else d

    def __getitem__(self, k):
        return dict.__getitem__(self, bytes_(k))[0]

    def __contains__(self, k):
        return dict.__contains__(self, bytes_(k))


# wptserve's stash, where a handler leaves a value for a later request: by
# a path (the request's own if none is given) and a UUID, taken once
class PyStash:
    kept, lock = {}, threading.RLock()

    def __init__(self, path):
        self.path = path

    def key(self, k, path):
        k = k.decode('iso-8859-1') if isinstance(k, bytes) else str(k)
        return path or self.path, str(uuid.UUID(k))

    def put(self, key, value, path=None):
        if value is None:
            raise ValueError('SharedStash value may not be set to None')
        k = self.key(key, path)
        with self.lock:
            if k in self.kept:
                raise ValueError('Tried to overwrite existing shared stash value')
            self.kept[k] = value

    def take(self, key, path=None):
        with self.lock:
            return self.kept.pop(self.key(key, path), None)


class PyServer:
    def __init__(self, path):
        self.stash = PyStash(path)


class PyRequest:
    def __init__(self, h, body):
        path, _, query = h.path.partition('?')
        self.GET = PyGet()
        for k, v in urllib.parse.parse_qsl(query, keep_blank_values=True):
            self.GET.setdefault(k.encode('latin-1', 'replace'), []).append(v.encode('utf-8'))
        self.headers = PyHeaders(h.headers.items())
        self.method = h.command
        self.body = body
        port = h.server.server_address[1]
        self.url = 'http://127.0.0.1:%d%s' % (port, h.path)
        self.url_parts = urllib.parse.urlsplit(self.url)
        self.POST = PyGet()
        self.cookies = {}
        self.server = PyServer(path)


class PyWriter:
    def __init__(self, h):
        self.h = h
        self.status = 200
        self.hdrs = []
        self.ended = False
        self.body = []

    def write_status(self, code, msg=None):
        self.status = code

    def write_header(self, k, v):
        self.hdrs.append((bytes_(k).decode('latin-1'), bytes_(v).decode('latin-1')))

    def end_headers(self):
        self.ended = True

    def write(self, b):
        self.body.append(bytes_(b) if not isinstance(b, str) else b.encode('utf-8'))

    write_content = write

    def flush(self):
        pass


class PyResponse:
    def __init__(self, h):
        self.status = 200
        self.headers = PyHeaders()
        self.content = None
        self.add_required_headers = True
        self.writer = PyWriter(h)

    def set_error(self, code, msg=''):
        self.status = code
        self.content = msg

    def set_cookie(self, *a, **k):
        pass


# wptserve.utils, as handlers import it
def wptshim():
    import types
    if 'wptserve.utils' in sys.modules:
        return
    w, u = types.ModuleType('wptserve'), types.ModuleType('wptserve.utils')
    u.isomorphic_decode = lambda s: s.decode('iso-8859-1') if isinstance(s, bytes) else s
    u.isomorphic_encode = lambda s: s.encode('iso-8859-1') if isinstance(s, str) else s
    w.utils = u
    sys.modules['wptserve'], sys.modules['wptserve.utils'] = w, u


def runpy(h, path):
    wptshim()
    n = int(h.headers.get('Content-Length') or 0)
    body = h.rfile.read(n) if n > 0 else b''
    req, resp = PyRequest(h, body), PyResponse(h)
    g = {'__file__': path, '__name__': 'wpthandler'}
    exec(compile(open(path, 'rb').read(), path, 'exec'), g)
    r = g['main'](req, resp)
    w = resp.writer
    if w.ended or w.hdrs:	# it wrote the response itself
        out = b''.join(w.body)
        h.send_response(w.status)
        for k, v in w.hdrs:
            h.send_header(k, v)
        h.end_headers()
        h.wfile.write(out)
        return
    status, hdrs, content = resp.status, list(resp.headers.items()), resp.content
    if isinstance(r, tuple):
        if len(r) == 3:
            status, extra, content = r
        else:
            extra, content = r
        hdrs += [(bytes_(k), bytes_(v)) for k, v in extra]
    elif r is not None:
        content = r
    if isinstance(status, tuple):
        status = status[0]
    if content is None:
        content = b''
    if isinstance(content, str):
        content = content.encode('utf-8')
    if isinstance(content, list):
        content = b''.join(bytes_(c) for c in content)
    h.send_response(int(status))
    for k, v in hdrs:
        if bytes_(k).lower() != b'content-length':
            h.send_header(bytes_(k).decode('latin-1'), bytes_(v).decode('latin-1'))
    h.send_header('Content-Length', str(len(content)))
    h.end_headers()
    h.wfile.write(content)


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def guess_type(self, path):
        if path.endswith(('.xht', '.xhtml')):
            return 'application/xhtml+xml'
        return super().guess_type(path)

    def do_POST(self):
        path = self.translate_path(self.path.split('?')[0])
        if path.endswith('.py') and os.path.isfile(path):
            return runpy(self, path)
        self.send_error(405)

    def testdriver(self, what, key, said=None):
        """tools/ref/testdriver-vendor.js waits here for charonbatch to
        have done what the page asked for"""
        with TDLOCK:
            ev = TESTDRIVER.setdefault(key, threading.Event())
        body = b'ok\n'
        if what == 'done':
            if said:    # (an answer, a character's number at a time)
                with TDLOCK:
                    TDSAID[key] = ''.join(chr(int(c, 16)) for c in said.split('.') if c)
            ev.set()
        else:
            ev.wait(10)
            with TDLOCK:
                TESTDRIVER.pop(key, None)
                if key in TDSAID:
                    body = TDSAID.pop(key).encode('utf-8', 'replace')
                elif not ev.is_set():
                    body = b''
        self.send_response(200)
        self.send_header('Content-Type', 'text/plain')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        m = re.match(r'/_testdriver/(wait|done)/([\w-]+)(?:/([0-9a-f.]*))?$', self.path)
        if m:
            return self.testdriver(m.group(1), m.group(2), m.group(3))
        # wptserve's ?pipe=status(N) and pipe=header(Name,Value): the
        # file, with that status and those headers; its FILE.headers
        # sidecars: the file, with those headers; a .sub. file with its
        # templates filled in; a .py file run as a handler
        path = self.translate_path(self.path.split('?')[0])
        if path.endswith('.py') and os.path.isfile(path):
            try:
                return runpy(self, path)
            except Exception as e:
                return self.send_error(500, str(e))
        m = re.search(r'[?&]pipe=status\((\d+)\)', self.path)
        hdrs = []
        if os.path.isfile(path + '.headers'):
            with open(path + '.headers') as f:
                hdrs = [l.split(':', 1) for l in f.read().splitlines() if ':' in l]
        pipe = re.search(r'[?&]pipe=([^&]*)', self.path)
        if pipe:
            for k, v in re.findall(r'header\(([^,()]*),([^()]*)\)', urllib.parse.unquote(pipe.group(1))):
                hdrs.append((k, v))
        slow = pipe and re.search(r'trickle\(([^()]*)\)', urllib.parse.unquote(pipe.group(1)))
        sub = '.sub.' in os.path.basename(path)
        rendered = path.endswith(('.html', '.htm', '.xht', '.xhtml')) and os.path.isfile(path) and \
            b'TestRendered' in open(path, 'rb').read()
        vendor = self.path.split('?')[0] == '/resources/testdriver-vendor.js'
        if vendor:
            path = os.path.join(ROOT, 'tools/ref/testdriver-vendor.js')
        elif not m and not hdrs and not rendered and not sub and not slow:
            return super().do_GET()
        try:
            body = open(path, 'rb').read()
        except OSError:
            return self.send_error(404)
        if sub:
            body = substitute(body, self)
        if rendered:
            body = testrendered(body)
        self.send_response(int(m.group(1)) if m else 200)
        ctype = self.guess_type(path)
        for k, v in hdrs:
            if k.strip().lower() == 'content-type':
                ctype = v.strip()
            else:
                self.send_header(k.strip(), v.strip())
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if slow:    # (dN: wait N seconds; N: send so many bytes; rN: the last N of these again)
            steps = slow.group(1).split(':')
            again = steps[-1].startswith('r')
            if again:
                steps, last = steps[:-1], steps[-(int(steps[-1][1:] or 1) + 1):-1]
            while body and steps:
                for s in steps:
                    if s.startswith('d'):
                        self.wfile.flush()
                        time.sleep(float(s[1:]))
                    elif s:
                        self.wfile.write(body[:int(s)])
                        body = body[int(s):]
                steps = last if again and any(s and s[0] != 'd' for s in last) else None
        self.wfile.write(body)


TESTDRIVER = {}	# what pages wait to have done, by key
TDSAID = {}		# and what was answered, where they asked something
TDLOCK = threading.Lock()


def serve(root):
    handler = functools.partial(Quiet, directory=root)
    for i in range(2):
        srv = socketserver.ThreadingTCPServer(('127.0.0.1', 0), handler)
        srv.daemon_threads = True
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        PORTS.append(srv.server_address[1])
    try:	# the same ports there
        for port in PORTS:
            srv = socketserver.ThreadingTCPServer(('127.0.0.2', port), handler)
            srv.daemon_threads = True
            threading.Thread(target=srv.serve_forever, daemon=True).start()
        OTHERHOST[0] = '127.0.0.2'
    except OSError:
        pass
    return PORTS[0]


def emu():
    for p in ('emu/Linux/o.emu', 'emu/MacOSX/o.emu'):
        if os.path.exists(os.path.join(ROOT, p)):
            return os.path.join(ROOT, p)
    sys.exit('build the emulator first')


def renderbatch(jobs, workdir, shard):
    """Render [(url, imgpath-in-emu)] in one emu; returns {img: error or None}.
    A crash or a page that hangs ends the emu: the rest go to a new one."""
    results = {}
    retried = set()
    todo = list(jobs)
    while todo:
        lst = os.path.join(workdir, 'list.%d' % shard)
        with open(lst, 'w') as f:
            for u, o in todo:
                f.write('%s %s%s\n' % (u.split('#print')[0], o, (' -s' if (u, o) in SCRIPTED else ' -') + 'p' if u.endswith('#print') else ' -s' if (u, o) in SCRIPTED else ''))
        log = os.path.join(workdir, 'log.%d' % shard)
        cmd = ['setsid', '-w', emu(), '-c1', '-pheap=1024m', '-pmain=1024m', '-pimage=1024m',
               '-r' + ROOT, '/dis/tests/charonbatch.dis', str(W), str(H), '/' + os.path.relpath(lst, ROOT)]
        with open(log, 'w') as lf:
            p = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        done, last, seen = 0, time.time(), 0
        while p.poll() is None:
            time.sleep(0.2)
            lines = open(log, errors='replace').read().splitlines()
            got = [l for l in lines if l.startswith(('ok ', 'fail '))]
            if len(got) != seen:
                seen, last = len(got), time.time()
            elif time.time() - last > 30:
                p.kill()
                subprocess.run(['pkill', '-9', '-g', str(p.pid)], capture_output=True)
                break
        lines = open(log, errors='replace').read().splitlines()
        got = [l for l in lines if l.startswith(('ok ', 'fail '))]
        for l in got:
            st, out, *rest = l.split(' ', 2)
            results[out] = None if st == 'ok' else (rest[0] if rest else 'fail')
        n = len(got)
        if n < len(todo):	# the next one crashed or hung
            u, o = todo[n]
            tail = '\n'.join(l for l in lines[-15:] if 'fsqid' not in l)
            if (u, o) in retried:
                results[o] = 'crash or hang'
                with open(os.path.join(workdir, 'crashes.txt'), 'a') as cf:
                    cf.write('== %s\n%s\n' % (u, tail))
                todo = todo[n+1:]
            else:
                # once more, alone in a fresh emu: a loaded machine can
                # make a page miss its time
                retried.add((u, o))
                todo = [todo[n]] + todo[n+1:]
        else:
            todo = []
    return results


def chromium(url, png):
    subprocess.run(['node', os.path.join(ROOT, 'tools/ref/shot.js'), url, png, str(W), str(H)],
                   capture_output=True, timeout=60)


def png(a, path):
    from PIL import Image
    Image.fromarray(a).save(path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('-j', type=int, default=4)
    ap.add_argument('-o', default=os.path.join(ROOT, 'tmp/wpt'))
    ap.add_argument('--chromium', action='store_true')
    ap.add_argument('--limit', type=int, default=0)
    ap.add_argument('--keep', type=int, default=1500, help='failures to keep pictures of')
    ap.add_argument('root')
    ap.add_argument('paths', nargs='+')
    a = ap.parse_args()
    global WPTROOT
    root = WPTROOT = os.path.abspath(a.root)
    out = os.path.abspath(a.o)
    if not out.startswith(ROOT + '/'):
        sys.exit('outdir must be inside %s (emu writes there)' % ROOT)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(os.path.join(out, 'img'))
    tests = findtests(root, a.paths)
    if a.limit:
        tests = tests[:a.limit]
    port = serve(root)
    name = lambda f: os.path.relpath(f.split('?')[0], root) + ''.join(f.partition('?')[1:]).replace(' ', '%20')
    url = lambda f: 'http://127.0.0.1:%d/%s' % (port, name(f))
    os.makedirs(os.path.join(out, 'png'), exist_ok=True)
    rows, fails = [], []
    t0 = time.time()
    # In chunks: render, judge, keep pictures of the failures, delete the
    # raw images (800x600x4 bytes each) before the next chunk.
    CHUNK = 200
    for c0 in range(0, len(tests), CHUNK):
        # (a page printed is another than the same shown)
        chunk = [(t + PRINT, [(k, r + PRINT) for k, r in refs], fz, js) if isprint(t) else (t, refs, fz, js)
                 for t, refs, fz, js in tests[c0:c0+CHUNK]]
        pages = {}
        for t, refs, _, _ in chunk:
            for f in [t] + [r for _, r in refs]:
                if f not in pages and os.path.exists(onhost(f)):
                    pages[f] = '/' + os.path.relpath(os.path.join(out, 'img', '%05d.img' % len(pages)), ROOT)
        jobs = [(url(f), o) for f, o in pages.items()]
        if SCRIPTS:	# pages with scripts loaded with them run
            for f, o in pages.items():
                if parse(onhost(f))[2]:
                    SCRIPTED.add((url(f), o))
        results = {}
        threads = []
        for i in range(a.j):
            th = threading.Thread(target=lambda i=i: results.update(renderbatch(jobs[i::a.j], out, i)))
            th.start()
            threads.append(th)
        for th in threads:
            th.join()
        img = {}

        def load(f):
            o = pages.get(f)
            if o is None:
                return None
            if f not in img:
                img[f] = None
                if results.get(o) is None and os.path.exists(ROOT + o):
                    try:
                        img[f] = p9img.load(ROOT + o)
                        if f.endswith(PRINT):	# a picture a page
                            y, pl = 0, []
                            for l in open(ROOT + o + '.pages'):
                                w, h = map(int, l.split())
                                pl.append(img[f][y:y+h, :w])
                                y += h
                            img[f] = pl
                    except Exception:
                        pass
            return img[f]
        for t, refs, fuzzy, js in chunk:
            status, detail = 'PASS', ''
            ti = load(t)
            if ti is None:
                status, detail = 'ERROR', results.get(pages.get(t)) or 'no image'
            # one match reference matching is enough, and every
            # mismatch reference must differ (WPT's "Multiple
            # References"): shy-styling-001 has a hyphen-minus and a
            # hyphen as alternatives
            matched = None	# None: no match reference; else whether one matched
            miss = ''
            for kind, r in refs:
                if status != 'PASS':
                    break
                if kind == 'match' and matched:
                    continue
                if not os.path.exists(onhost(r)):	# (a reference may be asked for something: ?skew)
                    status, detail = 'ERROR', 'missing reference ' + os.path.relpath(r, root)
                    break
                ri = load(r)
                if ri is None:
                    status, detail = 'ERROR', 'ref: ' + (results.get(pages.get(r)) or 'no image')
                    break
                if t.endswith(PRINT):
                    ok, mx, n = comparepages(ti, ri, fuzzy, *pageranges(onhost(t), onhost(r)))
                else:
                    ok, mx, n = compare(ti, ri, fuzzy)
                if kind == 'mismatch':
                    if n == 0:
                        status, detail = 'FAIL', 'mismatch maxdiff=%d pixels=%d' % (mx, n)
                    continue
                if ok:
                    matched = True
                else:
                    if matched is None:
                        miss = 'match maxdiff=%d pixels=%d' % (mx, n)	# the first one's, as before
                    matched = False
            if status == 'PASS' and matched is False:
                status, detail = 'FAIL', miss
            if not refs and status == 'PASS':
                detail = 'crash'
            elif status == 'PASS' and ti is not None and not isinstance(ti, list) and (ti == ti[0, 0]).all():
                detail = 'blank'	# a pass that shows nothing proves little
            if js and not SCRIPTS:
                status = 'NEEDSJS'	# a pass without the script would be luck'
            rel = name(t.split(PRINT)[0])
            rows.append((status, rel, detail))
            if status in ('FAIL', 'ERROR') and len(fails) < a.keep:
                k = len(fails)
                names = []
                for j, f in enumerate([t] + [r for _, r in refs[:1]]):
                    im = load(f)
                    if im is None:
                        names.append(None)
                        continue
                    pn = 'png/%d-%d.png' % (k, j)
                    from PIL import Image
                    if isinstance(im, list):	# its pages one under another
                        pic = Image.new('RGB', (max(p.shape[1] for p in im), sum(p.shape[0] + 4 for p in im)), (128, 128, 128))
                        y = 0
                        for p in im:
                            pic.paste(Image.fromarray(p.copy()), (0, y))
                            y += p.shape[0] + 4
                    else:
                        pic = Image.fromarray(im)
                    if not isinstance(im, list) and not os.environ.get('WPTFULL'):	# (WPTFULL=1: at full size, to count pixels)
                        pic = pic.resize((400, 300))
                    pic.save(os.path.join(out, pn), optimize=True)
                    names.append(pn)
                fails.append((t, refs, rel, detail, names))
        shutil.rmtree(os.path.join(out, 'img'), ignore_errors=True)
        os.makedirs(os.path.join(out, 'img'))
        done = len(rows)
        npass = sum(1 for r in rows if r[0] == 'PASS')
        print('%5d/%d tests, %d pass, %.0fs' % (done, len(tests), npass, time.time() - t0), file=sys.stderr)

    with open(os.path.join(out, 'results.txt'), 'w') as f:
        for s, r, d in rows:
            f.write('%s %s %s\n' % (s, r, d))
    bydir = {}
    for s, r, d in rows:
        k = '/'.join(r.split('/')[:2])
        bydir.setdefault(k, {}).setdefault(s, 0)
        bydir[k][s] += 1
    lines = []
    tot = {}
    for k in sorted(bydir):
        c = bydir[k]
        for s, n in c.items():
            tot[s] = tot.get(s, 0) + n
        judged = c.get('PASS', 0) + c.get('FAIL', 0) + c.get('ERROR', 0)
        lines.append('%-28s pass %4d / %4d (%5.1f%%)  needs-js %4d  error %3d' % (
            k, c.get('PASS', 0), judged, 100.0 * c.get('PASS', 0) / max(judged, 1),
            c.get('NEEDSJS', 0), c.get('ERROR', 0)))
    judged = tot.get('PASS', 0) + tot.get('FAIL', 0) + tot.get('ERROR', 0)
    lines.append('%-28s pass %4d / %4d (%5.1f%%)  needs-js %4d  error %3d' % (
        'TOTAL', tot.get('PASS', 0), judged, 100.0 * tot.get('PASS', 0) / max(judged, 1),
        tot.get('NEEDSJS', 0), tot.get('ERROR', 0)))
    open(os.path.join(out, 'summary.txt'), 'w').write('\n'.join(lines) + '\n')
    print('\n'.join(lines))

    # the triage page: test (Charon) | reference (Charon) [| test (Chromium)]
    h = ['<!doctype html><meta charset=utf-8><title>WPT failures</title>',
         '<style>body{font:13px sans-serif} img{width:400px;border:1px solid #888} td{vertical-align:top}</style>',
         '<table><tr><th>test<th>Charon<th>reference (Charon)' + ('<th>Chromium' if a.chromium else '')]
    for i, (t, refs, rel, detail, names) in enumerate(fails):
        cells = ['<img src="%s">' % n if n else '(none)' for n in names]
        if a.chromium:
            pn = 'png/%d-c.png' % i
            chromium(url(t), os.path.join(out, pn))
            cells.append('<img src="%s">' % pn)
        h.append('<tr><td>%s<br>%s<td>%s' % (html.escape(rel), html.escape(detail), '<td>'.join(cells)))
    h.append('</table>')
    open(os.path.join(out, 'index.html'), 'w').write('\n'.join(h))


if __name__ == '__main__':
    main()
