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
reftest-wait (or after 9 s).  WPTJS=0 renders them without scripts and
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
import argparse, html, os, re, shutil, subprocess, sys, threading, time, types
import functools, http.server, importlib.util, socketserver, urllib.parse, uuid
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
def substitute(body, handler, escape=True):
    host = '127.0.0.1'
    port = handler.server.server_address[1]
    path, _, query = handler.path.partition('?')
    get = dict(urllib.parse.parse_qsl(query, keep_blank_values=True))
    server = 'http://%s:%d' % (host, port)
    loc = {'server': server, 'host': '%s:%d' % (host, port), 'hostname': host,
           'port': str(port), 'scheme': 'http', 'path': path, 'pathname': path,
           'query': '?' + query if query else '', 'href': server + handler.path}

    # (wptserve's: what a request says is escaped in a page, not in a header)
    said = html.escape if escape and path.endswith(('.html', '.htm', '.xht', '.xhtml', '.xml', '.svg')) else str

    def one(m):
        k, a1, a2 = m.group(1), m.group(2), m.group(3)
        if k == 'location' and a1 in loc:
            return loc[a1]
        if k in ('host', 'domains', 'hosts'):
            other = k == 'hosts' and a1 == 'alt' or a1 not in (None, '') or a2 not in (None, '')
            return OTHERHOST[0] if other else host
        if k == 'ports' and a1 in ('http', 'ws', 'https', 'wss') and a2 is not None and a2.isdigit() and int(a2) < len(PORTS):
            return str(PORTS[int(a2)])
        if k == 'GET' and a1 is not None:
            return said(get.get(a1, ''))
        if k == 'headers' and a1 is not None and handler.headers.get(a1) is not None:
            return said(handler.headers[a1])
        if k == 'uuid()':
            return str(uuid.uuid4())
        return m.group(0)
    t = body.decode('utf-8', 'surrogateescape')
    t = t.replace('https://{{', 'http://{{')    # (nothing here speaks TLS)
    t = re.sub(r'\{\{\s*(uuid\(\)|\w+)(?:\[([^\]]*)\])?(?:\[([^\]]*)\])?\s*\}\}', one, t)
    t = re.sub(r'\{\{\s*header_or_default\(([^,)]*),([^)]*)\)\s*\}\}',
               lambda m: said(handler.headers.get(m.group(1).strip()) or m.group(2).strip()), t)
    named = {}	# {{$name:what}}, and {{$name}} after it

    def call(m):
        if m.group(2):
            named[m.group(1)] = re.sub(r'(\w+(?:\(\))?)(?:\[([^\]]*)\])?(?:\[([^\]]*)\])?', one, m.group(2), count=1)
        return named.get(m.group(1), m.group(0))
    t = re.sub(r'\{\{\s*\$(\w+)(?::([^}]*))?\s*\}\}', call, t)
    # (get-host-info.sub.js names the other host itself)
    t = t.replace("('www1.' + ORIGINAL_HOST)", "'" + OTHERHOST[0] + "'")
    # (and common/security-features makes its https addresses in script)
    t = t.replace('const httpsProtocol = "https";', 'const httpsProtocol = "http";')
    return t.encode('utf-8', 'surrogateescape')


NAMESOTHER = {}


def namesother(path):
    if path not in NAMESOTHER:
        r = False
        if path.endswith(('.html', '.htm', '.js')):
            try:
                with open(path, 'rb') as f:
                    b = f.read()
                r = otherhosts(b) != b
            except OSError:
                pass
        NAMESOTHER[path] = r
    return NAMESOTHER[path]


# Tests that make another host's name of their own page's by putting one
# before it ('http://www2.' + location.host), which an address has none
# of: the other address instead.
def otherhosts(body):
    if b'www' not in body:
        return body
    here = b'//' + OTHERHOST[0].encode() + b':'
    body = re.sub(rb'''(["'](?:http:)?)//www\d?\.(["']\s*\+\s*)(?:document\.)?location\.host\b''',
                  lambda m: m.group(1) + here + m.group(2) + b'location.port', body)
    return re.sub(rb'''\.replace\((["'])((?:http)?:)//\1,\s*(["'])((?:http)?:)//www\d?\.\3\)''',
                  b'.replace(/\\/\\/[^:/]+/, "//' + OTHERHOST[0].encode() + b'")', body)


# What wptserve does itself, the server WPT's tests are written for: a .py
# file run as a handler, ?pipe=, ranges, .asis files, and any method.  Its
# code is the checkout's own (tools/wptserve), at the commit the tests are
# of; only the stash, where a handler leaves a value for a later request,
# is kept here and not in a process of its own.
class Stash:
    kept, lock = {}, threading.RLock()

    def __init__(self, path, address=None, authkey=None):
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


class Config(dict):
    """as much of wptserve's configuration as handlers ask for"""
    def __init__(self):
        here = {'': '127.0.0.1', 'www': OTHERHOST[0], 'www1': OTHERHOST[0], 'www2': OTHERHOST[0]}
        self.all_domains = {'': here, 'alt': {k: OTHERHOST[0] for k in here}}
        super().__init__(browser_host='127.0.0.1', domains=self.all_domains, doc_root=WPTROOT,
                         ports={k: list(PORTS) for k in ('http', 'https', 'ws', 'wss', 'h2')})


