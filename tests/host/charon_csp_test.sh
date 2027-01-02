#!/bin/sh
#
# charon_csp_test.sh — a page is held to the Content Security Policy its
# server sends (lib/js/csp.js for its scripts, appl/lib/web/csp.b for
# what the browser fetches and styles): with a nonce asked for, an inline
# script, an event handler's attribute, a javascript: address, a string
# made code and a script from another address do not run, and one with
# the nonce does; a style element and a style attribute without it do
# not count, one with it and what a script sets by element.style do; a
# picture from elsewhere is not asked for (the other server hears of
# none), the page's own is shown; a <base> and a form that go elsewhere
# are not followed.  Each refusal is told of in a securitypolicyviolation
# event.  The same page under a policy that only reports is told of the
# same and refused nothing, and one with no policy is told nothing.  A
# policy's report-uri and report-to are sent what was refused, with no
# fragment in an address, and a ReportingObserver is told.  The
# about:blank, srcdoc, blob: and javascript: frames a page makes are held
# to its policy too, and told of it in their own documents.  Two
# loopback servers.  Skipped without python3.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "charon_csp_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "charon_csp_test: SKIP (no python3)"; exit 77; }
[ -f dis/tests/js/jspage.dis ] || { echo "charon_csp_test: SKIP (tests not built)"; exit 77; }

d=$(mktemp -d "${TMPDIR:-/tmp}/csp.XXXXXX")
trap 'kill $srv 2>/dev/null; rm -rf "$d" "$ROOT/tmp/charon_csp_test.sh"' EXIT
cat >"$d/serve.py" <<'PY'
import http.server, struct, sys, threading, zlib
def chunk(t, d): return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
PNG = (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 8, 8, 8, 2, 0, 0, 0)) +
       chunk(b'IDAT', zlib.compress((b'\0' + b'\x99\x33\x66' * 8) * 8)) + chunk(b'IEND', b''))
POLICY = "script-src 'nonce-ok'; style-src 'nonce-ok'; img-src 'self'; base-uri 'self'; form-action 'none'"
PAGE = r"""<!doctype html><title>start</title>
<script nonce=ok>
const ran = [], told = [];
addEventListener('securitypolicyviolation', (e) => told.push(e.effectiveDirective + '=' + e.blockedURI.replace(/^http:..127.0.0.1:\d+/, 'other') + (e.disposition === 'report' ? '?' : '')));
</script>
<base href="OTHER/elsewhere/">
<style>#a { color: rgb(1, 2, 3) }</style>
<style nonce=ok>#b { color: rgb(1, 2, 3) }</style>
<body>
<p id=a>a<p id=b>b<p id=c style="color: rgb(1, 2, 3)">c<p id=d>d
<img id=own src="/p.png"><img id=other src="OTHER/p.png">
<form id=f action="OTHER/form"></form>
<button id=k onclick="ran.push('handler')">k</button>
<script>ran.push('inline')</script>
<script src="OTHER/s.js"></script>
<script nonce=ok>
ran.push('nonce');
const wait = (ms) => new Promise((ok) => setTimeout(ok, ms));
onload = async () => {
	k.click();
	try { eval('ran.push("eval")'); } catch (e) { ran.push(e.name); }
	location.href = 'javascript:ran.push("url")';
	d.style.color = 'rgb(1, 2, 3)';
	const s = document.createElement('style');
	s.textContent = '#a { background: rgb(1, 2, 3) }';
	document.head.append(s);
	const col = (x) => getComputedStyle(x).color === 'rgb(1, 2, 3)' ? 1 : 0;
	const styled = [a, b, c, d].map(col).join('') + (getComputedStyle(a).backgroundColor === 'rgb(1, 2, 3)' ? 1 : 0);
	const sheets = document.styleSheets.length;
	const base = document.baseURI.endsWith('/elsewhere/') ? 'elsewhere' : 'own';
	await wait(300);
	if (FORM)
		f.submit();
	await wait(700);
	document.title = [ran.join('+'), styled, sheets, own.naturalWidth + '/' + other.naturalWidth, base, told.sort().join('+')].join(' ');
};
</script></body>"""
REPORTS = r"""<!doctype html><title>start</title>
<script>
let seen = 0;
new ReportingObserver((l) => { for (const r of l) seen += r.type === 'csp-violation' && r.body.blockedURL.endsWith('/p.png'); }, {buffered: true}).observe();
onload = () => setTimeout(async () => { document.title = 'observed ' + seen + ' ' + await (await fetch('/reported')).text(); }, 900);
</script><img src="/p.png#frag">"""
FRAMES = r"""<!doctype html><title>start</title><body><script>
const told = [], IMG = '<img src="OTHER/NAME.png">';
const hear = (f, k) => f.contentDocument.addEventListener('securitypolicyviolation', (e) => told.push(k + ':' + e.effectiveDirective));
const frame = (k, set) => { const f = document.createElement('iframe'); set(f, IMG.replace('NAME', k)); return f; };
onload = async () => {
	const bl = frame('blank', () => {}); document.body.append(bl);
	hear(bl, 'blank'); bl.contentDocument.body.innerHTML = IMG.replace('NAME', 'blank');
	document.body.append(frame('srcdoc', (f, i) => f.srcdoc = i));
	document.body.append(frame('blob', (f, i) => f.src = URL.createObjectURL(new Blob([i], {type: 'text/html'}))));
	document.body.append(frame('js', (f, i) => f.src = 'javascript:' + JSON.stringify(i)));
	setTimeout(() => { document.title = 'frames ' + [...document.querySelectorAll('iframe')].map((f) => { const i = f.contentDocument.querySelector('img'); return i ? i.naturalWidth : 'none'; }).join('/') + ' ' + told.join('+'); }, 1800);
};
</script></body>"""
asked = []
reported = []
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, f, *a): pass
    def do_POST(self):
        import json
        b = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        b = b[0] if isinstance(b, list) else b
        k = b.get('csp-report') or b['body']
        blocked = k.get('blocked-uri') or k.get('blockedURL')
        reported.append('%s:%s:%s' % (self.path, self.headers['Content-Type'].split('/')[1], blocked.split('/', 3)[3]))
        self.send_response(204)
        self.end_headers()
    def do_GET(self):
        mine = self.server is s
        if not mine:
            asked.append(self.path)
        p = self.path.split('?')[0]
        if p == '/asked':
            t, b = 'text/html', ('<title>' + ' '.join(['asked:'] + sorted(set(asked))) + '</title>').encode()
            asked.clear()
        elif p == '/reported':
            t, b = 'text/plain', '+'.join(sorted(reported)).encode()
        elif p == '/reports':
            t, b = 'text/html', REPORTS.encode()
        elif mine and p in ('/page', '/report', '/none'):
            t = 'text/html'
            b = PAGE.replace('OTHER', 'http://127.0.0.1:%d' % other.server_address[1]).replace('FORM', 'true' if p == '/page' else 'false').encode()
        elif mine and p in ('/frames', '/freeframes'):
            t, b = 'text/html', FRAMES.replace('OTHER', 'http://127.0.0.1:%d' % other.server_address[1]).encode()
        elif p.endswith('.png'):
            t, b = 'image/png', PNG
        elif p == '/s.js':
            t, b = 'text/javascript', b"ran.push('fetched')"
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', t)
        self.send_header('Content-Length', str(len(b)))
        if p == '/page':
            self.send_header('Content-Security-Policy', POLICY)
        if p == '/frames':
            self.send_header('Content-Security-Policy', "img-src 'self'")
        if p == '/reports':
            self.send_header('Reporting-Endpoints', 'me="/to"')
            self.send_header('Content-Security-Policy', "img-src 'none'; report-uri /uri, img-src 'none'; report-to me; report-uri /unused")
        if p == '/report':
            self.send_header('Content-Security-Policy-Report-Only', POLICY)
        self.end_headers()
        self.wfile.write(b)
other = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
threading.Thread(target=other.serve_forever, daemon=True).start()
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
python3 "$d/serve.py" >"$d/port" &
srv=$!
i=0
while [ ! -s "$d/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
port=$(cat "$d/port")
[ -n "$port" ] || { echo "FAIL: the server did not start"; exit 1; }

mkdir -p "$ROOT/tmp"
: >"$ROOT/tmp/charon_csp_test.sh"
cat >"$ROOT/tmp/charon_csp_test.sh" <<SH
load std
bind -a '#I' /net
ndb/cs
webfs
for i in page asked report asked none reports asked frames asked freeframes asked {
	/dis/tests/js/jspage.dis -k -w 3000 http://127.0.0.1:$port/^\$i
}
SH
out=$(SDL_VIDEODRIVER=dummy with_timeout 180 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
	"sh /tmp/charon_csp_test.sh; echo halt > '#c/sysctl'" 2>&1)
echo "$out" | sed -n 's/^title: //p' >"$d/titles"
fail=0
check() {	# line, what it is to be, what it says
	got=$(sed -n "$1p" "$d/titles")
	if [ "$got" = "$2" ]; then
		echo "PASS: $3"
	else
		echo "FAIL: $3"
		echo "  want: $2"
		echo "  got:  $got"
		fail=1
	fi
}
T="base-uri=other/elsewhere/ img-src=other/p.png script-src=eval script-src-attr=inline script-src-elem=inline script-src-elem=inline script-src-elem=other/s.js style-src-attr=inline style-src-elem=inline style-src-elem=inline"
enforced=$(for t in $T form-action=other/form; do echo "$t"; done | LC_ALL=C sort | tr '\n' '+' | sed 's/+$//')
reported=$(for t in $T; do echo "$t?"; done | LC_ALL=C sort | tr '\n' '+' | sed 's/+$//')
check 1 "nonce+EvalError 01010 1 8/0 own $enforced" "a page is held to its policy"
check 2 "asked:" "what it refuses is not asked for"
check 3 "inline+fetched+nonce+handler+eval+url 11111 3 8/8 elsewhere $reported" "one that reports refuses nothing"
check 4 "asked: /p.png /s.js" "what is only told of is had"
check 5 "inline+fetched+nonce+handler+eval+url 11111 3 8/8 elsewhere" "a page with no policy"
check 6 "observed 2 /to:reports+json:p.png+/uri:csp-report:p.png" "a policy's reports are sent, and observed"
check 8 "frames 0/0/0/0 blank:img-src" "a page's policy holds the frames it makes, told of in theirs"
check 9 "asked:" "and what they name is not asked for"
check 10 "frames 8/8/8/8" "the same frames with no policy"
check 11 "asked: /blank.png /blob.png /js.png /srcdoc.png" "have their pictures"
[ $fail = 0 ] || { echo "$out" | tail -40; exit 1; }
exit 0
