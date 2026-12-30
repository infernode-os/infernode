#!/bin/sh
#
# tests/host/distwatch_test.sh
#
# Releases installed as they are published (lib/sh/distwatch, dist(8),
# docs/UPDATES.md): an emulator is the signers, the store and the server
# (tests/dist/publish.sh), each with keys made for the test, and others are
# machines that run on through every step (tests/dist/watch.sh).
#  E  one key: a release published is what a running machine's next program
#     loads, and the one after it; a second emulator of the same machine
#     runs from the same copy, leaves the updates to the first, and takes
#     them over when that is killed; a release without a piece of the core
#     not installed, the next one is; the server gone and another in its
#     place with a release signed meanwhile: installed, nobody told
#  A  a server that lies, the machine left as it was each time: an older
#     log, truly signed; another key's log; a line changed; a release no
#     signature covers, one with a line after it that awk's own fields
#     would show as a checkpoint; no log; a log with no end; a store without
#     the release, or that refuses one of its directories; a tree that is
#     not the list signed with it, or has none; then the true log
#     and a new release: installed
#  T  two keys, the two-person rule: both signed, installed; one alone, not,
#     until the other has; one alone going back, not
#  U  the application upgraded under its copies (a build date given to the
#     emulator's version): a release signed since it was built runs; an
#     application newer than the copies runs its own tree, takes no release
#     signed before it, and the next one signed; so does one started beside
#     an emulator that runs the copies
#  C  the server knows whose machine it is: with a certificate each report
#     (installed, failed and why, waiting) arrives under its name; with none,
#     or another signer's, nothing is had from the server
#  L  the lock: a program of the host's that has the port, silent or saying
#     anything, does not stop updates, and two emulators still agree; nor do
#     1500 that call the holder and show no key; every port taken: said
#  K  the keys changed (dist keys): by as many of the machine's as a release
#     needs, a recovery key among them, a lost key's log absent; not by one,
#     two that differ, a key no longer trusted, a number skipped or used, a
#     public half that is another, a set with no release key or a name for
#     another key; a machine two sets behind walks both; a set cut short
#  N  asked for with no key, or from nowhere: said, and nothing dialled
#  B  two emulators begin together: the second waits while the first is
#     starting, and runs what it does (it ran the tree shipped); the first
#     killed as it starts, the second starts in its place; the lock's key
#     unreadable once is kept, a file that is no key replaced
#  W  what a release costs: one that changes a file is had with some hundreds of
#     reads of the store, not one for each block of it again and again (it was
#     53000: over an hour from a store 80 ms away)
#  H  a security release under a camera: a machine streams video to a client
#     that checks every frame, its styx(2) with a flaw that ends the server
#     of whoever's connection is attacked; the release that mends it is signed
#     by one key, and nothing changes; by the other too, and the module is
#     replaced in the servers that run (relink(1)), nobody doing anything: the
#     same attack on one that was waiting since before breaks nothing, the
#     stream has not stopped, and the audit log has what was replaced.
#     G is H interpreted (-c0)
# The parts run a few at once, each on ports and a directory of its own.
# An emulator checks two whole trees as it starts, which took more than 40
# seconds on a loaded CI machine: what waits for a start gives it 120.
#
# E, A, T, U, C, L, K, N, B, P, W, H or G runs that alone.  Skips (exit 77) with no emulator.
#
. "$(dirname "$0")/common.sh"
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }

