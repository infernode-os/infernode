#!/bin/sh
#
# snapd_test.sh — snapd(8) records a snapshot only when venti has it.
#
# Venti is reached through a relay that hangs up at the request to put
# what was written on the disk: the snapshot has failed, and is neither
# "ok" in the status file nor in the log (it was both), and vacput(1)
# prints no score for it.  A store nearly full is said in the status
# file, which the snapshot's "ok" replaced.  A tree that cannot be read
# is named there.  A snapshot that is well is as it was.  The theme's
# event file (themefs) is left out: the first snapshot of a machine that
# had been logged in to waited on a read of it for good.
#
# Runs on any emulator build, headless included.  Needs python3.
#
set -e
. "$(dirname "$0")/common.sh"
set -u
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
for f in snapd vacput ventisrv; do
	[ -f "dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done

D=$(mktemp -d "$ROOT/.snapd.XXXXXX")
P=
trap '[ -z "$P" ] || kill $P 2>/dev/null; rm -rf "$D"' EXIT
mkdir -p "$D/usr/inferno" "$D/tree"
echo a > "$D/tree/a"
: > "$D/data"; : > "$D/index"

cat > "$D/relay.py" <<'PY'
import socket, struct, sys, threading
D = sys.argv[1] + '/'
Tsync = 16
def free():
	s = socket.create_server(('127.0.0.1', 0))
	n = s.getsockname()[1]
	s.close()
	return n
w, r = free(), free()
s = socket.create_server(('127.0.0.1', 0))
open(D + 'ports', 'w').write('%d %d %d\n' % (w, r, s.getsockname()[1]))
def back(u, c):
	try:
		while d := u.recv(65536):
			c.sendall(d)
	except OSError:
		pass
def client(c):
	u = socket.create_connection(('127.0.0.1', w))
	threading.Thread(target=back, args=(u, c), daemon=True).start()
	f = c.makefile('rb')
	u.sendall(f.readline())		# the versions
	while len(h := f.read(2)) == 2:
		m = f.read(struct.unpack('>H', h)[0])
		if m[0] == Tsync:
			break
		u.sendall(h + m)
	for x in (c, u):
		x.shutdown(2)
while True:
	threading.Thread(target=client, args=(s.accept()[0],), daemon=True).start()
PY
python3 -I "$D/relay.py" "$D" 2>/dev/null &
P=$!
n=0
while [ ! -s "$D/ports" ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n+1)); done
read W R C < "$D/ports"

T=/${D##*/}
cat > "$D/run.sh" <<X
load std
d=$T
w='tcp!127.0.0.1!$W'; c='tcp!127.0.0.1!$C'
s=/usr/inferno/snapshots
bind \$d/usr /usr
ventisrv -d \$d/data -i \$d/index -r 'tcp!127.0.0.1!$R' -w \$w 67108864 8192 >[2] \$d/srv.err &
sleep 1
ventistore=\$d
if {snapd -1 -a \$w -p \$d/tree} {echo well ok} {echo well failed}
echo well status \`{cat \$s/status}
if {snapd -1 -a \$w -m 100 -p \$d/tree} {echo full ok} {echo full failed}
echo full status \`{cat \$s/status}
if {snapd -1 -a \$c -p \$d/tree} {echo cut ok} {echo cut failed}
echo cut status \`{cat \$s/status}
echo vacput printed \`{vacput -a \$c \$d/tree}
if {snapd -1 -a \$w -p \$d/none} {echo none ok} {echo none failed}
echo none status \`{cat \$s/status}
themefs
if {snapd -1 -a \$w -p /lib/lucifer/theme} {echo theme ok} {echo theme failed}
echo log \`{wc -l < \$s/log}
echo halt > '#c/sysctl'
X
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -g64x64 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/log" 2>&1 || true

rc=0
check()
{
	what=$1; shift
	for e; do
		grep -q -e "$e" "$D/log" || { echo "FAIL: $what (no '$e')"; rc=1; return; }
	done
	echo "PASS: $what"
}
check "a snapshot kept" '^well ok$' '^well status ok .* vac:[0-9a-f]\{96\}; not encrypted$'
check "a store nearly full said in the status" '^full ok$' '^full status ok .* vac:[0-9a-f]\{96\}; warning: store at'
check "one venti did not put on its disk has failed" '^cut failed$' '^cut status snapshot failed: syncing server'
check "and has no score" '^vacput printed *$'
check "a tree not read is named" '^none failed$' '^none status snapshot failed: opening .*/none'
check "the theme's files archived, not its event file, a read of which waits" '^theme ok$'
check "the log has the three kept" '^log 3$'
[ $rc -eq 0 ] || cat "$D/log"
exit $rc
