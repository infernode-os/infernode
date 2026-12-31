#!/usr/bin/env python3
"""wptjs.py - run web-platform-tests' testharness.js tests in Charon.

    tools/ref/wptjs.py [-j N] [-o outdir] wptroot path...

These are the tests that ask a question of the browser from the page's
own script (getBoundingClientRect, getComputedStyle, the DOM) and check
the answer, where wptrun.py's are compared as pictures.  Each is loaded
as it stands, in a browser session with its scripts run, from the server
wptrun.py has; WPT's testharness.js runs unchanged and reports through
testharnessreport.js, the file WPT leaves for a browser's maker to fill
(tools/ref/testharnessreport.js).  A test drives the pointer through
testdriver.js as wptrun.py's do.

Run: every .html, .xhtml and .svg file that loads testharness.js, each
of its variants, and the page wptserve makes of each .any.js and
.window.js.  A test named .https. is run over http: this machine's own
addresses are a secure context, as they are in every browser.  Not run,
and counted: tests of a service worker, a worker's own page (.worker.js),
and a person (-manual).

Results: outdir/results.txt, a line for each test,

    H harness-status path        OK, ERROR, TIMEOUT, PRECONDITION, or
                                 CRASH, NORESULT where it said nothing
    status path<TAB>subtest      PASS, FAIL, TIMEOUT, NOTRUN, PRECONDITION

outdir/messages.txt, what each failure said, and outdir/summary.txt, the
subtests passed by directory.  wptjsgate.py holds a run to a baseline.
"""
import argparse, collections, json, os, re, shutil, subprocess, sys, threading, time, urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wptrun

ROOT = wptrun.ROOT
HERE = os.path.dirname(os.path.abspath(__file__))
HARNESS = ['OK', 'ERROR', 'TIMEOUT', 'PRECONDITION']
STATUS = ['PASS', 'FAIL', 'TIMEOUT', 'NOTRUN', 'PRECONDITION']
RESULTS = {}	# by path and query: what a page posted
METAJS = re.compile(r'^//\s*META:\s*(\w+)=(.*?)\s*$')


def jsmeta(path):
    """the // META: key=value lines a .any.js or .window.js begins with"""
    out = []
    for l in open(path, encoding='utf-8', errors='replace'):
        m = METAJS.match(l)
        if m:
            out.append((m.group(1), m.group(2)))
        elif l.strip():
            break
    return out


def wrapper(root, page):
    """the page wptserve makes for foo.any.html or foo.window.html"""
    js = page[:-len('.html')] + '.js'
    meta = jsmeta(os.path.join(root, js.lstrip('/')))
    esc = lambda s: s.replace('&', '&amp;').replace('"', '&quot;').replace('<', '&lt;')
    s = '<!doctype html>\n<meta charset=utf-8>\n'
    for k, v in meta:
        if k == 'timeout' and v == 'long':
            s += '<meta name="timeout" content="long">\n'
        elif k == 'title':
            s += '<title>%s</title>\n' % v.replace('&', '&amp;').replace('<', '&lt;')
    if page.endswith('.any.html'):
        s += ('<script>\nself.GLOBAL = {\n  isWindow: function() { return true; },\n'
              '  isWorker: function() { return false; },\n  isShadowRealm: function() { return false; },\n};\n</script>\n')
    s += '<script src="/resources/testharness.js"></script>\n<script src="/resources/testharnessreport.js"></script>\n'
    for k, v in meta:
        if k == 'script':
            s += '<script src="%s"></script>\n' % esc(v)
    return s + '<div id=log></div>\n<script src="%s"></script>\n' % esc(js)


class Handler(wptrun.Quiet):
    def reply(self, body, ctype, hdrs=()):
        self.send_response(200)
        for k, v in hdrs:
            self.send_header(k.strip(), v.strip())
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split('?')[0]
        if path == '/resources/testharnessreport.js':
            return self.reply(open(os.path.join(HERE, 'testharnessreport.js'), 'rb').read(), 'text/javascript')
        if path == '/resources/WebIDLParser.js':	# (wptserve's alias)
            self.path = '/resources/webidl2/lib/webidl2.js'
        if re.search(r'\.(any|window)\.html$', path) and not os.path.exists(self.translate_path(path)) and \
                os.path.exists(self.translate_path(path[:-5] + '.js')):
            return self.reply(wrapper(self.directory, urllib.parse.unquote(path)).encode('utf-8'), 'text/html;charset=utf-8',
                              wptrun.sidecar(self.translate_path(path[:-5] + '.js'), self))
        return super().do_GET()

    def do_POST(self):
        if self.path != '/_harness/result':
            return super().do_POST()
        keep(self.rfile.read(int(self.headers.get('Content-Length') or 0)).decode('utf-8', 'surrogatepass'))
        self.reply(b'ok\n', 'text/plain')


