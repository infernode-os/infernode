#!/bin/sh
#
# charon_scriptimg_test.sh — an image a page's script puts in after the
# page loaded is fetched and shown.  The page's images were sent for
# once, as it loaded; one a script added later (JSTOR's logo, in a header
# its script makes, a data: URL) was never fetched and its alt text was
# shown in its place.  A data: SVG and a file's, each 40 by 40 and given
# no size by CSS, put in by a timer: laid out 40 by 40 once fetched.
#
# And an image tells the page's scripts when it has come.  An img's
# complete was always true and its natural size always 0, which is how a
# broken image looks, and no load or error event was ever sent: BBC,
# which lays a grey placeholder over each picture until its load event
# (or until complete with a natural width), showed no pictures with
# scripts on.  Here an image in the markup has its load event, complete,
# 40 by 40; the two a script puts in are not complete when put in, and
# have theirs; one that is not there has its error event, complete, with
# no size.  The one in the markup is still complete, 40 wide, when asked
# in a task that has changed the document since it was laid out, and a
# second element for the picture the page has is complete when made: it
# was "not yet" until the next layout, which is when a page's components
# made over its markup ask (BBC's photographs stayed under their
# placeholders).
#
# And one a script puts in and measures at once, which lays the page
# out in the script's own process: it is fetched by the browser's all the
# same.  It was fetched in the scripts' name space, where another
# origin's pictures (a site's from its CDN) were refused as a script's
# fetch of them would be and no decoder could be loaded.
#
# A link has its load or error event as well, which loaders wait for (a
# bundler's run time starts a chunk's code at its CSS link's load: a
# Next.js page never started): a style sheet a script puts in, one that
# is not there, and a preload in the markup whose onload makes it the
# style sheet, which then colours the page.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "charon_scriptimg_test: SKIP (no emu)"; exit 77; }

mkdir -p "$ROOT/tmp"
trap 'rm -f "$ROOT/tmp/charon_scriptimg.sh" "$ROOT/tmp/charon_scriptimg.html" "$ROOT/tmp/charon_scriptimg.svg" "$ROOT/tmp/charon_scriptimg_b.svg" "$ROOT/tmp/charon_scriptimg.png" "$ROOT/tmp/charon_scriptimg.css" "$ROOT/tmp/charon_scriptimg2.css"' EXIT
svg='<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><rect width="40" height="40" fill="#900"/></svg>'
echo "$svg" >"$ROOT/tmp/charon_scriptimg.svg"
echo "$svg" >"$ROOT/tmp/charon_scriptimg_b.svg"
echo '#a { color: rgb(1, 2, 3) }' >"$ROOT/tmp/charon_scriptimg.css"
echo '#b { color: rgb(4, 5, 6) }' >"$ROOT/tmp/charon_scriptimg2.css"
python3 - "$ROOT/tmp/charon_scriptimg.png" <<'PY'
import struct, sys, zlib
def chunk(t, d): return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
open(sys.argv[1], 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 40, 40, 8, 2, 0, 0, 0)) +
	chunk(b'IDAT', zlib.compress((b'\0' + b'\x99\0\0' * 40) * 40)) + chunk(b'IEND', b''))
