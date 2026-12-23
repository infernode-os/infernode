#!/bin/sh
#
# charon_formbench_test.sh - can an agent fill in a form with Charon?
# Form flows a person meets (tests/host/formbench/site.py: a search, a
# sign-in with a session cookie, three steps with hidden state, selects,
# radio buttons and checkboxes, a prefilled form, two forms on a page,
# two buttons, controls outside their form, disabled ones, a CSRF token,
# odd characters, multipart, a file, a long value, several selections,
# redirects, a refusal put right, a script that fills a field) are each
# worked through the Veltro charon tool by tests/formbench.b, which
# finds controls and links as an agent does, in what the tool reads.
# The site judges: a task is done when it was sent what was asked for.
#
# The gate is tests/host/formbench/baseline: a task done there must be
# done.  A task newly done is said, and the baseline wants it added
# (FORMBENCH_UPDATE=1 writes it).
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/wm/charon.dis dis/tests/formbench.dis dis/veltro/tools/charon.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

D="$ROOT/tests/host/formbench"
NAME="charon_formbench.$$"
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W" || exit 1
epid=; spid=
cleanup() {
	for p in $epid $spid; do kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
	[ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT INT TERM

PORT=$((20000 + $$ % 20000))
python3 -I "$D/site.py" $PORT "$W/site.log" &
spid=$!
python3 -I "$D/site.py" 0 /dev/null long > "$W/long"
cp "$D/tasks" "$W/tasks"
# the file the upload task sends: the person lends it at /n/upload
mkdir -p "$W/n/upload"
printf 'a receipt\n' > "$W/n/upload/receipt.txt"

# FORMBENCH_SCRIPTS=1: with the pages' scripts run (they are off unless
# asked for); what is done then is printed and not gated
SCRIPTS=
[ -n "${FORMBENCH_SCRIPTS:-}" ] && SCRIPTS="echo scripts on > /mnt/charon/ctl"
# the charon tool is not sent to a local address: the site has a name
# of the test's own, which a database given to cs makes the loopback's
echo 'ip=127.0.0.1 sys=testsite' > "$W/ndb"
cat > "$W/run.sh" <<INFERNO
load std
bind -a '#I' /net
ndb/cs -f $T/ndb
bind -b $T/n /n
wm/charon -h about:blank >[2] $T/charon.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
$SCRIPTS
/dis/tests/formbench.dis http://testsite:$PORT $T/tasks $T/long > $T/out >[2=1]
touch $T/done
INFERNO

SDL_VIDEODRIVER=dummy "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/run.sh" </dev/null >"$W/log" 2>&1 &
epid=$!
i=0; while [ ! -e "$W/done" ] && [ $i -lt 300 ]; do sleep 1; i=$((i+1)); done
[ -e "$W/done" ] || echo "the driver did not finish in 300 s"

tasks=$(awk '$1=="task" {print $2}' "$D/tasks")
total=0; done_=0; fails=0; new=
: > "$W/result"
for t in $tasks; do
	total=$((total+1))
	ms=$(awk -v t="$t" '$1=="END" && $2==t {print $4}' "$W/out" 2>/dev/null)
	if grep -q "^DONE $t\$" "$W/site.log" 2>/dev/null; then
		done_=$((done_+1))
		echo "$t done" >> "$W/result"
		if grep -q "^$t done\$" "$D/baseline"; then
			echo "PASS: $t (${ms:-?} ms)"
		else
			echo "NEW:  $t is done and the baseline does not have it (${ms:-?} ms)"
			new="$new $t"
		fi
	else
		echo "$t not" >> "$W/result"
		why=$(awk -v t="$t" '$1=="TASK" {p = ($2==t)} p && $1=="STEP" && $2=="FAIL"' "$W/out" 2>/dev/null | cut -c1-200)
		[ -n "$why" ] || why=$(grep "^BAD $t " "$W/site.log" 2>/dev/null | tail -1 | cut -c1-300)
		if grep -q "^$t done\$" "$D/baseline"; then
			echo "FAIL: $t was done and is not: $why"
			fails=$((fails+1))
		else
			echo "OPEN: $t: $why"
		fi
	fi
done
echo "SCORE: $done_ of $total form tasks done"
awk '$1=="END" && $3=="ok" {s+=$4; n++} END {if(n) printf "TIME: %d tasks worked to the end, %.0f ms each\n", n, s/n}' "$W/out" 2>/dev/null

[ -n "${FORMBENCH_SCRIPTS:-}" ] && exit 0
if [ -n "${FORMBENCH_UPDATE:-}" ]; then
	{ sed -n '/^#/p' "$D/baseline"; cat "$W/result"; } > "$W/baseline.new" && cp "$W/baseline.new" "$D/baseline"
	echo "baseline written"
	exit 0
fi
if [ $fails -eq 0 ] && [ -z "$new" ]; then
	echo "charon_formbench_test: all passed"
	exit 0
fi
[ -n "$new" ] && { echo "charon_formbench_test: add to tests/host/formbench/baseline:$new (FORMBENCH_UPDATE=1)"; fails=$((fails+1)); }
echo "charon_formbench_test: $fails failed"
for f in log charon.err; do [ -s "$W/$f" ] && { echo "--- $f"; tail -15 "$W/$f"; }; done
exit 1
