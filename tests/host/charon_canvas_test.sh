#!/bin/sh
#
# charon_canvas_test.sh — a page's scripts draw on a canvas and read it
# back (lib/js/canvas.js, browser.b's canvasop), and may not read another
# origin's picture through one: a canvas it was drawn on, one that canvas
# was drawn on, one filled with a pattern of it, an ImageBitmap of it and
# an image of the page's own origin that was redirected to the other each
# refuse getImageData, toDataURL and toBlob with a SecurityError; the
# page's own picture, and the other origin's when it was sent with
# Access-Control-Allow-Origin and asked for with crossorigin, are read.
# A picture asked for with crossorigin and sent without that header is
# not.  Two loopback servers.  Skipped without python3.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "charon_canvas_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "charon_canvas_test: SKIP (no python3)"; exit 77; }
[ -f dis/tests/js/jspage.dis ] || { echo "charon_canvas_test: SKIP (tests not built)"; exit 77; }

d=$(mktemp -d "${TMPDIR:-/tmp}/canvas.XXXXXX")
trap 'kill $srv 2>/dev/null; rm -rf "$d" "$ROOT/tmp/charon_canvas_test.sh"' EXIT
cat >"$d/serve.py" <<'PY'
import http.server, struct, threading, zlib
def chunk(t, d): return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
PNG = (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 8, 8, 8, 2, 0, 0, 0)) +
       chunk(b'IDAT', zlib.compress((b'\0' + b'\x99\x33\x66' * 8) * 8)) + chunk(b'IEND', b''))
PAGE = r"""<!doctype html><title>start</title>
<script>
const out = [];
const OTHER = 'http://127.0.0.1:%d';
const canvas = () => { const c = document.createElement('canvas'); c.width = c.height = 8; return c; };
const picture = (src, cors) => new Promise((ok) => {
	const i = new Image();
	if (cors !== undefined)
		i.crossOrigin = cors;
	i.onload = () => ok(i);
	i.onerror = () => ok(null);
	i.src = src;
	document.body.appendChild(i);
});
function tried(f) { try { return f(); } catch (e) { return e.name; } }
function read(name, c) {
	const x = c.getContext('2d');
	const px = tried(() => [...x.getImageData(2, 2, 1, 1).data].join('.'));
	const url = tried(() => c.toDataURL().slice(0, 14));
	const blob = tried(() => { c.toBlob(() => {}); return 'ok'; });
	out.push(name + ':' + px + ',' + url + ',' + blob);
}
const on = (draw) => { const c = canvas(); draw(c.getContext('2d')); return c; };
onload = async () => {
	read('fill', on((x) => { x.fillStyle = 'rgb(1, 2, 3)'; x.fillRect(0, 0, 4, 4); }));
	const put = on((x) => { const d = x.createImageData(8, 8); d.data.forEach((v, i) => d.data[i] = i % 4 === 3 ? 255 : 77); x.putImageData(d, 0, 0); });
	read('put', put);
	const own = await picture('/p.png');
	read('own', on((x) => x.drawImage(own, 0, 0)));
	const other = await picture(OTHER + '/p.png');
	const t = on((x) => x.drawImage(other, 0, 0));
	read('other', t);
	read('copied', on((x) => x.drawImage(t, 0, 0)));
	read('pattern', on((x) => { x.fillStyle = x.createPattern(other, 'repeat'); x.fillRect(0, 0, 8, 8); }));
	const b = await createImageBitmap(other);
	read('bitmap', on((x) => x.drawImage(b, 0, 0)));
	const r = await picture('/redirect.png');
	read('redirected', on((x) => x.drawImage(r, 0, 0)));
	const k = await picture(OTHER + '/cors.png', 'anonymous');
	read('cors', on((x) => x.drawImage(k, 0, 0)));
	const n = await picture(OTHER + '/p.png?refused', 'anonymous');
	read('nocors', on((x) => { if (n) x.drawImage(n, 0, 0); }));
	t.width = 8;
	read('cleared', t);
	document.title = out.join(' ');
};
</script><body></body>"""
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, f, *a): pass
    def do_GET(self):
        p = self.path.split('?')[0]
        if p == '/redirect.png':
            self.send_response(302)
            self.send_header('Location', 'http://127.0.0.1:%d/p.png' % other.server_address[1])
            self.send_header('Content-Length', '0')
            return self.end_headers()
        if p == '/page':
            t, b = 'text/html', (PAGE.replace('%d', str(other.server_address[1]))).encode()
        elif p in ('/p.png', '/cors.png'):
            t, b = 'image/png', PNG
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', t)
        self.send_header('Content-Length', str(len(b)))
        if p == '/cors.png':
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
cat >"$ROOT/tmp/charon_canvas_test.sh" <<SH
load std
bind -a '#I' /net
ndb/cs
webfs
/dis/tests/js/jspage.dis -k -w 6000 http://127.0.0.1:$port/page
SH
out=$(SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
	"sh /tmp/charon_canvas_test.sh; echo halt > '#c/sysctl'" 2>&1)
got=$(echo "$out" | sed -n 's/^title: //p' | tail -1)

failed=0
check() {
	case " $got " in
	*" $1:$2 "*) echo "PASS: $3";;
	*) echo "FAIL: $3: want $1:$2"; failed=1;;
	esac
}
no=SecurityError,SecurityError,SecurityError
check fill 1.2.3.255,data:image/png,ok "what a script drew is read back"
check put 77.77.77.255,data:image/png,ok "pixels put are read back"
check own 153.51.102.255,data:image/png,ok "the page's own picture is read"
check other $no "another origin's picture is not read"
check copied $no "nor through a second canvas"
check pattern $no "nor as a pattern"
check bitmap $no "nor as an ImageBitmap"
check redirected $no "nor when the page's own address was redirected to it"
check cors 153.51.102.255,data:image/png,ok "one sent for any origin and asked for with crossorigin is read"
case "$got" in
*"nocors:153."*) echo "FAIL: a picture sent without Access-Control-Allow-Origin was read"; failed=1;;
*) echo "PASS: one asked for with crossorigin and sent without the header is not";;
esac
check cleared 0.0.0.0,data:image/png,ok "a canvas made anew is read again"
[ $failed = 0 ] && { echo "ALL PASS"; exit 0; }
echo "title: $got" | tr ' ' '\n' >&2
echo "$out" | tail -8 >&2
exit 1