PY
b64=$(printf '%s' "$svg" | base64 | tr -d '\n')
cat >"$ROOT/tmp/charon_scriptimg.html" <<HTML
<!doctype html>
<html><head><title>start</title><style>body { margin: 0 } img { display: block }</style>
<link id=pre rel=preload as=style href=charon_scriptimg.css onload="this.onload = null; this.rel = 'stylesheet'; window.preloaded = 1">
</head><body>
<div id=a></div><div id=b></div><div id=c></div><img id=st src=charon_scriptimg.svg>
<script>
function log(s) { const d = document.createElement('div'); d.textContent = 'L:' + s + ';'; document.body.appendChild(d); }
function said(i, name, type) { i.addEventListener(type, () => log(name + ' ' + type + ' ' + i.complete + ' ' + i.naturalWidth + 'x' + i.naturalHeight)); }
const st = document.getElementById('st');
said(st, 'st', 'load');
// asked after the document has changed, in the task that changed it,
// as a component made over the markup asks when it is made
st.addEventListener('load', () => {
	document.body.appendChild(document.createElement('p'));
	log('st changed ' + st.complete + ' ' + st.naturalWidth);
});
setTimeout(() => {
	const i = document.createElement('img');
	i.id = 'data';
	i.alt = 'a data: image';
	said(i, 'data', 'load');
	i.src = 'data:image/svg+xml;base64,$b64';
	document.getElementById('a').appendChild(i);
	const j = document.createElement('img');
	j.id = 'file';
	j.alt = 'a file';
	said(j, 'file', 'load');
	j.src = 'charon_scriptimg_b.svg';
	document.getElementById('b').appendChild(j);
	const o = document.createElement('img');
	o.id = 'measured';
	said(o, 'measured', 'load');
	o.src = 'charon_scriptimg.png';
	document.getElementById('b').appendChild(o);
	o.getBoundingClientRect();
	// another element for a picture the page has
	const m = document.createElement('img');
	m.id = 'same';
	m.src = 'charon_scriptimg.svg';
	document.getElementById('b').appendChild(m);
	log('same early ' + m.complete + ' ' + m.naturalWidth);
	const k = document.createElement('img');
	k.id = 'bad';
	said(k, 'bad', 'error');
	said(k, 'bad', 'load');
	k.src = 'charon_scriptimg_none.png';
	document.getElementById('c').appendChild(k);
	log('file early ' + j.complete);
	for (const [name, href] of [['css', 'charon_scriptimg2.css'], ['nocss', 'charon_scriptimg_none.css']]) {
		const l = document.createElement('link');
		l.rel = 'stylesheet';
		l.href = href;
		l.onload = () => log(name + ' load');
		l.onerror = () => log(name + ' error');
		document.head.appendChild(l);
	}
	log('pre ' + window.preloaded + ' ' + getComputedStyle(document.getElementById('a')).color);
	document.title = 'ready';
}, 1000);
</script>
</body></html>
HTML
cat >"$ROOT/tmp/charon_scriptimg.sh" <<'SH'
load std
wm/charon -h about:blank &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mkdir -p /n/charonsi
mount -A '#scharon/fs' /n/charonsi
echo scripts on > /n/charonsi/ctl
echo size 600x300 > /n/charonsi/ctl
echo open file:///tmp/charon_scriptimg.html > /n/charonsi/ctl
for i in 1 2 3 4 5 6 7 8 9 10 { if {! grep -s ready /n/charonsi/title} { sleep 1 } }
for d in /n/charonsi/dom/* { if {~ `{cat $d/tag} img} { cat $d/box > /dev/null } }
sleep 5
for d in /n/charonsi/dom/* {
	if {~ `{cat $d/tag} img} { echo R_IMG `{grep '^id ' $d/attrs} '=>' `{cat $d/box} }
}
echo R_LOG `{grep 'L:' /n/charonsi/text}
SH
out=$(SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -g600x300 -r"$ROOT" /dis/sh.dis -c \
	"sh /tmp/charon_scriptimg.sh; echo halt > '#c/sysctl'" 2>&1)

failed=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failed=1; }
for id in data file measured; do
	got=$(echo "$out" | sed -n "s/^R_IMG id $id => //p" | head -1)
	case "$got" in
	"replaced "*" 40 40") pass "a $id image a script put in is fetched and shown ($got)";;
	*) fail "the $id image: '$got'";;
	esac
done
log=$(echo "$out" | sed -n 's/^R_LOG //p')
for want in 'file early false' 'st load true 40x40' 'st changed true 40' 'same early true 40' 'data load true 40x40' 'file load true 40x40' 'measured load true 40x40' 'bad error true 0x0' \
	'css load' 'nocss error' 'pre 1 rgb(1, 2, 3)'; do
	case "$log" in
	*"L:$want;"*) pass "the page's scripts are told: $want";;
	*) fail "the page's scripts were not told '$want'";;
	esac
done
case "$log" in
*'bad load'*) fail "an image that is not there had a load event";;
esac
[ $failed = 0 ] && { echo "ALL PASS"; exit 0; }
echo "$out" | grep '^R_' | tr ';' '\n' >&2
exit 1