wptrun.Quiet = Handler	# (wptrun.serve makes its servers of it)


def keep(text):
    r = json.loads(text)
    RESULTS.setdefault(urllib.parse.unquote(r['test']), r)


def said(text):
    """the results in a batch's log, of pages that may post nowhere"""
    parts = None
    for l in text.splitlines():
        if l == 'WPTRESULT':
            parts = []
        elif parts is not None and l.startswith('WPTPART '):
            parts.append(l[8:])
        elif parts is not None and l == 'WPTEND':
            try:
                keep(''.join(parts))
            except ValueError:
                pass
            parts = None


def findtests(root, paths, left):
    """[(path with query, long)] of the tests under paths; left counts what is not run"""
    tests = []
    for p in paths:
        only = p if '?' in p else None	# (one of a test's variants, as results.txt names it)
        p = os.path.join(root, urllib.parse.unquote(p.split('?')[0]))
        if re.search(r'\.(any|window)\.html$', p) and not os.path.exists(p):	# (as results.txt names it)
            p = p[:-5] + '.js'
        files = [p] if os.path.isfile(p) else sorted(
            os.path.join(d, f) for d, _, fs in os.walk(p) for f in fs)
        for f in files:
            rel = os.path.relpath(f, root)
            js = re.search(r'\.(any|window|worker)\.js$', f)
            if not js and not re.search(r'\.(html?|xht|xhtml|svg)$', f):
                continue
            if js:
                meta = jsmeta(f)
                long = ('timeout', 'long') in meta
                vs = [v for k, v in meta if k == 'variant'] or ['']
                scopes = [g.strip() for k, v in meta if k == 'global' for g in v.split(',')]
                if js.group(1) == 'worker' or js.group(1) == 'any' and scopes and 'window' not in scopes:
                    left['a worker\'s own page'] += 1
                    continue
                rel = rel[:-3] + '.html'
            else:
                src = open(f, encoding='utf-8', errors='replace').read()
                if 'testharness.js' not in src or '/support/' in f or '/resources/' in f:
                    continue
                long = any((wptrun.attr(wptrun.NAMERE, t) or '').lower() == 'timeout' for t in wptrun.METARE.findall(src))
                vs = wptrun.variants(f)
            if '.serviceworker.' in rel:
                left['a service worker'] += 1
                continue
            if '-manual' in rel:
                left['a person'] += 1
                continue
            tests += [t for t in ((rel + v.replace(' ', '%20'), long) for v in vs) if only in (None, t[0])]
    return tests


FRAMES = ''

def runbatch(jobs, port, out, shard):
    """each job's page in one emu; one that ends or stops the emu is
    tried once more in a new one, and then left: {test: why}"""
    bad, retried = {}, set()
    todo = list(jobs)
    n = 0
    while todo:
        lst, log = os.path.join(out, 'list.%d' % shard), os.path.join(out, 'log.%d' % shard)
        with open(lst, 'w') as f:
            for i, (t, long) in enumerate(todo):
                f.write('http://127.0.0.1:%d/%s %d -%d\n' % (port, t, i, 90 if long else 30))
        cmd = ['setsid', '-w', wptrun.emu(), '-c1', '-pheap=1024m', '-pmain=1024m', '-pimage=1024m', '-r' + ROOT,
               '/dis/tests/charonbatch.dis', *([FRAMES] if FRAMES else []), '-j', str(wptrun.W), str(wptrun.H), '/' + os.path.relpath(lst, ROOT)]
        with open(log, 'w') as lf:
            p = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        last, seen, got = time.time(), 0, []
        while True:
            ended = p.poll() is not None
            got = [l for l in open(log, errors='replace').read().splitlines() if l.startswith(('ok ', 'fail '))]
            if ended:
                break
            if len(got) != seen:
                seen, last = len(got), time.time()
            elif time.time() - last > (140 if seen < len(todo) and todo[seen][1] else 80):
                p.kill()
                subprocess.run(['pkill', '-9', '-g', str(p.pid)], capture_output=True)
                p.wait()
                break
            time.sleep(0.1)
        said(open(log, encoding='utf-8', errors='replace').read())
        n = len(got)
        for l in got:
            if l.startswith('fail '):
                f = l.split(' ', 2)
                bad[todo[int(f[1])][0]] = f[2] if len(f) > 2 else 'fail'
        if n < len(todo):
            t = todo[n]
            if t in retried:
                bad[t[0]] = 'crash or hang'
                with open(os.path.join(out, 'crashes.txt'), 'a') as cf:
                    cf.write('== %s\n%s\n' % (t[0], '\n'.join(open(log, errors='replace').read().splitlines()[-15:])))
                n += 1
            retried.add(t)
        todo = todo[n:]
    return bad


