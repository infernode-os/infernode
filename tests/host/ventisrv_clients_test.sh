#!/bin/sh
#
# tests/host/ventisrv_clients_test.sh
#
# ventisrv(8) goes on serving whatever its clients do.  It has room for 64
# connections; 70 are made one after another by clients that ask for more
# than it lets one have in hand and take no answers, and 70 by clients that
# go in the middle of a message.  Each of the first kept its place for good:
# after 64 the server took nobody.  Then a block is written and read back.
# Under -c1 and -c0.
#
# Skips (exit 77) with no emulator or no python3.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
command -v python3 > /dev/null || { echo "SKIP: no python3"; exit 77; }

rc=0
for c in 1 0; do
	D=$ROOT/tmp/ventisrvclients$c
	rm -rf "$D"; mkdir -p "$D"; : > "$D/data"; : > "$D/index"
	port=$((17210+c))
	"$EMU" -c$c -r"$ROOT" /dis/ventisrv.dis -d /tmp/ventisrvclients$c/data -i /tmp/ventisrvclients$c/index -w "tcp!127.0.0.1!$port" 67108864 8192 > "$D/out" 2>&1 < /dev/null &
	pid=$!
	if out=$(python3 -I - $port 2>&1 <<'PY'
import hashlib, socket, struct, sys, time
port = int(sys.argv[1])

def msg(type, tid, body=b''):
    return struct.pack('>HBB', 2+len(body), type, tid) + body

def get(f):
    n = struct.unpack('>H', f.read(2))[0]
    return f.read(n)

def session(wait=10):
    s = socket.create_connection(('127.0.0.1', port), timeout=wait)
    f = s.makefile('rb')
    s.sendall(b'venti-384-test\n')
    if not f.readline().startswith(b'venti-384'):
        raise Exception('no version')
    v = b'384'
    s.sendall(msg(4, 0, struct.pack('>H', len(v)) + v + b'\0\0' + b'\0\0\0'))
    r = get(f)
    if r[0] != 5:
        raise Exception('no hello: %r' % r)
    return s, f

for i in range(100):
    try:
        session()[0].close(); break
    except OSError:
        time.sleep(.2)

block = b'a block' * 1000
score = hashlib.sha384(block).digest()
s, f = session()
s.sendall(msg(14, 1, b'\x0d\0\0\0' + block))
r = get(f)
if r[0] != 15 or r[2:] != score:
    raise Exception('write: %r' % r[:60])
s.close()
read = msg(12, 1, score + struct.pack('>BBH', 0x0d, 0, len(block)))
for i in range(70):
    s, f = session()
    s.settimeout(3)
    try:
        s.sendall(read * 3000)      # and no answer taken
    except OSError:
        pass
    s.close()
print('70 that asked too much')
for i in range(70):
    s, f = session()
    s.sendall(read[:20])
    s.close()
print('70 cut short')
s, f = session()
s.sendall(read)
if get(f)[2:] != block:
    raise Exception('another block')
print('served')
PY
	); then
		echo "PASS: -c$c: a block served after 140 bad clients"
	else
		echo "FAIL: -c$c: after bad clients:"; echo "$out" | tail -4; tail -3 "$D/out"; rc=1
	fi
	kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null
	[ $rc = 1 ] || rm -rf "$D"
done
exit $rc
