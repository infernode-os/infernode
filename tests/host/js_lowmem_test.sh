#!/bin/sh
#
# js_lowmem_test.sh — a page whose scripts fill the emulator's heap are
# stopped before it is full, and what they held is given back.  The heap
# is one pool, every program's: bbc.com/news, some loads, made 830,000
# objects in five seconds, the pool (1 GB) refused the page's pictures
# and Tk's own process, and the realm, its task failed, ran on holding
# all of it.  Now the browser watches the pool (Browser's memwatch) and
# the engine ends a realm that holds much and asks for more
# (Js's lowmemcheck); a realm the pool itself refused ends too.
#
# In a 256 MB heap: a page that makes objects for ever from a timer, and
# one that does it in a single task, are each stopped with the pool
# never refusing anything; the console says so; the heap is back under a
# quarter within seconds, with none of the realm's processes left; the
# page stays shown; the next page's script runs.  Skipped without python3.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "js_lowmem_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "js_lowmem_test: SKIP (no python3)"; exit 77; }
[ -f dis/wm/charon.dis ] || { echo "js_lowmem_test: SKIP (charon not built)"; exit 77; }

d=$(mktemp -d "${TMPDIR:-/tmp}/lowmem.XXXXXX")
trap 'kill $srv 2>/dev/null; rm -rf "$d" "$ROOT/tmp/js_lowmem_test.sh"' EXIT
cat >"$d/serve.py" <<'PY'
import http.server
HOG = "var a=[];function fill(n){for(var i=0;i<n;i++)a.push({x:i,y:[i,i],s:'s'+a.length});}"
PAGES = {
    "/ok": "<!doctype html><title>start</title><p>fine</p><script>document.title='ran';</script>",
    "/timer": "<!doctype html><title>timer</title><p>shown</p><script>" + HOG + "function f(){fill(20000);setTimeout(f,0);}f();</script>",
    "/task": "<!doctype html><title>task</title><p>shown</p><script>" + HOG + "for(;;)fill(20000);</script>",
}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, f, *a):
        pass
    def do_GET(self):
        if self.path not in PAGES:
            return self.send_error(404)
        b = PAGES[self.path].encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
python3 "$d/serve.py" >"$d/port" &
srv=$!
i=0
while [ ! -s "$d/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
port=$(cat "$d/port")
[ -n "$port" ] || { echo "FAIL: the server did not start"; exit 1; }
u="http://127.0.0.1:$port"

mkdir -p "$ROOT/tmp"
cat >"$ROOT/tmp/js_lowmem_test.sh" <<SH
load std expr
bind -a '#I' /net
ndb/cs
webfs
fn heap { grep heap /dev/memory | sed 's/^ *//; s/ .*//' }
fn hog {
	echo open $u/\$1 > /n/cc/ctl
	n=0
	while {! grep -s 'stopped' /n/cc/console >[2] /dev/null && ! ~ \$n 60} {sleep 1; n=\${expr \$n 1 +}}
	echo R_\$1^_CONSOLE \`{grep 'stopped' /n/cc/console}
	echo R_\$1^_TITLE \`{cat /n/cc/title}
	echo R_\$1^_TEXT \`{cat /n/cc/text}
	sleep 8
	echo R_\$1^_HEAP \`{heap}
	echo R_\$1^_JS \`{ps | grep 'Js' | wc -l}
	echo open $u/ok > /n/cc/ctl
	n=0
	while {! ~ \`{cat /n/cc/title} ran && ! ~ \$n 20} {sleep 1; n=\${expr \$n 1 +}}
	echo R_\$1^_NEXT \`{cat /n/cc/title}
}
wm/charon -h $u/ok >[2] /dev/null &
n=0
while {! ftest -e '#scharon/fs' && ! ~ \$n 30} {sleep 1; n=\${expr \$n 1 +}}
mkdir -p /n/cc
mount -A '#scharon/fs' /n/cc
echo scripts on > /n/cc/ctl
hog timer
hog task
echo R_END
SH
out=$(SDL_VIDEODRIVER=dummy with_timeout 240 "$EMU" -c1 -pheap=256m -pmain=256m -pimage=256m -g800x600 -r"$ROOT" /dis/sh.dis -c \
	"sh /tmp/js_lowmem_test.sh; echo halt > '#c/sysctl'" 2>&1)

failed=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failed=1; }
val() { echo "$out" | sed -n "s/^R_$1 //p" | tail -1; }
echo "$out" | grep -q '^R_END' || { fail "the run did not finish"; echo "$out" | tail -20 | sed 's/^/    /'; exit 1; }
# (the page's own processes are refused past seven eighths: prog(3)'s restricted)
if echo "$out" | grep 'pool heap: cannot allocate' | grep -qv 'restricted Prog'; then
	fail "the pool refused an allocation: $(echo "$out" | grep 'pool heap: cannot allocate' | grep -cv 'restricted Prog') times"
else
	pass "the pool refused an allocation to nothing but the page"
fi
for p in timer task; do
	case "$(val ${p}_CONSOLE)" in
	*stopped*) pass "$p: the scripts were stopped, and the console says so";;
	*) fail "$p: the scripts were not stopped";;
	esac
	[ "$(val ${p}_TITLE)" = "$p" ] && [ "$(val ${p}_TEXT)" = shown ] && pass "$p: the page is still shown" ||
		fail "$p: the page is title '$(val ${p}_TITLE)' text '$(val ${p}_TEXT)'"
	h=$(val ${p}_HEAP)
	[ -n "$h" ] && [ "$h" -lt 67108864 ] && pass "$p: the heap was given back ($((h / 1048576)) MB of 256 in use)" ||
		fail "$p: the heap holds ${h:-?} bytes after the scripts were stopped"
	[ "$(val ${p}_JS)" = 0 ] && pass "$p: none of the realm's processes is left" ||
		fail "$p: $(val ${p}_JS) of the realm's processes left"
	[ "$(val ${p}_NEXT)" = ran ] && pass "$p: the next page's script runs" ||
		fail "$p: the next page's title is '$(val ${p}_NEXT)'"
done
[ $failed = 0 ] && { echo "ALL PASS"; exit 0; }
echo "$out" | tail -30 | sed 's/^/    /'
exit 1
