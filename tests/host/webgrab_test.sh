#!/bin/sh
#
# webgrab_test.sh — webgrab(1) against a server of the test's own.
#
# What a form was posted with goes to that address alone: it went again
# to every picture in the answer, and on to where a redirection led.  An
# https address is refused (it was fetched in clear).  A picture's name
# with a blank or a line break is sent escaped (a line break began a
# header of the page's choosing).  A page is searched whole and kept
# whole: its first 8K was, and a name cut there left its tail in the
# text.  A long stem was an array bounds error.  A relative redirection
# is followed, one that never ends refused (an empty file, success); a
# reply cut short, or a file not written, is a failure; headers of over
# 8K are not the page.  The proxy, and each noproxy domain, are used as
# webgrab(1) says.
#
# Runs on any emulator build, headless included.  Needs python3.
#
set -e
. "$(dirname "$0")/common.sh"
set -u
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
for f in webgrab ndb/cs memfs; do
	[ -f "dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done

D=$(mktemp -d "$ROOT/.webgrab.XXXXXX")
P=
trap '[ -z "$P" ] || kill $P 2>/dev/null; rm -rf "$D"' EXIT

cat > "$D/srv.py" <<'PY'
import json, socket, sys, threading
D = sys.argv[1] + '/'
s = socket.create_server(('127.0.0.1', 0))
H = 'http://127.0.0.1:%d/' % s.getsockname()[1]

def r(body, hdr='', st='200 OK'):
	return ('HTTP/1.0 %s\r\n%sContent-Length: %d\r\n\r\n%s' % (st, hdr, len(body), body)).encode()

def to(where):
	return r('', 'Location: %s\r\n' % where, '302 Found')

R = {
	'form': r('<html><img src="pic.png"></html>'),
	'formredir': to(H + 'x'),
	'blank': r('<html><img src="my pic.png"><img src="a\r\nX-Evil: 1"></html>'),
	'page': r('<html>' + ' ' * 8100 + '<img src="a-long-name-across-the-edge.png"><p>the end</p></html>'),
	'many': r('<html>' + ''.join('<img src="i%d">' % i for i in range(40)) + '</html>'),
	'rel': to('/x'),
	'loop': to(H + 'loop'),
	'cut': b'HTTP/1.0 200 OK\r\nContent-Length: 50000\r\n\r\nshort',
	'cuthdr': b'HTTP/1.0 200 OK\r\nContent-Ty',
	'longhdr': r('body', 'X-A: ' + 'a' * 9000 + '\r\n'),
	'large': r('z' * 100000),
}

def serve(c):
	c.settimeout(20)
	d = b''
	while b'\r\n\r\n' not in d:
		b = c.recv(4096)
		if not b:
			return
		d += b
	head, body = d.split(b'\r\n\r\n', 1)
	n = 0
	for l in head.split(b'\r\n'):
		if l.lower().startswith(b'content-length:'):
			n = int(l.split(b':')[1])
	while len(body) < n:
		body += c.recv(4096)
	with open(D + 'reqs', 'a') as f:
		f.write(json.dumps([head.decode('latin1').split('\r\n')[0], n, body.decode('latin1'), 'X-Evil' in head.decode('latin1').split('\r\n', 1)[1]]) + '\n')
	c.sendall(R.get(head.split()[1].decode('latin1').strip('/'), r('got')))
	c.close()

open(D + 'port', 'w').write(H)
while True:
	threading.Thread(target=serve, args=(s.accept()[0],), daemon=True).start()
PY

python3 -I "$D/srv.py" "$D" 2>/dev/null &
P=$!
n=0
while [ ! -s "$D/port" ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n+1)); done
H=$(cat "$D/port")
A=${H#http://}; A=${A%/}
mkdir "$D/out"

LONG=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
{
	cat <<X
load std
bind -a '#I' /net
ndb/cs
cd /${D##*/}/out
if {webgrab -o form -p 'pw=sécret' ${H}form} {echo R form ok} {echo R form failed}
if {webgrab -o formredir -p 'pw=secret' ${H}formredir} {echo R formredir ok} {echo R formredir failed}
if {webgrab -o https https://${A}/https} {echo R https ok} {echo R https failed}
if {webgrab -o blank ${H}blank} {echo R blank ok} {echo R blank failed}
if {webgrab -o page ${H}page} {echo R page ok} {echo R page failed}
if {webgrab -o $LONG ${H}many} {echo R $LONG ok} {echo R $LONG failed}
if {webgrab -o rel ${H}rel} {echo R rel ok} {echo R rel failed}
if {webgrab -o loop ${H}loop} {echo R loop ok} {echo R loop failed}
if {webgrab -o cut ${H}cut} {echo R cut ok} {echo R cut failed}
if {webgrab -o cuthdr ${H}cuthdr} {echo R cuthdr ok} {echo R cuthdr failed}
if {webgrab -o longhdr ${H}longhdr} {echo R longhdr ok} {echo R longhdr failed}
if {webgrab -o large ${H}large} {echo R large ok} {echo R large failed}
if {webgrab -o /no/such/dir ${H}x} {echo R /no/such/dir ok} {echo R /no/such/dir failed}
if {webgrab -o query '${H}q?a=1'} {echo R query ok} {echo R query failed}
memfs /services
mkdir /services/webget
{echo httpproxy '=' $A; echo noproxy '=' 'example.com;127.0.0.1'} > /services/webget/config
if {webgrab -o noproxy ${H}direct} {echo R noproxy ok} {echo R noproxy failed}
if {webgrab -o proxy 'http://elsewhere.test/a/b?q=1'} {echo R proxy ok} {echo R proxy failed}
echo halt > '#c/sysctl'
X
} > "$D/run.sh"
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -g64x64 -r"$ROOT" /dis/sh.dis "/${D##*/}/run.sh" </dev/null >"$D/log" 2>&1 || true

cat > "$D/check.py" <<'PY'
import json, os, sys
D, LONG = sys.argv[1] + '/', sys.argv[2]
bad = 0
def check(what, ok):
	global bad
	if not ok:
		bad += 1
	print(('PASS: ' if ok else 'FAIL: ') + what)
def out(f):
	try:
		return open(D + 'out/' + f, 'rb').read()
	except OSError:
		return None
st = dict(l.split()[1:3] for l in open(D + 'log', errors='replace') if l.startswith('R '))
q = [json.loads(l) for l in open(D + 'reqs')]
line = [x[0] for x in q]
form = 'pw=sécret'.encode()
check('a form is posted whole, its length in bytes', any(x[0] == 'POST /form HTTP/1.0' and x[2].encode('latin1') == form and x[1] == len(form) for x in q))
check('and not to the pictures in the answer', 'GET /pic.png HTTP/1.0' in line)
check('nor to where a redirection leads', sum(1 for x in q if x[2]) == 2 and st['formredir'] == 'ok')
check('https refused, nothing sent', st['https'] == 'failed' and not any('https' in l for l in line))
check('a blank in a name escaped', 'GET /my%20pic.png HTTP/1.0' in line)
check('a line break in a name no header', 'GET /a%0D%0AX-Evil:%201 HTTP/1.0' in line and not any(x[3] for x in q))
check('a picture named across the first 8K', 'GET /a-long-name-across-the-edge.png HTTP/1.0' in line and b'<img src=page_1.png><p>the end</p></html>\n<!-- Fetched' in (out('page.html') or b''))
check('a long stem', st.get(LONG) == 'ok' and out(LONG + '_40') == b'got')
check('a relative redirection followed', st['rel'] == 'ok' and out('rel') == b'got')
check('one that never ends refused', st['loop'] == 'failed' and out('loop') is None)
check('a reply cut short a failure', st['cut'] == 'failed' and st['cuthdr'] == 'failed')
check('headers of over 8K not the page', out('longhdr') == b'body')
check('a large file whole, and its size told', out('large') == b'z' * 100000 and 'created large, 100000 bytes' in open(D + 'log', errors='replace').read())
check('a file that cannot be made a failure', st['/no/such/dir'] == 'failed')
check('a query sent', 'GET /q?a=1 HTTP/1.0' in line)
check('a noproxy domain not the first', 'GET /direct HTTP/1.0' in line)
check('a proxy asked for the whole address', 'GET http://elsewhere.test:80/a/b?q=1 HTTP/1.0' in line)
if bad:
	print(''.join(l for l in open(D + 'log', errors='replace') if not l.startswith('created a'))[-3000:])
sys.exit(bad != 0)
PY
python3 -I "$D/check.py" "$D" "$LONG"