WPTSERVE = []	# its modules, once loaded


def loadsource(name, path):
    spec = importlib.util.spec_from_file_location(name or 'handler', path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def wptserve():
    with TDLOCK:
        if not WPTSERVE:
            # (its package without its own server, which wants more)
            pkg = types.ModuleType('wptserve')
            pkg.__path__ = [os.path.join(WPTROOT, 'tools/wptserve/wptserve')]
            sys.modules['wptserve'] = pkg
            for d in ('third_party/h2', 'third_party/h2/src', 'third_party/hpack', 'third_party/hpack/src',
                      'third_party/hyperframe', 'third_party/hyperframe/src'):
                sys.path.append(os.path.join(WPTROOT, 'tools', d))
            sys.path.append(WPTROOT)  # (some take modules of the suite's own: common.security_features)
            # (handlers take one function of the wpt command's)
            for n in ('tools', 'tools.wpt', 'tools.wpt.utils'):
                sys.modules.setdefault(n, types.ModuleType(n))
            sys.modules['tools.wpt.utils'].load_source = loadsource
            from wptserve import handlers, pipes, request, response, stash
            stash.load_env_config = lambda: (None, None)
            stash.Stash = Stash
            request.Server.config = Config()

            def sub(req, resp, escape_type='html'):
                resp.content = substitute(b''.join(p if isinstance(p, bytes) else p.encode('utf-8')
                                                   for p in resp.iter_content(read_file=True)), req.h, escape_type == 'html')
                return resp
            pipes.Pipeline.pipes['sub'] = sub
            WPTSERVE[:] = [handlers, request, response]
    return WPTSERVE


class Router:
    doc_root = None


def servedbywpt(h, path):
    """the request in h answered as wptserve answers it"""
    handlers, request, response = wptserve()
    h.scheme = 'http'
    h.server.router = Router
    Router.doc_root = WPTROOT
    if path.endswith('.py'):
        how = handlers.PythonScriptHandler(WPTROOT)
    elif h.command not in ('GET', 'HEAD'):
        return h.send_error(405)
    else:
        how = handlers.as_is_handler if path.endswith('.asis') else handlers.FileHandler(WPTROOT)
    with request.Request(h) as req:
        req.h = h
        resp = response.Response(h, req)
        try:
            how(req, resp)
        except handlers.HTTPException as e:
            resp.set_error(e.code, str(e))
        except Exception as e:
            resp.set_error(500, str(e))
        if not resp.writer.content_written:
            resp.write()


def sidecar(path, handler):
    """the headers files beside path say it is sent with: its directory's
    and its own, one named .sub. with its templates filled in (as
    wptserve's load_headers)"""
    r = []
    for p in (os.path.join(os.path.dirname(path), '__dir__'), path):
        for e in ('.sub.headers', '.headers'):
            if os.path.isfile(p + e):
                with open(p + e, 'rb') as f:
                    t = f.read()
                if e == '.sub.headers':
                    t = substitute(t, handler, False)
                r += [l.split(':', 1) for l in t.decode('latin-1').splitlines() if ':' in l]
                break
    return r


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def guess_type(self, path):
        if path.endswith(('.xht', '.xhtml')):
            return 'application/xhtml+xml'
        return super().guess_type(path)

    def __getattr__(self, name):	# (any method a request has)
        if name.startswith('do_'):
            return self.do_any
        raise AttributeError(name)

    def do_any(self):
        path = self.translate_path(self.path.split('?')[0])
        if not os.path.isfile(path):
            return self.send_error(404)
        servedbywpt(self, path)

    def do_POST(self):
        self.do_any()

    def do_HEAD(self):
        self.do_any()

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
        # what asks for what only wptserve does; a file with a FILE.headers
        # sidecar: the file, with those headers; a .sub. file with its
        # templates filled in
        path = self.translate_path(self.path.split('?')[0])
        if os.path.isfile(path) and (path.endswith(('.py', '.asis')) or re.search('[?&]pipe=', self.path) or 'Range' in self.headers):
            return servedbywpt(self, path)
        hdrs = sidecar(path, self) if os.path.isfile(path) else []
        sub = '.sub.' in os.path.basename(path)
        rendered = path.endswith(('.html', '.htm', '.xht', '.xhtml')) and os.path.isfile(path) and \
            b'TestRendered' in open(path, 'rb').read()
        vendor = self.path.split('?')[0] == '/resources/testdriver-vendor.js'
        if vendor:
            path = os.path.join(ROOT, 'tools/ref/testdriver-vendor.js')
        elif not hdrs and not rendered and not sub and not namesother(path):
            return super().do_GET()
        try:
            body = open(path, 'rb').read()
        except OSError:
            return self.send_error(404)
        if sub:
            body = substitute(body, self)
        if namesother(path):
            body = otherhosts(body)
        if rendered:
            body = testrendered(body)
        self.send_response(200)
        ctype = self.guess_type(path)
        for k, v in hdrs:
            if k.strip().lower() == 'content-type':
                ctype = v.strip()
            else:
                self.send_header(k.strip(), v.strip())
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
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