def clean(s):
    """a subtest's name on one line, WPT's own ports in it for this run's"""
    s = s or ''
    for port, wpts in zip(wptrun.PORTS, ('8000', '8001')):
        s = s.replace(':%d' % port, ':' + wpts).replace('%%s%d' % port, '%s' + wpts)	# (one test puts a %s before it)
    return s.encode('utf-8', 'backslashreplace').decode('utf-8').replace('\\', '\\\\').replace(
        '\n', '\\n').replace('\r', '\\r').replace('\t', '\\t').replace('\0', '\\0')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('-j', type=int, default=6)
    ap.add_argument('-o', default=os.path.join(ROOT, 'tmp/wptjs'))
    ap.add_argument('--framescripts', choices=['off', 'same', 'on'], default='same', help="Charon's setting of that name (docs/CHARON-FRAMES.md)")
    ap.add_argument('root')
    ap.add_argument('paths', nargs='+')
    a = ap.parse_args()
    global FRAMES
    FRAMES = '' if a.framescripts == 'same' else '-f' + a.framescripts
    root, out = os.path.abspath(a.root), os.path.abspath(a.o)
    if not out.startswith(ROOT + '/'):
        sys.exit('outdir must be inside %s (emu reads there)' % ROOT)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    wptrun.WPTROOT = root
    left = collections.Counter()
    tests = findtests(root, a.paths, left)
    port = wptrun.serve(root)
    # (every n-th to a batch: a directory whose pages all wait out their
    # time is spread over the emulators, not left to one at the end)
    n = (len(tests) + 39) // 40
    bad, queue, lock, done, t0 = {}, [tests[i::n] for i in range(n)], threading.Lock(), [0], time.time()

    def work(shard):
        while True:
            with lock:
                if not queue:
                    return
                jobs = queue.pop(0)
            b = runbatch(jobs, port, out, shard)
            with lock:
                bad.update(b)
                done[0] += len(jobs)
                if done[0] // 200 != (done[0] - len(jobs)) // 200:
                    print(' %d/%d tests, %ds' % (done[0], len(tests), time.time() - t0), flush=True)
    ths = [threading.Thread(target=work, args=(i,)) for i in range(a.j)]
    for th in ths:
        th.start()
    for th in ths:
        th.join()

    dirs = collections.defaultdict(collections.Counter)
    with open(os.path.join(out, 'results.txt'), 'w') as f, open(os.path.join(out, 'messages.txt'), 'w') as m:
        for t, _ in tests:
            d = dirs['/'.join(t.split('/')[:2])]
            d['tests'] += 1
            r = RESULTS.get('/' + urllib.parse.unquote(t))
            if r is None:
                why = bad.get(t, 'no result')
                f.write('H %s %s\n' % ('CRASH' if 'crash' in why else 'NORESULT', t))
                m.write('%s: %s\n' % (t, why))
                d['none'] += 1
                continue
            f.write('H %s %s\n' % (HARNESS[r['status']], t))
            if r['status']:
                d['harness'] += 1
                m.write('%s: harness %s: %s\n' % (t, HARNESS[r['status']], clean(r['message'])))
            names = collections.Counter()
            for name, st, msg in r['tests']:
                name = clean(name)
                names[name] += 1
                if names[name] > 1:	# (two of a name)
                    name += ' #%d' % names[name]
                f.write('%s %s\t%s\n' % (STATUS[st], t, name))
                d['sub'] += 1
                d['pass'] += st == 0
                if st:
                    m.write('%s\t%s: %s %s\n' % (t, name, STATUS[st], clean(msg)[:400]))
    tot = collections.Counter()
    lines = []
    for k in sorted(dirs) + ['TOTAL']:
        d = dirs[k] if k != 'TOTAL' else tot
        if k != 'TOTAL':
            tot.update(d)
        lines.append('%-34s subtests pass %6d / %6d (%5.1f%%)  tests %5d  harness error %4d  no result %4d' % (
            k, d['pass'], d['sub'], 100.0 * d['pass'] / max(1, d['sub']), d['tests'], d['harness'], d['none']))
    for k, v in sorted(left.items()):
        lines.append('not run, needs %s: %d' % (k, v))
    open(os.path.join(out, 'summary.txt'), 'w').write('\n'.join(lines) + '\n')
    print('\n'.join(lines))


main()