S=$ROOT/tmp/distwatch
parts=$(sed -n 's/^\([a-z]*\)$/\1/p' "$ROOT/lib/dist/parts")
pids=
bad=0
pass() { echo "PASS: $P: $1"; }
fail() { echo "FAIL: $P: $1"; for f in "$D"/*.out; do echo "  $f"; tail -n 8 "$f" | cut -c1-240; done; bad=1; }
until_() {	# seconds command...
	n=$(($1*5)); shift
	while ! "$@" >/dev/null 2>&1; do n=$((n-1)); [ $n -gt 0 ] || return 1; sleep .2; done
}
said() { grep -qE -- "$2" "$D/$1.out"; }
count() { grep -cE -- "$2" "$D/$1.out"; }
start() {	# name script args: an emulator of the test's, its pid in $pid
	name=$1; shift
	"$EMU" ${mode:--c1} -r"$ROOT" /dis/sh.dis "$@" > "$D/$name.out" 2>&1 < /dev/null &
	pid=$!; pids="$pids $pid"
}
gone() { kill -9 "$1"; wait "$1" 2>/dev/null; }
releases() { for r in "$@"; do ln -s "$S/rel$r" "$D/rel$r"; done; }
server() {	# signers, other keys
	rm -f "$D/req"; mkfifo "$D/req"
	start server /tests/dist/publish.sh "$I" $port "$1" "$2"; srv=$pid
	exec 7<>"$D/req"
	until_ 30 said server '^ready$' || fail "the server did not start"
}
tell() { told=$(count server "^did $*\$"); echo "$*" >&7; until_ 40 more "$told" "$*" || fail "the server: $*"; }
more() { [ "$(count server "^did $2\$")" -gt "$1" ]; }
machine() {	# directory, keys
	mkdir -p "$D/$1/keys"; touch "$D/$1/on"
	for k in $2; do cp "$D/$k.pub" "$D/$1/keys/$k"; done
	echo "tcp!127.0.0.1!$port tcp!127.0.0.1!$((port+1))" > "$D/$1/from"
}
runs() { said "$1" "^runs release$2\$"; }
installed() { if until_ 120 runs "$1" "$2"; then pass "$3"; else fail "$3"; fi; }
# refused: what the watcher says of it, once more than before; and what runs is what ran
refuses() {	# machine pattern what command...
	m=$1; pat=$2; what=$3; shift 3
	x=$(count "$m" "$pat"); y=$(count "$m" '^runs ')
	tell "$@"
	if until_ 90 again "$m" "$pat" "$x" && [ "$(count "$m" '^runs ')" = "$y" ]; then pass "$what"; else fail "$what"; fi
}
newreport() { [ "$(wc -l < "$D/reports")" -gt "$1" ]; }
again() { [ "$(count "$1" "$2")" -gt "$3" ]; }

# A connection to the server with the keepalive's timer, 2, set (while something
# is on its way the timer shown is another): one lost without a word is found
alive() {
	awk -v h=":$(printf '%04X' $port)" '$3 ~ h"$" && $4 == "01" && $6 ~ /^02:/ {n = 1} END {exit !n}' $(ls /proc/net/tcp /proc/net/tcp6 2>/dev/null)
}

E() {
	releases 1 2 3 4
	server a
	machine st a
	start one /tests/dist/watch.sh "#U*$D/st" 2; one=$pid
	until_ 40 said one 'a: nothing signed yet' && pass "nothing published yet, said" || fail "nothing published yet, said"
	tell publish 1
	installed one 1 "a release published runs, nobody doing anything"
	start two /tests/dist/watch.sh "#U*$D/st" 2; two=$pid
	until_ 20 said two '^up: _dist busy mark release1$' && pass "a second emulator runs from the copy the first runs" || fail "a second emulator runs from the copy the first runs"
	tell publish 2
	installed one 2 "the next one"
	installed two 2 "in the second emulator too"
	said two '^distwatch|^dist:' && fail "and it changed nothing itself" || pass "and it changed nothing itself"
	[ -z "$(find "$D/st" -name '*.new')" ] && pass "no file left over" || fail "no file left over"
	said one "^signed by a .* 20" && pass "status says when the news was signed" || fail "status says when the news was signed"
	until_ 10 reported 'ok 2 running 2' && pass "the server is told what runs" || fail "the server is told what runs"
	if [ -r /proc/net/tcp ]; then
		until_ 20 alive && pass "the connection is kept alive" || fail "the connection is kept alive"
	fi
	# a server that announces without end is given a look at a time, with a rest between
	x=$(wc -l < "$D/reports")
	tell flood 3000
	sleep 3
	x=$(($(wc -l < "$D/reports")-x))
	[ $x -ge 1 ] && [ $x -le 9 ] && pass "3000 announcements in some ten seconds: a few looks" || fail "3000 announcements in some ten seconds: $x looks"
	gone $one
	refuses two 'release 3 has no dis/lib/crypt/suite' "the first killed, the second takes over; a release without a piece of the core refused" publish 3
	until_ 10 reported 'failed 3 running 2 .*release 3 has no dis/lib/crypt/suite' && pass "the server is told, and why" || fail "the server is told, and why"
	tell archive 4; tell sign a 4
	gone $srv
	cp "$D/state/releases/a" "$D/a.log"
	server ''
	installed two 4 "the server gone and back, a release signed meanwhile"
}

A() {
	releases 1 2 4 5 6 7
	server a,z
	machine st a
	start one /tests/dist/watch.sh "#U*$D/st" 2
	tell publish 1
	installed one 1 "a machine with release 1"
	cp "$D/state/releases/a" "$D/old"
	tell publish 2
	installed one 2 "and 2"
	cp "$D/state/releases/a" "$D/true"
	sed 's/ 2 vac:/ 1 vac:/' "$D/true" > "$D/changed"	# the release named: its hash is before it
	cmp -s "$D/true" "$D/changed" && fail "the line was not changed"
	refuses one 'does not reach anchor' "an older log, truly signed" swap a "$I/old"
	refuses one 'signature|anchor' "another key's log" swap a "$I/state/releases/z"
	refuses one 'broken at seq' "a line changed" swap a "$I/changed"
	refuses one 'a: no whole log' "no log" swap a -
	if command -v python3 > /dev/null; then
		tell archive 4
		python3 -I "$ROOT/tests/host/distwatch/forge.py" "$D/true" "release 4 $(cat "$D/state/score4")" > "$D/forged"
		x=$(wc -l < "$D/reports"); y=$(count one '^runs ')
		tell swap a "$I/forged"
		until_ 60 newreport "$x" && [ "$(count one '^runs ')" = "$y" ] && ! said one 'release 4' && pass "a release added after the last signature, and a line like a checkpoint" || fail "a release added after the last signature, and a line like a checkpoint"
	fi
	tell tell a 1
	tell wake
	sleep 3
	[ "$(count one '^runs release')" = 2 ] && pass "a release no signature covers" || fail "a release no signature covers"
	refuses one 'release 5: its tree is not the list signed with it' "a tree that is not the list signed with it" publish 5
	refuses one 'release 6: its tree is not the list signed with it' "or with no list" publish 6
	refuses one 'release 7: its files are not those of the list' "or whose file is not what the list says" publish 7
	cmp -s "$D/st/a/dis/ls.dis" "$ROOT/dis/ls.dis" && [ ! -e "$D/st/a/dis/ls.dis.new" ] && pass "the file as it was" || fail "the file as it was"
	# a store without it: dialled again a little later, each time
	echo "vac:$(printf '%096d' 7)" > "$D/state/score9"
	tell sign a 9
	refuses one 'no such score' "a release the store does not have" wake
	until_ 10 reported 'retry 9 running 2 ' && ! reported 'failed 9 ' && pass "told as one that is tried again, not as failed" || fail "told as one that is tried again, not as failed"
	until_ 20 again one 'release 9' 1 && pass "asked for again" || fail "asked for again"
	# a store that refuses the block of a directory: a release without its
	# files is not the one signed (they were taken for files it has not)
	if command -v python3 > /dev/null; then
		tell archive 4
		cp "$D/state/data" "$D/data.true"
		python3 -I - "$D/state/data" <<'PY' || fail "the directory's block was not found"
import sys
f = open(sys.argv[1], 'r+b')
i = f.read().find(b'\0\x08only4.in')	# its name in its directory
f.seek(i+2); f.write(b'X')
sys.exit(i < 0)
PY
		tell sign a 4
		refuses one 'release 4: its tree cannot be read' "a store that refuses a directory of the release" wake
		until_ 10 reported 'retry 4 running 2 .*cannot be read' && until_ 60 again one 'release 4: its tree cannot' 1 && pass "which is asked for again too" || fail "which is asked for again too"
		python3 -I - "$D/state/data" "$D/data.true" <<'PY'
import sys
t = open(sys.argv[2], 'rb').read()
open(sys.argv[1], 'r+b').write(t)
PY
	fi
	tell publish 4
	installed one 4 "then the true log and a new release"
	# last: nothing takes its place in the server
	cp "$D/a.pub" "$D/e.pub"
	machine st2 e
	tell rude e
	start two /tests/dist/watch.sh "#U*$D/st2" 2
	until_ 40 said two 'rude' && ! grep -q "$(printf '\033')" "$D/two.out" && pass "an error with an escape in it, shown without" || fail "an error with an escape in it, shown without"
	cp "$D/a.pub" "$D/f.pub"
	machine st3 f
	tell endless f
	start three /tests/dist/watch.sh "#U*$D/st3" 2
	until_ 40 said three 'f: no whole log' && said three 'filesystem full' && ! said three '^runs release' && pass "a log with no end" || fail "a log with no end"
}

T() {
	releases 1 2
	server a,b
	machine st 'a b'
	start one /tests/dist/watch.sh "#U*$D/st" 2
	tell publish 1
	installed one 1 "both signed"
	tell archive 2
	tell sign a 2
	refuses one 'has not signed for the release another key has' "one alone" wake
	tell sign b 2
	tell wake
	installed one 2 "until the other has"
	tell sign b 1
	refuses one 'has not signed for the release another key has' "one alone going back" wake
	tell current
	sleep 2
	[ "$(count one '^runs release')" = 2 ] && pass "a dated line changes nothing" || fail "a dated line changes nothing"
}

reported() { grep -qE -- "$1" "$D/reports"; }
version() { printf 'InferNode 0.12.0 build %s-abc (based on Inferno)' "$2" > "$D/$1"; }	# file date

U() {
	releases 1 2
	version old 20200101; version new "$(date -u -d tomorrow +%Y%m%d 2>/dev/null || date -u -v+1d +%Y%m%d)"
	server a
	machine st a
	start one /tests/dist/watch.sh "#U*$D/st" 2 "$I/old"; one=$pid
	tell publish 1
	installed one 1 "a release signed since the application was built"
	start two /tests/dist/watch.sh "#U*$D/st" 2 "$I/new"
	until_ 30 said two '^up: _dist busy mark ?$' && pass "a newer application beside it runs its own tree" || fail "a newer application beside it runs its own tree"
	gone $one
	gone $pid
	start three /tests/dist/watch.sh "#U*$D/st" 2 "$I/new"
	until_ 40 said three 'release 1 is older than this application: not used' && until_ 20 said three '^running a shipped$' && pass "the application upgraded: its own tree runs" || fail "the application upgraded: its own tree runs"
	until_ 40 said three 'release 1 was signed before this application was built' && sleep 2 && ! said three '^runs release' && pass "nothing signed before it is installed" || fail "nothing signed before it is installed"
	until_ 10 reported 'ok 1 running shipped' && pass "which is no failure" || fail "which is no failure"
	gone $pid
	# the same machine on the day after: a release signed since
	version new "$(date -u +%Y%m%d)"
	start four /tests/dist/watch.sh "#U*$D/st" 2 "$I/new"
	tell publish 2
	installed four 2 "and the next one signed is"
}

C() {
	releases 1 3
	mkdir -p "$D/keys"
	with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; k=$I/keys; user=\`{cat /dev/user}
		auth/createsignerkey -f \$k/signer dist-signer
		auth/mkauthinfo -k 'key='^\$k^/signer \$user \$k/server
		auth/mkauthinfo -k 'key='^\$k^/signer alice \$k/alice
		auth/createsignerkey -f \$k/osigner other-signer
		auth/mkauthinfo -k 'key='^\$k^/osigner mallory \$k/mallory; echo halt > /dev/sysctl" < /dev/null > "$D/keys.out" 2>&1
	[ -s "$D/keys/alice" ] && [ -s "$D/keys/mallory" ] || { fail "could not make the keys"; return; }
	server a
	machine st a; cp "$D/keys/alice" "$D/st/cert"
	machine s2 a
	machine s3 a; cp "$D/keys/mallory" "$D/s3/cert"
	start one /tests/dist/watch.sh "#U*$D/st" 2
	start two /tests/dist/watch.sh "#U*$D/s2" 2
	start three /tests/dist/watch.sh "#U*$D/s3" 2
	tell publish 1
	installed one 1 "a machine with a certificate"
	until_ 10 reported '^alice ok 1 running 1$' && pass "installed, reported under its name" || fail "installed, reported under its name"
	tell publish 3
	until_ 40 reported '^alice failed 3 running 1 .*has no dis/lib/crypt/suite' && pass "a failure too, and why" || fail "a failure too, and why"
	sleep 3
	said two '^runs release' && fail "none: nothing had" || pass "none: nothing had"
	said three '^runs release' && fail "another signer's: nothing had" || pass "another signer's: nothing had"
	[ "$(count two 'mount failed')" = 1 ] && [ "$(count three 'authentication failed')" = 1 ] && pass "each said once" || fail "each said once"
	# the store too: known by its score alone, the release was anybody's
	with_timeout 30 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; bind -a '#I' /net; s=\`{cat $I/state/score1}; a=tcp!127.0.0.1!$((port+1))
		fn try {if {dial \$2 \$3 \$a {mount {vacfs -a '#d/1' \$s} /mnt} >[2] /dev/null && ftest -f /mnt/dis/sh.dis} {echo \$1 had; unmount /mnt} {echo \$1 refused}}
		try alice -k $I/keys/alice; try mallory -k $I/keys/mallory; echo halt > /dev/sysctl" < /dev/null > "$D/store.out" 2>&1
	grep -q '^alice had' "$D/store.out" && grep -q '^mallory refused' "$D/store.out" && pass "the store: a certified machine is served, another signer's is not" || fail "the store: a certified machine is served, another signer's is not"
	with_timeout 30 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; bind -a '#I' /net; mount {vacfs -a tcp!127.0.0.1!$((port+1)) \`{cat $I/state/score1}} /mnt; ftest -f /mnt/dis/sh.dis && echo had; echo ended; echo halt > /dev/sysctl" < /dev/null > "$D/bare.out" 2>&1
	said bare '^had' && fail "nor one with no certificate" || pass "nor one with no certificate"
	[ -s "$D/reports" ] && ! grep -qv '^alice ' "$D/reports" && ! said one hungup && pass "no other report" || fail "no other report"
}

L() {
	command -v python3 > /dev/null || { echo "SKIP: $P: no python3"; return; }
	releases 1 2
	server a
	machine st a
	# the first port it would take, had from a run
	with_timeout 30 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "sh /lib/sh/dist '#U*$D/st' lock; echo halt > /dev/sysctl" < /dev/null > "$D/lock.out" 2>&1
	python3 -I "$ROOT/tests/host/distwatch/ports.py" take "$(cat "$D/st/port")" & pids="$pids $!"
	sleep 1
	start one /tests/dist/watch.sh "#U*$D/st" 2; one=$pid
	until_ 120 said one '^up: _dist  mark' && pass "the port taken by another program: the next" || fail "the port taken by another program: the next"
	start two /tests/dist/watch.sh "#U*$D/st" 2; two=$pid
	until_ 120 said two '^up: _dist busy' && pass "a second emulator finds the first there" || fail "a second emulator finds the first there"
	tell publish 1
	installed one 1 "releases go on being installed"
	said two '^distwatch' && fail "by one of them" || pass "by one of them"
	# a program that calls the holder, and says nothing or anything, many times
	python3 -I "$ROOT/tests/host/distwatch/ports.py" flood "$(cat "$D/st/port")" 1500 > "$D/flood" 2>&1 & flood=$!; pids="$pids $flood"
	until_ 30 grep -q open "$D/flood" || fail "no flood"
	if [ -r /proc/$one/status ]; then
		sleep 3
		n=$(awk '$1 == "Threads:" {print $2}' /proc/$one/status)
		[ "$n" -lt 400 ] && pass "1500 callers that show no key: few held" || fail "1500 callers that show no key: $n threads"
	fi
	tell publish 2
	installed one 2 "and a release installed meanwhile"
	wait $flood
	# the holder gone: the other has it, and what it is known by was not told
	grep -q "$(sed -n 4p "$D/st/lock" | cut -c1-40)" "$D/flood" && fail "the lock's holder gives its secret away" || pass "the lock's holder does not give its secret away"
	gone $one
	until_ 40 said two '^signed by a' && pass "the first killed, the second takes over" || fail "the first killed, the second takes over"
	gone $two
	# every port taken: said, once each has been asked, ten seconds at a time, to boot and to watch
	python3 -I "$ROOT/tests/host/distwatch/ports.py" all "$D/st/lock" & pids="$pids $!"
	sleep 1
	start three /tests/dist/watch.sh "#U*$D/st" 2
	until_ 200 said three 'no loopback port to be had.* not watched' && pass "every port taken by other programs: said" || fail "every port taken by other programs: said"
}

hash() { if command -v sha384sum > /dev/null; then sha384sum "$1"; else shasum -a 384 "$1"; fi | cut -d' ' -f1; }
entry() { for k in "$@"; do printf ' %s=%s' "$k" "$(hash "$D/$k.pub")"; done; }
# a look begun after all that was done so far, by the one machine there: the
# first report after a wake may be of one that was under way, the second is not
looked() { for i in 1 2; do x=$(wc -l < "$D/reports"); tell wake; until_ 60 newreport "$x" || return 1; done; }
same() {	# set what: the machine st is at it still
	looked || fail "$2: no look"
	n=1; for f in "$D"/st/keys.*/set; do [ -s "$f" ] && n=$(basename "$(dirname "$f")" | sed 's/keys\.//'); done
	[ "$n" = "$1" ] && [ "$(count one '^runs ')" = "$was" ] && pass "$2" || fail "$2"
}

