#!/bin/sh
#
# js_worker_test.sh — a page's web workers (lib/js/worker.js, browser.b's
# hworker): each a realm of its own, with a worker's global (no document,
# no window), started from a URL, a blob and as a module; what is posted
# cloned (every kind, cycles, a buffer shared by two views, NaN) and an
# ArrayBuffer transferred, detached here; a MessagePort given to a worker,
# and by it to a worker of its own, still joined to its other end; a
# stream given to one and read there; a BroadcastChannel heard in each;
# importScripts; an error nothing caught told to the page; close and
# terminate; the page's timers going on while a worker is busy; a canvas
# whose control a worker has, showing what it draws; a script of another
# origin refused, by its address and by a redirect; a shared worker one
# for all that ask for it by its script and name, and another by another
# name; no worker left when the page is.  Two loopback servers.  Skipped without python3.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "js_worker_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "js_worker_test: SKIP (no python3)"; exit 77; }
[ -f dis/tests/js/jspage.dis ] || { echo "js_worker_test: SKIP (tests not built)"; exit 77; }

d=$(mktemp -d "${TMPDIR:-/tmp}/worker.XXXXXX")
trap 'kill $srv 2>/dev/null; rm -rf "$d" "$ROOT/tmp/js_worker_test.sh"' EXIT
cat >"$d/serve.py" <<'PY'
import http.server, threading
FILES = {
'/page': ('text/html', r"""<!doctype html><title>start</title><body>
<canvas id=c width=20 height=20></canvas>
<script>
const out = [];
const OTHER = 'http://127.0.0.1:%d';
const reply = (w, m, t) => new Promise((ok) => { w.onmessage = (e) => ok(e.data); w.onerror = (e) => { e.preventDefault && e.preventDefault(); ok('ERROR ' + e.message); }; w.postMessage(m, t); });
const say = (k, v) => out.push(k + ':' + String(v).replaceAll(' ', '_'));
const step = async (k, f) => { try { say(k, await f()); } catch (e) { say(k, e.name); } };
onload = async () => {
	const w = new Worker('/w.js', {name: 'one'});
	await step('scope', () => reply(w, 'scope'));
	await step('clone', async () => {
		const b = new ArrayBuffer(4), v = {n: NaN, z: -0, u: undefined, big: 12n, d: new Date(5), r: /x/gi, m: new Map([[1, {a: 1}]]), s: new Set(['q']),
			p: new Uint8Array(b, 1, 2), q: new Uint16Array(b), e: new RangeError('bad'), sp: [1, , 3], t: 'a\u0000\u00e9\u{1F600}\ud800', b: new Blob(['hey'])};
		v.self = v;
		const r = await reply(w, {op: 'clone', v});
		r.q[0] = 0x0201;
		return [Number.isNaN(r.n), Object.is(r.z, -0), 'u' in r && r.u === undefined, r.big === 12n, r.d.getTime() === 5, String(r.r) === '/x/gi', r.m.get(1).a === 1,
			r.s.has('q'), r.p[0] === 2, r.p.length === 2, r.e instanceof RangeError && r.e.message === 'bad', r.sp.length === 3 && !(1 in r.sp), r.t === v.t, r.self === r, await r.b.text() === 'hey', r !== v]
			.map(Number).join('');
	});
	await step('transfer', async () => { const b = new Uint8Array([7, 8]).buffer; const r = await reply(w, {op: 'sum', b}, [b]); return r + ',' + b.byteLength; });
	await step('function', () => reply(w, () => 1));
	await step('import', () => reply(w, 'import'));
	await step('fetch', () => reply(w, 'fetch'));
	await step('port', () => {
		const ch = new MessageChannel();
		w.postMessage({op: 'port', p: ch.port2}, [ch.port2]);
		return new Promise((ok) => { ch.port1.onmessage = (e) => ok(e.data); ch.port1.postMessage('over'); });
	});
	await step('nested', () => {
		const ch = new MessageChannel();
		w.postMessage({op: 'nested', p: ch.port2}, [ch.port2]);
		return new Promise((ok) => { ch.port1.onmessage = (e) => ok(e.data); ch.port1.postMessage('deep'); });
	});
	await step('stream', () => { const r = new ReadableStream({start(c) { c.enqueue('a'); c.enqueue(new Uint8Array([7])); c.close(); }}); return reply(w, {op: 'stream', r}, [r]); });
	await step('broadcast', async () => {
		const c = new BroadcastChannel('b'), l = [], w2 = new Worker('/w.js');
		await reply(w2, 'scope');
		const done = new Promise((ok) => { c.onmessage = (e) => { l.push(e.data); l.length === 2 && ok(); }; });
		await reply(w, 'listen'); await reply(w2, 'listen');
		c.postMessage('x');
		await done;
		w2.terminate();
		return l.join();
	});
	await step('error', () => reply(w, 'throw'));
	await step('blob', () => reply(new Worker(URL.createObjectURL(new Blob(['onmessage = (e) => postMessage(e.data + location.protocol)']))), 'b'));
	await step('module', () => reply(new Worker('/m.js', {type: 'module'}), 21));
	await step('busy', async () => {
		let n = 0;
		const t = setInterval(() => n++, 20), t0 = Date.now(), r = await reply(w, 'busy');
		clearInterval(t);
		return r + ',' + (n > 10);
	});
	await step('canvas', async () => {
		const o = c.transferControlToOffscreen();
		await reply(w, {op: 'draw', o}, [o]);
		await new Promise((ok) => setTimeout(ok, 300));
		const k = document.createElement('canvas').getContext('2d');
		k.drawImage(c, 0, 0);
		return [...k.getImageData(5, 5, 1, 1).data].join('.');
	});
	await step('closed', async () => { const x = new Worker('/close.js'); const r = await reply(x, 1); return r + ',' + await Promise.race([reply(x, 2), new Promise((ok) => setTimeout(() => ok('silent'), 500))]); });
	await step('terminated', async () => { const x = new Worker('/w.js'); await reply(x, 'scope'); x.terminate(); return Promise.race([reply(x, 'scope'), new Promise((ok) => setTimeout(() => ok('silent'), 500))]); });
	await step('other', () => { new Worker(OTHER + '/w.js'); return 'made'; });
	await step('redirected', () => reply(new Worker('/r.js'), 'scope').then((r) => String(r).slice(0, 5)));
	await step('missing', () => reply(new Worker('/none.js'), 'scope').then((r) => String(r).slice(0, 5)));
	const ask = (name) => { const s = new SharedWorker('/s.js', name); return new Promise((ok) => { s.onerror = () => ok('ERROR'); s.port.onmessage = (e) => ok(e.data); s.port.postMessage('n'); }); };
	await step('shared', async () => [await ask('a'), await ask('a'), await ask('b')].join());
	await step('sharedmissing', () => new Promise((ok) => { new SharedWorker('/none.js').onerror = () => ok('ERROR'); }));
	document.title = out.join(' ');
};
</script></body>"""),
'/w.js': ('text/javascript', r"""
onmessage = async (e) => {
	const m = e.data;
	if (m === 'scope')
		return postMessage([typeof document, typeof window, self === globalThis, self instanceof DedicatedWorkerGlobalScope, name, location.pathname, typeof localStorage].join());
	if (m === 'import') { importScripts('/lib1.js', '/lib2.js'); return postMessage(lib1() + lib2); }
	if (m === 'listen') { const c = new BroadcastChannel('b'); c.onmessage = (e) => { if (e.data === 'x') c.postMessage('heard ' + e.data); }; return postMessage(1); }
	if (m === 'fetch') return postMessage(await (await fetch('/text')).text());
	if (m === 'throw') { setTimeout(() => { throw new Error('from worker'); }, 0); return; }
	if (m === 'busy') { const t = Date.now(); let n = 0; while (Date.now() - t < 1500) n++; return postMessage('done'); }
	if (m.op === 'clone') return postMessage(m.v);
	if (m.op === 'sum') { const a = new Uint8Array(m.b); return postMessage(a[0] + a[1]); }
	if (m.op === 'port') { m.p.onmessage = (e) => m.p.postMessage('port ' + e.data); return; }
	if (m.op === 'stream') { let s = ''; for await (const x of m.r) s += x; return postMessage(s); }
	if (m.op === 'nested') { const w = new Worker('/n.js'); w.postMessage(m.p, [m.p]); return; }
	if (m.op === 'draw') { const x = m.o.getContext('2d'); x.fillStyle = 'rgb(10, 20, 30)'; x.fillRect(0, 0, 10, 10); return postMessage('drawn'); }
};
"""),
'/s.js': ('text/javascript', "let n = 0; onconnect = (e) => { n++; const p = e.ports[0]; p.onmessage = () => p.postMessage(name + n + (self instanceof SharedWorkerGlobalScope) + typeof postMessage); };"),
'/n.js': ('text/javascript', "onmessage = (e) => { const p = e.data; p.onmessage = (e) => p.postMessage('nested ' + e.data); };"),
'/m.js': ('text/javascript', "import {twice} from './twice.js'; onmessage = (e) => postMessage(twice(e.data));"),
'/twice.js': ('text/javascript', "export const twice = (x) => 2 * x;"),
'/close.js': ('text/javascript', "onmessage = (e) => { postMessage('got' + e.data); close(); };"),
'/lib1.js': ('text/javascript', "function lib1() { return 'one+'; }"),
'/lib2.js': ('text/javascript', "var lib2 = 'two';"),
'/text': ('text/plain', 'some text'),
'/empty': ('text/html', '<!doctype html><title>empty</title><script>1</script>'),
}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, f, *a): pass
    def do_GET(self):
        if self.path == '/r.js':
            self.send_response(302)
            self.send_header('Location', 'http://127.0.0.1:%d/w.js' % other.server_address[1])
            self.send_header('Content-Length', '0')
            return self.end_headers()
        if self.path not in FILES:
            return self.send_error(404)
        t, b = FILES[self.path]
        b = b.replace('%d', str(other.server_address[1])).encode()
        self.send_response(200)
        self.send_header('Content-Type', t)
        self.send_header('Content-Length', str(len(b)))
        self.send_header('Access-Control-Allow-Origin', '*')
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
cat >"$ROOT/tmp/js_worker_test.sh" <<SH
load std
bind -a '#I' /net
ndb/cs
webfs
/dis/tests/js/jspage.dis -k -w 12000 http://127.0.0.1:$port/page
sleep 6
echo R_JS \`{ps | grep ' Js\$' | wc -l}
SH
out=$(SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
	"sh /tmp/js_worker_test.sh; echo halt > '#c/sysctl'" 2>&1)
got=$(echo "$out" | sed -n 's/^title: //p' | tail -1)

failed=0
check() {
	case " $got " in
	*" $1:$2 "*) echo "PASS: $3";;
	*) echo "FAIL: $3: want $1:$2"; failed=1;;
	esac
}
check scope undefined,undefined,true,true,one,/w.js,undefined "a worker has a global of its own"
check clone 1111111111111111 "values are cloned"
check transfer 15,0 "an ArrayBuffer is transferred"
check function DataCloneError "a function is not cloned"
check import one+two "importScripts"
check fetch some_text "a worker fetches"
check port port_over "a port given to a worker is joined to its other end"
check nested nested_deep "and one it gave to a worker of its own"
check stream a7 "a stream given to a worker is read there"
check broadcast heard_x,heard_x "a BroadcastChannel is heard in each worker, and they in the page"
check error ERROR_Uncaught_Error:_from_worker "an error in a worker is told to its page"
check blob bblob: "a worker from a blob"
check module 42 "a module worker"
check busy done,true "the page goes on while a worker is busy"
check canvas 10.20.30.255 "a worker draws on the page's canvas"
check closed got1,silent "a worker closed takes no more"
check terminated silent "nor does one terminated"
check other SecurityError "another origin's script is refused"
check redirected ERROR "and one the page's own address was redirected to"
check missing ERROR "a script that is not there is an error"
check shared a1trueundefined,a2trueundefined,b1trueundefined "a shared worker is one for all that ask for it by its name"
check sharedmissing ERROR "one whose script is not there is an error"
case "$out" in
*"R_JS 0"*) echo "PASS: nothing is left of the page's realms";;
*) echo "FAIL: engines left once the page was: $(echo "$out" | sed -n 's/^R_JS //p')"; failed=1;;
esac
[ $failed = 0 ] && { echo "ALL PASS"; exit 0; }
echo "$got" | tr ' ' '\n' >&2
echo "$out" | grep -v '^title: ' | tail -12 >&2
exit 1
