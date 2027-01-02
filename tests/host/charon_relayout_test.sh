#!/bin/sh
#
# charon_relayout_test.sh — a page laid out again and again by its
# scripts keeps one tree of boxes.  A build's boxes point at their
# parents, so the tree a build replaced was freed only by the collector,
# which takes many seconds over a large heap: a script setting an
# element's class every 50 ms on a page of 3000 elements left 37 trees in
# 5 s and filled 1 GB in 10, and bbc.com/sport's advertising did it in
# 30.  Layout's discard now cuts a replaced tree's boxes from their
# parents, and they go at once.
#
# A page of 3000 elements whose script sets a class every 50 ms, for
# 20 s in a 384 MB heap: the pool refuses nothing, the heap stays under
# 200 MB, the boxes alive are under five trees' worth (it left 37), the script is
# still running at the end (it counts in the title), and the page before
# it is given back when it is left.  Then twenty loads asked for one
# after another, each overtaking the last: a page whose load was
# overtaken was dropped unclosed, and all twenty stayed (random clicking
# on links filled 1.5 GB so); now they are closed, and one is left.
# And a page of four frames shown five times: a frame's page, painted
# into its box, was dropped unclosed too (twenty pages left, 400 MB).
# And a page whose script asks where an element is and which matches a
# selector, left for a small page with no scripts: Layout answered the
# first from an index of every box of the tree, Style the second from a
# matcher holding the document, and each kept the page until another
# page's scripts asked the same (docs.python.org's os page left for
# about:blank: 85000 boxes and 31000 nodes for good).
# (Later two of page.b's notes of the last document with scripts kept it
# the same way, and this passed by fifty nodes, as half of what was alive
# after the page before, which was two documents: now a tenth.)
# And a page left while a task of its scripts runs, six times over:
# its realm is killed, so its engine's own shutdown never ran, and an
# engine holds itself (its tables of its own functions), freed only by
# the collector; each page's 200000 objects (160 MB) stayed until it
# came round, the third page had no room, and the pool refused.
# Skipped without python3.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "charon_relayout_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "charon_relayout_test: SKIP (no python3)"; exit 77; }
[ -f dis/wm/charon.dis ] || { echo "charon_relayout_test: SKIP (charon not built)"; exit 77; }