K() {
	releases 1 2 4
	server a,b recovery,c,d
	machine st 'a b recovery'
	start one /tests/dist/watch.sh "#U*$D/st" 2; one=$pid
	tell publish 1
	installed one 1 "two keys and a recovery key: a release needs no signature of its"
	was=$(count one '^runs ')
	two="2$(entry a c recovery)"
	tell change recovery $two
	same 1 "the recovery key alone changes nothing"
	tell change b 2 $(entry b d recovery)
	same 1 "nor two that differ"
	if command -v python3 > /dev/null; then
		for k in a b recovery; do
			cp "$D/state/releases/$k" "$D/$k.true"
			python3 -I "$ROOT/tests/host/distwatch/forge.py" "$D/$k.true" "keys $two" > "$D/$k.forged"
		done
		for k in a b recovery; do tell swap $k "$I/$k.forged"; done
		same 1 "a change of keys added after the last signature of each"
		for k in a b recovery; do tell swap $k "$I/$k.true"; done
		same 1 "the true logs again"
	fi
	tell sign c 1
	tell swap b -
	tell change a $two
	tell wake
	until_ 60 said one '^distwatch: keys: set 2 now, a c recovery$' && pass "b lost, its log too: a and recovery put c in its place" || fail "b lost, its log too: a and recovery put c in its place"
	tell signers a c
	tell publish 2
	installed one 2 "a release signed by the new two"
	was=$(count one '^runs ')
	tell change b 3 $(entry a b recovery)
	tell change recovery 3 $(entry a b recovery)
	same 2 "a key no longer trusted counts for nothing"
	tell change a 4 $(entry c d recovery); tell change c 4 $(entry c d recovery)
	same 2 "a number skipped"
	tell change a 2 $(entry a d recovery); tell change c 2 $(entry a d recovery)
	same 2 "a number used"
	tell change a $two	# its last word on set 2 is what a machine behind goes by
	tell change a 3 $(entry recovery); tell change c 3 $(entry recovery)
	same 2 "a set with no key for releases"
	said one 'set 3 is refused' && pass "said" || fail "said"
	tell change a 3 a=$(hash "$D/d.pub") $(entry c recovery); tell change c 3 a=$(hash "$D/d.pub") $(entry c recovery)
	same 2 "a name for another key"
	three="3$(entry d c recovery)"
	tell half "$(hash "$D/d.pub")" "$I/b.pub"
	tell change c $three; tell change recovery $three
	same 2 "a public half that is another's"
	said one 'set 3 is refused: d is not to be had' && pass "said" || fail "said"
	tell half "$(hash "$D/d.pub")" "$I/d.pub"
	tell sign d 2
	tell wake
	until_ 60 said one 'keys: set 3 now, d c recovery' && pass "the true one: a retired" || fail "the true one: a retired"
	machine st2 'a b recovery'
	start two /tests/dist/watch.sh "#U*$D/st2" 2
	until_ 60 said two 'keys: set 3 now' && said two 'keys: set 2 now' && pass "a machine two sets behind walks both" || fail "a machine two sets behind walks both"
	installed two 2 "and has the release"
	gone $one
	: > "$D/st/keys.3/d"
	start three /tests/dist/watch.sh "#U*$D/st" 2
	until_ 60 said three 'keys: set 3 now, d c recovery' && ! said three 'set 2 now' && pass "a set cut short: the one before, and the change again" || fail "a set cut short: the one before, and the change again"
	tell signers c d
	tell publish 4
	installed three 4 "a release signed by the third set"
	installed two 4 "in both"
}

