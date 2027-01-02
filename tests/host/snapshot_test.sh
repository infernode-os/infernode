#!/bin/sh
#
# snapshot_test.sh — snapshot(8) records a snapshot only when venti has it.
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
# One to be sealed fails while the ring cannot be used, with nothing stored,
# and daily, which starts before the login that makes it usable, makes it a
# minute later and not ten (this runs beside the rest, in an emulator of
# its own).
#
# Runs on any emulator build, headless included.  Needs python3.
#
set -e
. "$(dirname "$0")/common.sh"
set -u
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
for f in vacput ventisrv ventikeys ventiblocks auth/factotum; do
	[ -f "dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done

D=$(mktemp -d "$ROOT/.snapshot.XXXXXX")
P=
trap '[ -z "$P" ] || kill $P 2>/dev/null; rm -rf "$D"' EXIT
mkdir -p "$D/usr/inferno" "$D/tree"
echo a > "$D/tree/a"
mkdir "$D/busy"; echo kept > "$D/busy/kept"; ln -s /nonexistent/file "$D/busy/gone"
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
ventistore=\$d; ventimax=67108864
fn snap {snapventi=\$1; sh /lib/sh/snapshot now \$2}
if {snap \$w \$d/tree} {echo well ok} {echo well failed}
echo well status \`{cat \$s/status}
ventimax=100
if {snap \$w \$d/tree} {echo full ok} {echo full failed}
echo full status \`{cat \$s/status}
ventimax=67108864
if {snap \$c \$d/tree} {echo cut ok} {echo cut failed}
echo cut status \`{cat \$s/status}
echo vacput printed \`{vacput -a \$c \$d/tree}
if {snap \$w \$d/none} {echo none ok} {echo none failed}
echo none status \`{cat \$s/status}
themefs
if {snap \$w /lib/lucifer/theme} {echo theme ok} {echo theme failed}
echo log \`{wc -l < \$s/log}
if {snap \$w \$d/busy} {echo busy ok} {echo busy failed}
echo busy skipped \`{grep 'listed but not there' \$s/said}
mkdir -p /tmp/vac
mount {vacfs -a \$w \`{grep '^vac:' \$s/said}} /tmp/vac
echo busy kept \`{cat /tmp/vac/busy/kept}
snapventi=\$w
{sh /lib/sh/snapshot daily \$d/tree} &
sleep 3
echo daily had one \`{wc -l < \$s/log}
rm \$s/log
{sh /lib/sh/snapshot daily \$d/tree} &
sleep 3
echo daily made one \`{wc -l < \$s/log}
ls -l \$s
echo halt > '#c/sysctl'
X
mkdir -p "$D/login/usr/inferno/snapshots" "$D/login/tmp"
: > "$D/login/data"; : > "$D/login/index"
echo daily > "$D/login/usr/inferno/snapshots/class"
echo 'tcp!127.0.0.1!5356' > "$D/login/saves"	# a factotum that saves its keys
LP=$(freeport)
cat > "$D/login/run.sh" <<X
load std
d=$T/login; s=/usr/inferno/snapshots
bind \$d/usr /usr
auth/factotum -m /mnt/factotum
bind \$d/saves /mnt/factotum/secstore
ventikeys=\$d/ring; snapventi='tcp!127.0.0.1!$LP'
ventisrv -b -d \$d/data -i \$d/index -w \$snapventi 67108864 8192 >[2] /dev/null
{sh /lib/sh/snapshot daily $T/tree >[2] /dev/null} &
sleep 5
echo before status \`{cat \$s/status}
echo before blocks \`{ventiblocks < \$d/data | wc -l}
ventikeys init > /dev/null >[2] /dev/null; ventikeys class daily 90 365
n=(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20)
while {if {ftest -f \$s/log} {~ no yes} {! ~ \$#n 0}} {n=\${tl \$n}; sleep 4}
sleep 1
echo after status \`{cat \$s/status}
echo after log \`{cat \$s/log}
echo after clear \`{ventiblocks < \$d/data | awk '\$NF == "-"' | wc -l}
echo halt > '#c/sysctl'
X
SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -g64x64 -r"$ROOT" /dis/sh.dis "$T/login/run.sh" </dev/null >"$D/login/log" 2>&1 &
L=$!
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
check "a file listed but not there (a link to nothing, or removed meanwhile) left out, and the rest kept" '^busy ok$' '^busy skipped .*/busy/gone: ' '^busy kept kept$'
check "daily: none where the day has one, one where it has not" '^daily had one 4$' '^daily made one 1$'
check "what it writes is the owner's alone" '^--rw-------.*/log$' '^--rw-------.*/status$' '^--rw-------.*/said$'
wait $L || true
cat "$D/login/log" >> "$D/log"
check "one to be sealed fails while there is no ring, and nothing is stored" '^before status snapshot failed: .*ring' '^before blocks 0$'
check "daily makes it soon after there is one, sealed" '^after status ok .* vac:[0-9a-f]\{96\}$' '^after log .* vac:[0-9a-f]\{96\} daily$' '^after clear 0$'
[ $rc -eq 0 ] || cat "$D/log"
exit $rc
