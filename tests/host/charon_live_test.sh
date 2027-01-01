#!/bin/sh
#
# charon_live_test.sh — a page's scripts are given an answer as it comes
# (webclient's requestlive, webfs's and originfs's "live on", jsdom.b's
# live fetches, lib/js/fetch.js, lib/js/events.js), against a loopback
# server that sends a body in pieces, each when it is asked to: fetch()
# is kept once the header has come and its stream gives each piece before
# the next is sent; text() waits for them all; a body cut short is an
# error; a clone has the same bytes; an XMLHttpRequest is told of its
# header, its progress and its end, and a character cut in two by a
# piece's end is not shown until it is whole; an abort before the header,
# in the body and by xhr.abort(), a stream cancelled and a page left each
# close the connection, as the server sees; an EventSource has each event
# as it is sent, asks again with the last event's id when the connection
# ends, and close() closes it.  And a style sheet a script links or imports,
# in the document or in a shadow tree, that the server keeps back: the
# script asks for a style and goes on, and what it is for has its style when
# its load is told of.  Skipped without python3.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "charon_live_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "charon_live_test: SKIP (no python3)"; exit 77; }
[ -f dis/tests/js/jspage.dis ] || { echo "charon_live_test: SKIP (tests not built)"; exit 77; }

d=$(mktemp -d "${TMPDIR:-/tmp}/live.XXXXXX")
trap 'kill $srv 2>/dev/null; rm -rf "$d" "$ROOT/tmp/charon_live_test.sh"' EXIT
cat >"$d/serve.py" <<'PY'
import http.server, select, socket, threading, time, urllib.parse
PAGE = r"""<!doctype html><title>start</title><script>
const wait = (ms) => new Promise((ok) => setTimeout(ok, ms));
const go = (id) => fetch('/go?' + id).then((r) => r.text());	// lets the server send its next piece
const gone = async (id) => {	// whether the server has seen the connection close
	for (let i = 0; i < 40; i++) {
		if (await fetch('/gone?' + id).then((r) => r.text()) === 'yes')
			return 'closed';
		await wait(50);
	}
	return 'open';
};
const S = (b) => new TextDecoder().decode(b), said = [];
const T = {
	async stream() {
		const r = await fetch('/parts?a'), g = r.body.getReader(), l = [r.status];
		for (let i = 0; i < 3; i++) {
			await go('a');
			l.push(S((await g.read()).value));
		}
		await go('a');
		l.push((await g.read()).done);
		return l.join();
	},
	async text() {
		const r = await fetch('/parts?b');
		let got = null;
		const p = r.text().then((s) => got = s);
		await go('b');
		await wait(100);
		const early = got;
		for (let i = 0; i < 3; i++)
			await go('b');
		await p;
		return early + ',' + got + ',' + r.bodyUsed;
	},
	async clone() {
		const r = await fetch('/parts?c'), k = r.clone();
		for (let i = 0; i < 4; i++)
			await go('c');
		return await r.text() + ',' + await k.text();
	},
	async cut() {
		const r = await fetch('/cut?d'), p = r.text().catch((e) => e.name);
		await go('d');
		return r.status + ',' + await p;
	},
	async xhr() {
		const x = new XMLHttpRequest(), l = [];
		x.onreadystatechange = () => l.push(x.readyState + ':' + x.responseText);
		x.onload = () => l.push('load');
		x.open('GET', '/runes?e');
		const end = new Promise((ok) => x.onloadend = ok);
		x.send();
		await wait(300);
		for (let i = 0; i < 3; i++) {
			await go('e');
			await wait(200);
		}
		await end;
		return l.filter((v, i) => v !== l[i - 1]).join();
	},
	async abort() {
		const l = [];
		for (const [at, id] of [['/never', 'f'], ['/parts', 'g']]) {
			const c = new AbortController(), p = fetch(at + '?' + id, {signal: c.signal});
			let r = null;
			if (id === 'g') {
				r = await p;
				await go('g');
			} else
				await wait(300);
			c.abort();
			l.push(await (r ? r.text() : p).then(() => 'kept', (e) => e.name), await gone(id));
		}
		const x = new XMLHttpRequest();
		x.open('GET', '/parts?h');
		x.send();
		await wait(300);
		x.abort();
		l.push(x.readyState, await gone('h'));
		const r = await fetch('/parts?i');
		await r.body.cancel();
		l.push(await gone('i'));
		return l.join();
	},
	async events() {
		const s = new EventSource('/events?j'), l = [];
		s.onopen = () => l.push('open');
		s.onerror = () => l.push('error' + s.readyState);
		s.onmessage = (e) => l.push(e.data.replace('\n', '/') + '#' + e.lastEventId);
		s.addEventListener('odd', (e) => l.push('odd:' + e.data));
		await wait(300);
		await go('j');
		await wait(200);
		const early = l.length;
		await go('j');	// and that connection ends
		await wait(500);
		await go('j');
		await wait(200);
		s.close();
		return early + ',' + l.join() + ',' + s.readyState + ',' + await gone('j');
	},
	async sheets() {	// a sheet that has not come holds no script, and styles what it is for once it has
		const l = [], tree = () => {
			const h = document.createElement('div');
			document.body.append(h);
			return h.attachShadow({mode: 'open'});
		};
		for (const [id, root, how] of [['k', document.body, 'link'], ['l', tree(), 'link'], ['m', tree(), 'import'], ['n', document.body, 'import']]) {
			const b = document.createElement('b'), e = document.createElement(how === 'link' ? 'link' : 'style');
			b.className = id;
			if (how === 'link')
				(e.rel = 'stylesheet', e.href = '/sheet?' + id);
			else
				e.textContent = '@import "/sheet?' + id + '";';
			const colour = () => getComputedStyle(b).color === 'rgb(4, 5, 6)';
			const told = new Promise((ok) => e.onload = () => ok(colour()));
			const from = performance.now();
			root.append(b, e);
			const early = colour();
			await wait(100);
			const held = performance.now() - from > 2500;
			await go(id);
			l.push((held ? 'held' : 'on') + (early ? '!' : '') + (await told ? '+styled' : '+not'));
		}
		return l.join();
	},
};
onload = async () => {
	for (const k in T)
		said.push(k + '=' + await Promise.race([T[k]().catch((e) => e + ''), wait(12000).then(() => 'never')]));
	document.title = said.join(' ');
};
</script>"""
LEAVE = """<!doctype html><title>left</title><script>fetch('/parts?z'); new EventSource('/events?y'); setTimeout(() => location.href = '/between', 800);</script>"""
LATE = """<!doctype html><title>late</title><div id=host>x</div><script>	// (the page has no other sheet, and nothing waits for this one)
host.attachShadow({mode: 'open'}).innerHTML = '<style>@import "/sheet?q";</style><b class=q>y</b>';
setTimeout(() => { fetch('/go?q'); let n = 0; const t = setInterval(() => {
	const c = getComputedStyle(host.shadowRoot.querySelector('b')).color;
	if (c === 'rgb(4, 5, 6)' || ++n > 50) { clearInterval(t); document.title = 'late ' + c; }
}, 100); }, 100);</script>"""
sems, gones, lastid = {}, {}, {}
lock = threading.Lock()
def sem(i):
    with lock:
        return sems.setdefault(i, threading.Semaphore(0))
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, f, *a): pass
    def hungup(self):
        r, _, _ = select.select([self.connection], [], [], 0)
        if not r: return False
        try: return self.connection.recv(1, socket.MSG_PEEK) == b''
        except OSError: return True
    def wait(self, i):  # until it may go on; False if the other end goes first
        s = sem(i)
        for _ in range(1200):
            if s.acquire(timeout=0.05): return True
            if self.hungup():
                gones[i] = True
                return False
        return False
    def head(self, t, n=None):
        self.send_response(200)
        self.send_header('Content-Type', t)
        if n is None:
            self.send_header('Transfer-Encoding', 'chunked')
        else:
            self.send_header('Content-Length', str(n))
        self.end_headers()
    def chunk(self, b):
        self.wfile.write(b'%x\r\n%s\r\n' % (len(b), b))
        self.wfile.flush()
    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        p, i = u.path, u.query
        if p in ('/page', '/leave', '/left', '/late'):
            b = {'/page': PAGE, '/leave': LEAVE, '/late': LATE}.get(p, '<title>%s %s</title>' % (gones.get('z'), gones.get('y'))).encode()
            if p == '/left':
                for _ in range(100):
                    if gones.get('z') and gones.get('y'): break
                    time.sleep(0.1)
                b = ('<title>%s %s</title>' % (gones.get('z'), gones.get('y'))).encode()
            self.head('text/html', len(b))
            self.wfile.write(b)
        elif p == '/between':
            b = b'<title>between</title><script>setTimeout(() => location.href = "/left", 300)</script>'
            self.head('text/html', len(b))
            self.wfile.write(b)
        elif p in ('/go', '/gone'):
            if p == '/go': sem(i).release()
            b = b'yes' if gones.get(i) else b'no'
            self.head('text/plain', len(b))
            self.wfile.write(b)
        elif p == '/sheet':
            for _ in range(60):  # until the page says, or 3 s (a page that is held cannot)
                if sem(i).acquire(timeout=0.05):
                    sem(i).release()  # (each who asks for it)
                    break
            b = b'b.%s { color: rgb(4, 5, 6) }' % i.encode()
            self.head('text/css', len(b))
            self.wfile.write(b)
        elif p == '/never':
            self.wait(i)
            self.close_connection = True
        elif p in ('/parts', '/runes'):
            l = [b'one', b'two', b'three'] if p == '/parts' else ['a\u20ac'.encode()[:2], '\u20ac'.encode()[1:] + b'b']
            self.head('text/plain;charset=utf-8')
            for x in l:
                if not self.wait(i): break
                self.chunk(x)
            else:
                if self.wait(i):
                    self.wfile.write(b'0\r\n\r\n')
                    return
            self.close_connection = True
        elif p == '/cut':
            self.head('text/plain', 100)
            self.wfile.write(b'some')
            self.wfile.flush()
            self.wait(i)
            self.close_connection = True
        elif p == '/events':
            again = self.headers.get('Last-Event-ID')
            self.head('text/event-stream')
            if again is None:
                self.chunk(b'retry: 100\nid: 1\ndata: first\ndata: line\n\n')
                if self.wait(i):
                    self.chunk(b'event: odd\r\ndata:x\r\n\r\ndata: not')
                    if self.wait(i):
                        self.wfile.write(b'0\r\n\r\n')
            else:
                self.chunk(b'data: again after ' + again.encode() + b'\n\n')
                while self.wait(i):
                    self.chunk(b': still here\n')
            self.close_connection = True
        else:
            self.send_error(404)
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
s.daemon_threads = True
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
cat >"$ROOT/tmp/charon_live_test.sh" <<SH
load std
bind -a '#I' /net
ndb/cs
webfs
/dis/tests/js/jspage.dis -k -w 60000 http://127.0.0.1:$port/page
/dis/tests/js/jspage.dis -k -w 15000 http://127.0.0.1:$port/leave
/dis/tests/js/jspage.dis -k -w 8000 http://127.0.0.1:$port/late
SH
fail=0
for c in 1 0; do
	out=$(SDL_VIDEODRIVER=dummy with_timeout 180 "$EMU" -c$c -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
		"sh /tmp/charon_live_test.sh; echo halt > '#c/sysctl'" 2>&1)
	echo "$out" | sed -n 's/^title: //p' >"$d/titles"
	check() {	# line, what it is to have, what it says
		if sed -n "$1p" "$d/titles" | tr ' ' '~' | grep -qF "$(echo "$2" | tr ' ' '~')"; then
			echo "PASS: $3 (-c$c)"
		else
			echo "FAIL: $3 (-c$c)"
			echo "  want: $2"
			echo "  got:  $(sed -n "$1p" "$d/titles")"
			fail=1
		fi
	}
	check 1 "stream=200,one,two,three,true" "a stream has each piece as it is sent"
	check 1 "text=null,onetwothree,true" "text() waits for the end"
	check 1 "clone=onetwothree,onetwothree" "a clone has the same"
	check 1 "cut=200,TypeError" "a body cut short is an error"
	check 1 "xhr=1:,2:,3:a,3:a€b,4:a€b,load" "an XMLHttpRequest is told as it comes"
	check 1 "abort=AbortError,closed,AbortError,closed,0,closed,closed" "what is given up is hung up on"
	check 1 "events=3,open,first/line#1,odd:x,error0,open,again after 1#1,2,closed" "an EventSource"
	check 1 "sheets=on+styled,on+styled,on+styled,on+styled" "a style sheet that has not come holds no script, a shadow tree's too, and styles when it has"
	check 2 "True True" "a page left hangs up"
	check 3 "late rgb(4, 5, 6)" "a shadow tree's sheet, the only one of its page, styles when it comes"
	[ $fail = 0 ] || { echo "$out" | tail -40; exit 1; }
	[ $c = 0 ] && break
	kill $srv
	python3 "$d/serve.py" >"$d/port" &
	srv=$!
	sleep 1
	port=$(cat "$d/port")
	sed -i "s/127.0.0.1:[0-9]*/127.0.0.1:$port/" "$ROOT/tmp/charon_live_test.sh"
done
exit $fail