N() {
	mkdir -p "$D/st"; touch "$D/st/on"
	echo "tcp!127.0.0.1!$port tcp!127.0.0.1!$((port+1))" > "$D/st/from"
	start one /tests/dist/watch.sh "#U*$D/st" 1
	until_ 120 said one 'st/keys: no key' && pass "no key" || fail "no key"
	mkdir -p "$D/s2/keys"; touch "$D/s2/on" "$D/s2/keys/a"; echo "tcp!127.0.0.1!$port" > "$D/s2/from"
	start two /tests/dist/watch.sh "#U*$D/s2" 1
	until_ 120 said two 's2/from: not two addresses' && pass "no store" || fail "no store"
	mkdir -p "$D/s4/keys"; touch "$D/s4/on"
	printf 'mldsa87\na\nAAAA\n' > "$D/s4/keys/a"; printf 'mldsa87\nb\nAAAA\n' > "$D/s4/keys/b"
	echo "tcp!127.0.0.1!$port tcp!127.0.0.1!$((port+1))" > "$D/s4/from"
	start four /tests/dist/watch.sh "#U*$D/s4" 1
	until_ 120 said four 's4/keys: a key has two names' && pass "one key under two names" || fail "one key under two names"
	mkdir -p "$D/s3"; touch "$D/s3/on"
	start three /tests/dist/watch.sh "#U*$D/s3" 1
	until_ 120 said three '^runs ' ; sleep 2
	said three distwatch && fail "from nowhere: no watcher" || pass "from nowhere: no watcher"
}