d=$(mktemp -d "${TMPDIR:-/tmp}/relayout.XXXXXX")
trap 'kill $srv 2>/dev/null; rm -rf "$d" "$ROOT/tmp/charon_relayout_test.sh"' EXIT
cat >"$d/serve.py" <<'PY'
import http.server
DIVS = "".join("<div class=c%d><span>item %d</span></div>" % (i % 7, i) for i in range(3000))
HEAD = "<!doctype html><title>%s</title><style>.c1{color:red}.c2 span{font-weight:bold}</style>"
PAGES = {
    "/plain": HEAD % "plain" + DIVS,
    "/frames": HEAD % "frames" + "".join("<iframe src=/plain width=300 height=200></iframe>" for i in range(4)),
    "/small": HEAD % "small" + "<p>small",
    "/asks": HEAD % "asks" + DIVS + "<script>var e=document.querySelector('.c3 span');var r=document.body.getBoundingClientRect();document.title='asked '+(e?1:0)+' '+(r.width>0?1:0);</script>",
    "/busy": HEAD % "busy" + "<p>busy<script>var keep=[];for(var i=0;i<200000;i++)keep.push({a:i,s:'x'+i});document.title='kept '+keep.length;setInterval(function(){var t=Date.now();while(Date.now()-t<400){}},10);</script>",
    "/toggle": HEAD % "toggle" + DIVS + "<script>var n=0;setInterval(function(){n++;document.body.firstChild.className='c'+(n%7);document.title='n'+n;},50);</script>",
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
cat >"$ROOT/tmp/charon_relayout_test.sh" <<SH
load std expr
bind -a '#I' /net
ndb/cs
webfs
fn heap { grep heap /dev/memory | sed 's/^ *//; s/ .*//' }
# the boxes alive: the largest count of one type of layout's
fn boxes { grep 'layout.dis type' /dev/heaptypes | sed 's/^ *//; s/ .*//' | sort -n | sed -n '\$p' }
# the documents' nodes alive: the largest count of one type of Dom's
fn nodes { grep 'dom.dis type' /dev/heaptypes | sed 's/^ *//; s/ .*//' | sort -n | sed -n '\$p' }
wm/charon -h $u/plain >[2] /dev/null &
n=0
while {! ftest -e '#scharon/fs' && ! ~ \$n 30} {sleep 1; n=\${expr \$n 1 +}}
mkdir -p /n/cc
mount -A '#scharon/fs' /n/cc
echo scripts on > /n/cc/ctl
sleep 5
echo R_BOXES0 \`{boxes}
echo open $u/toggle > /n/cc/ctl
sleep 10
echo R_TITLE1 \`{cat /n/cc/title}
sleep 10
echo R_TITLE2 \`{cat /n/cc/title}
echo R_HEAP \`{heap}
echo R_BOXES \`{boxes}
echo open $u/plain > /n/cc/ctl
sleep 8
echo R_AFTER \`{heap}
echo R_NODES0 \`{nodes}
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {echo open $u/plain > /n/cc/ctl}
sleep 15
echo R_NODES \`{nodes}
echo R_BURST \`{heap}
for i in 1 2 3 4 5 {echo open $u/frames > /n/cc/ctl; sleep 4}
echo open $u/plain > /n/cc/ctl
sleep 10
echo R_FNODES \`{nodes}
echo R_FHEAP \`{heap}
echo open $u/asks > /n/cc/ctl
sleep 6
echo R_ASKED \`{cat /n/cc/title}
echo open $u/small > /n/cc/ctl
sleep 10
echo R_ANODES \`{nodes}
echo R_ABOXES \`{boxes}
for i in 1 2 3 4 5 6 {echo open $u/busy > /n/cc/ctl; sleep 4; echo R_KEPT \`{cat /n/cc/title}}
echo R_KBUSY \`{heap}
echo open $u/small > /n/cc/ctl
sleep 4
echo R_KHEAP \`{heap}
echo R_END
SH
out=$(SDL_VIDEODRIVER=dummy with_timeout 280 "$EMU" -c1 -pheap=384m -pmain=256m -pimage=256m -g800x600 -r"$ROOT" /dis/sh.dis -c \
	"sh /tmp/charon_relayout_test.sh; echo halt > '#c/sysctl'" 2>&1)

failed=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failed=1; }
val() { echo "$out" | sed -n "s/^R_$1 //p" | tail -1; }
echo "$out" | grep -q '^R_END' || { fail "the run did not finish"; echo "$out" | tail -20 | sed 's/^/    /'; exit 1; }
if echo "$out" | grep -q 'pool heap: cannot allocate'; then
	fail "the pool refused an allocation"
else
	pass "the pool never refused an allocation"
fi
t1=$(val TITLE1 | sed 's/^n//'); t2=$(val TITLE2 | sed 's/^n//')
case "$t1/$t2" in
[0-9]*/[0-9]*) [ "$t2" -gt "$t1" ] && pass "the script ran on ($t1 changes, then $t2)" || fail "the script stopped at $t1";;
*) fail "the script did not run: titles '$(val TITLE1)' and '$(val TITLE2)'";;
esac
h=$(val HEAP)
[ -n "$h" ] && [ "$h" -lt 209715200 ] && pass "the heap after 20 s of it: $((h / 1048576)) MB" ||
	fail "the heap holds ${h:-?} bytes after 20 s"
b0=$(val BOXES0); b=$(val BOXES)
[ -n "$b0" ] && [ -n "$b" ] && [ "$b0" -gt 1000 ] && [ "$b" -lt $((5 * b0)) ] && pass "a few trees' boxes at most: $b of a type alive, $b0 for the page" ||
	fail "boxes alive: ${b:-?} of a type, ${b0:-?} for the page"
a=$(val AFTER)
[ -n "$a" ] && [ "$a" -lt 104857600 ] && pass "the page left is given back ($((a / 1048576)) MB)" ||
	fail "${a:-?} bytes held after the page was left"
n0=$(val NODES0); n=$(val NODES); h=$(val BURST)
[ -n "$n0" ] && [ -n "$n" ] && [ "$n0" -gt 1000 ] && [ "$n" -lt $((4 * n0)) ] && [ -n "$h" ] && [ "$h" -lt 157286400 ] &&
	pass "twenty loads each overtaken by the next leave no page behind ($n nodes alive, $n0 for a page; $((h / 1048576)) MB)" ||
	fail "after twenty loads overtaken: ${n:-?} nodes alive, ${n0:-?} for a page, ${h:-?} bytes"
n=$(val FNODES); h=$(val FHEAP)
[ -n "$n0" ] && [ -n "$n" ] && [ "$n" -lt $((4 * n0)) ] && [ -n "$h" ] && [ "$h" -lt 157286400 ] &&
	pass "a page of four frames shown five times leaves no frame's page behind ($n nodes alive; $((h / 1048576)) MB)" ||
	fail "after a page of four frames, five times: ${n:-?} nodes alive, ${n0:-?} for a page, ${h:-?} bytes"
t=$(val ASKED); n=$(val ANODES); b=$(val ABOXES)
[ "$t" = "asked 1 1" ] && [ -n "$n" ] && [ "$n" -lt $((n0 / 10)) ] && [ -n "$b" ] && [ "$b" -lt $((b0 / 2)) ] &&
	pass "a page whose script measured and selected is given back when left ($n nodes and $b boxes alive)" ||
	fail "after a page whose script measured and selected ('$t'): ${n:-?} nodes and ${b:-?} boxes alive, $n0 and $b0 for the page"
t=$(echo "$out" | grep -c '^R_KEPT kept 200000'); kb=$(val KBUSY); h=$(val KHEAP)
[ "$t" = 6 ] && [ -n "$h" ] && [ "$h" -lt 83886400 ] &&
	pass "six pages each left while its scripts ran: each ran, and no engine is left ($((${kb:-0} / 1048576)) MB with the last, $((h / 1048576)) MB after)" ||
	fail "six pages left while their scripts ran: $t ran whole, ${h:-?} bytes after"
[ $failed = 0 ] && { echo "ALL PASS"; exit 0; }
echo "$out" | tail -30 | sed 's/^/    /'
exit 1