dist() { with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; $1 sh /lib/sh/dist '#U*$D/st' lock; echo 'lock <'\$status'>'; echo halt > /dev/sysctl" < /dev/null >> "$D/key.out" 2>&1; }
B() {
	mkdir -p "$D/st"; touch "$D/st/on"
	start zero /tests/dist/watch.sh "#U*$D/st"; zero=$pid
	until_ 60 said zero '^running a shipped$' || fail "no copy made"
	gone $zero
	# one that has the lock and has not finished starting
	start first -c "sh /lib/sh/dist '#U*$D/st' lock; echo locked; sleep 1000"; first=$pid
	until_ 40 said first '^locked$' || fail "the lock not had"
	[ -f "$D/st/starting" ] && pass "who has the lock says that it is starting" || fail "who has the lock says that it is starting"
	with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "sh /lib/sh/dist '#U*$D/st' start; echo halt > /dev/sysctl" < /dev/null >> "$D/key.out" 2>&1
	[ -f "$D/st/starting" ] && pass "one without the lock leaves its mark" || fail "one without the lock leaves its mark"
	echo none > "$D/st/run"
	start second /tests/dist/watch.sh "#U*$D/st"; second=$pid
	sleep 6
	said second '^up: ' && fail "a second emulator waits for it" || pass "a second emulator waits for it"
	echo a > "$D/st/run"; rm -f "$D/st/starting"
	until_ 40 said second '^up: _dist busy' && until_ 10 said second '^running a shipped$' && pass "and runs what it runs" || fail "and runs what it runs"
	gone $second
	echo none > "$D/st/run"; touch "$D/st/starting"
	start third /tests/dist/watch.sh "#U*$D/st"; third=$pid
	sleep 4
	gone $first
	until_ 60 said third '^up: _dist  mark' && until_ 10 said third '^running a shipped$' && pass "the first killed as it starts: the second starts" || fail "the first killed as it starts: the second starts"
	[ -f "$D/st/starting" ] && fail "started, and says so" || pass "started, and says so"
	gone $third
	# the key bad when it is first read, and good a second later: what waits
	# that second is made to run the file 1, which puts the key back
	cp "$D/st/lock" "$D/st/good"; echo rubbish > "$D/st/lock"; echo 'cp good lock' > "$D/st/1"
	dist 'bind /dis/sh.dis /dis/sleep.dis;'
	cmp -s "$D/st/good" "$D/st/lock" && [ "$(grep -c '^lock <>$' "$D/key.out")" = 1 ] && pass "a key unreadable once is kept, and the lock had" || fail "a key unreadable once is kept, and the lock had"
	echo rubbish > "$D/st/lock"
	dist; dist
	[ "$(wc -c < "$D/st/lock")" -gt 100 ] && [ "$(grep -c '^lock <>$' "$D/key.out")" = 2 ] && pass "a file that is no key: another made" || fail "a file that is no key: another made"
}

# paused: what is published is held back, the machine goes on, and it is had once
# they are resumed and the watcher told to look, as wm/settings does
P() {
	releases 1 2
	server a
	machine st a
	cat > "$D/look.sh" <<'M'
load std
d=$1	# a {} in the background has arguments of its own
{while {} {
	if {ftest -e $d/looknow} {rm $d/looknow; sh /lib/sh/dist $d status; echo junk; {pctl forkns; mount -A '#sdistwatch/fs' /mnt; echo junk > /mnt/ctl}; sh /lib/sh/dist $d resume}
	if {ftest -e $d/pausenow} {rm $d/pausenow; sh /lib/sh/dist $d pause; echo paused, status '<'^$"status^'>'}
	sleep 1
}} &
run /tests/dist/watch.sh $1 2
M
	start one "$I/look.sh" "#U*$D/st"
	tell publish 1
	installed one 1 "a release, not paused"
	touch "$D/st/pausenow"; until_ 10 said one "^paused, status <>" && [ -e "$D/st/paused" ] && pass "paused, by dist" || fail "paused, by dist"
	tell publish 2
	until_ 20 said one 'release 2 is held back: updates are paused' && pass "paused: the next is held back, saying so" || fail "paused: the next is held back, saying so"
	until_ 10 reported 'paused 2 running 1 ' && pass "and the server told" || fail "and the server told"
	sleep 3
	said one '^runs release2' && fail "what ran goes on" || pass "what ran goes on"
	touch "$D/st/looknow"
	until_ 20 said one '^said .*held back' && said one '^watcher connected$' && pass "status has the watcher's word: connected, and what it last said" || fail "status has the watcher's word: connected, and what it last said"
	installed one 2 "resumed and told to look: had, nothing being published"
	said one 'look is all there is' && pass "nothing else taken" || fail "nothing else taken"
}

W() {
	command -v python3 > /dev/null || { echo "SKIP: $P: no python3"; return; }
	releases 1 2
	server a
	python3 -I "$ROOT/tests/host/venti/count.py" $((port+4)) $((port+1)) > "$D/count.out" 2>&1 & pids="$pids $!"
	machine st a
	echo "tcp!127.0.0.1!$port tcp!127.0.0.1!$((port+4))" > "$D/st/from"
	start one /tests/dist/watch.sh "#U*$D/st" 2
	for r in 1 2; do
		tell publish $r
		installed one $r "release $r"
	done
	until_ 60 sh -c "[ \"\$(grep -c '^read ' '$D/count.out')\" = 2 ]"
	awk '$1 == "read" {n++; if($2 < 20 || $2 > 1000) bad = 1} END {exit bad || n != 2}' "$D/count.out" && pass "each with a few hundred reads" || fail "reads of the store: $(tr '\n' ' ' < "$D/count.out")"
}

H() {
	command -v python3 > /dev/null || { echo "SKIP: $P: no python3"; return; }
	LIMBO=$(ls "$ROOT"/*/*/bin/limbo 2>/dev/null | head -1)
	[ -x "$LIMBO" ] || { echo "SKIP: $P: no native limbo"; return; }
	m=${mode:--c1}
	sed 's/if(count < 0 || count > len f-O)/if(count > len f-O)/' "$ROOT/appl/lib/styx.b" > "$D/styx.b"
	cmp -s "$D/styx.b" "$ROOT/appl/lib/styx.b" && fail "styx.b has no such check to take out"
	mkdir "$D/rel1"
	for d in $parts; do [ $d = dis ] || ln -s "$S/rel1/$d" "$D/rel1/$d"; done
	cp -r "$S/rel1/dis" "$D/rel1/dis"
	(cd "$D" && "$LIMBO" -I"$ROOT/module" -o rel1/dis/lib/styx.dis styx.b) || fail "the flawed styx does not compile"
	h=$(python3 -I -c 'import hashlib,sys; print(hashlib.sha384(open(sys.argv[1],"rb").read()).hexdigest())' "$D/rel1/dis/lib/styx.dis")
	sed "s,^[0-9a-f]*\(.*\./dis/lib/styx\.dis\)\$,$h\1," "$S/rel1/list" | sed '/^whole$/d' | LC_ALL=C sort > "$D/rel1/list"; echo whole >> "$D/rel1/list"
	releases 2
	server a,b
	machine st "a b"
	: > "$D/st/audit"
	# -w 5: a vid9p for each client, each keeping a minute of frames, filled the heap when the machine was slow
	start one /tests/dist/watch.sh "#U*$D/st" 2 '' "load std; ndb/cs; listen -A tcp!127.0.0.1!$((port+5)) {vid9p -w 5 -r $I/clip.y4m}"
	tell publish 1
	installed one 1 "a release with a flaw in it"
	python3 -I "$ROOT/tests/host/relink/stream.py" "$ROOT" ${m#-c} "$I" $((port+5)) "$D/one.out" > "$D/stream.log" 2>&1 & stream=$!
	until_ 60 test -e "$D/ready" || fail "the stream did not start: $(tail -3 "$D/stream.log")"
	tell archive 2
	x=$(count one 'has not signed'); y=$(count one 'styx.dis: replaced')
	tell sign a 2; tell wake
	until_ 60 again one 'has not signed' "$x" && [ "$(count one 'styx.dis: replaced')" = "$y" ] && pass "signed by one of the two keys: nothing replaced" || fail "signed by one of the two keys: nothing replaced"
	tell sign b 2; tell wake
	installed one 2 "signed by both: installed"
	until_ 60 again one 'styx.dis: replaced' "$y" && pass "and put in place of the one that runs" || fail "and put in place of the one that runs"
	touch "$D/patched"
	wait $stream || bad=1
	grep -E '^(PASS|FAIL)' "$D/stream.log" | sed "s/: -c.: /: $P: /"
	grep -qE '^(PASS|FAIL)' "$D/stream.log" || fail "the stream: $(tail -5 "$D/stream.log")"
	[ "$(grep -c 'dist patched [0-9a-f]* release=2 /dis/lib/styx.dis: replaced' "$D/st/audit")" = 1 ] && pass "and the audit log has what was replaced" || fail "and the audit log has what was replaced"
	grep -hE '^distwatch: .*modules replaced|^old ' "$D/one.out" | sed 's/^/  /'
}
G() { mode=-c0; H; }

if [ -n "$PART" ]; then
	P=$PART; D=$S/$P; I=/tmp/distwatch/$P
	mkdir -p "$D"
	trap 'kill -9 $pids 2>/dev/null' EXIT
	trap 'exit 1' TERM INT HUP
	case $P in E) port=17230;; A) port=17240;; T) port=17250;; N) port=17260;; U) port=17263;; C) port=17266;; L) port=17270;; K) port=17280;; B) port=17290;; W) port=17300;; P) port=17310;; H) port=17320;; G) port=17340;; esac
	$P
	exit $bad
fi

rm -rf "$S"; mkdir -p "$S" "$ROOT/mnt/audit"	# a fresh clone has no such mount point
links() { for d in $parts; do ln -s ../rel2/$d "$S/rel$1/$d"; done; }
for r in 1 2 3 4; do
	mkdir -p "$S/rel$r/mnt/dist"; : > "$S/rel$r/mnt/dist/.gitkeep"
	for d in $parts; do [ $d = mnt ] || cp -r "$ROOT/$d" "$S/rel$r/$d"; done
	rm -f "$S/rel$r/dis/xenith/render/.gitkeep"
	echo "release$r" > "$S/rel$r/dis/distmark"
done
rm "$S/rel3/dis/lib/crypt/suite/aes-256-gcm-sha384.dis"
mkdir "$S/rel4/dis/only4"; echo here > "$S/rel4/dis/only4/only4.in"
with_timeout 120 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; for r in 1 2 3 4 {sh /lib/sh/dist /tmp/distwatch list /tmp/distwatch/rel\$r $(echo $parts) > /tmp/distwatch/rel\$r/list}; echo halt > /dev/sysctl" < /dev/null > /dev/null 2>&1
# release 2 with the list of a tree that has a file more, as a store that
# leaves one out and says nothing would show it; and with no list
mkdir "$S/rel5" "$S/rel6"; for r in 5 6; do links $r; done
sed 's,\./dis/ls\.dis$,&x,' "$S/rel2/list" > "$S/rel5/list"; : > "$S/rel6/list"
# and with the list of a tree whose ls is another file
mkdir "$S/rel7"; links 7
h=$(printf '%096d' 0); sed "s,^[0-9a-f]*\(.*\./dis/ls\.dis\)\$,$h\1," "$S/rel2/list" | LC_ALL=C sort | sed '/^whole$/d' > "$S/rel7/list"; echo whole >> "$S/rel7/list"
rc=0
trap 'kill $jobs 2>/dev/null; exit 1' TERM INT HUP
# a few at a time: each is several emulators
for batch in "${1:-E A T}" "U C L W" "K N B P" "H G"; do
	for p in $batch; do
		PART=$p with_timeout 400 sh "$0" > "$S/$p.log" 2>&1 &
		eval "job$p=$!"; jobs="$jobs $!"
	done
	for p in $batch; do
		eval "wait \$job$p" || { rc=1; grep -q '^FAIL' "$S/$p.log" || echo "FAIL: $p: did not finish"; }
		cat "$S/$p.log"
	done
	[ -z "$1" ] || break
done
[ $rc = 0 ] && rm -rf "$S"
exit $rc
