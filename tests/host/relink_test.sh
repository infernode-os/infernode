#!/bin/sh
# relink_test.sh: a module replaced under the programs that have it loaded
# (relink(1), relink(3), libinterp/relink.c), under -c1 and -c0.
#
#  1. tests/relinkdrive.b on versions of tests/relink/mod.b: the next call
#     is the new code with the module's data kept, a call in progress
#     finishes in the old, a function reference held from before calls the
#     new; the control file opens to write once; a list made for another
#     old version replaces nothing; a variable of another type and a new
#     variable are refused; replaced back and forth for some seconds with
#     four processes calling it throughout.
#  2. tests/host/relink/stream.py: vid9p streams video to a 9P client that
#     checks every frame; styx(2) with a flaw put back (a Twrite's count of
#     ff ff ff ff ends the server's reader) is attacked, replaced by the
#     tree's while the stream runs, and attacked again on a server that
#     was waiting for its next message since before: nothing breaks, no
#     server was restarted, and the stream never stopped.
#
# An argument of 1 or 0 runs one mode.
. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "relink_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "relink_test: SKIP (no python3)"; exit 77; }
LIMBO=$(ls "$ROOT"/*/*/bin/limbo 2>/dev/null | head -1)
[ -x "$LIMBO" ] || { echo "relink_test: SKIP (no native limbo)"; exit 77; }
rc=0
one() {
	c=$1
	T=/tmp/relink$c; D="$ROOT$T"
	rm -rf "$D"; mkdir -p "$D/cur" "$D/old" "$D/new"
	ver() {	# name, extra, spare's type, check, spare's value
		mkdir -p "$D/v$1"
		sed "s/VERSION/v$1/g; s/^EXTRA\$/$2/; s/^SPARE\$/spare: $3;/; s/^	SPARESET\$/	spare = $5;/; s/^	CHECK\$/	$4/" tests/relink/mod.b > "$D/v$1/mod.b"
		(cd "$D/v$1" && "$LIMBO" -g -I"$ROOT/module" -o mod.dis mod.b) || { echo "FAIL: -c$c: version $1 does not compile"; rc=1; }
	}
	chk='if(len s > 8) raise "refused: " + why;'
	why='why: con "too long";'
	ver 1 '' int '' 0
	ver 2 "$why" int "$chk" 0
	ver 3 "$why" int "$chk # 3" 0
	ver 4 "$why" string "$chk" '"x"'
	ver 5 "extra := 7; $why" int "$chk" 0
	out=$(with_timeout 120 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "/dis/tests/relinkdrive.dis $T 8; echo halt > /dev/sysctl" 2>&1)
	echo "$out" | grep -E '^(PASS|FAIL)' | sed "s/: /: -c$c: /"
	echo "$out" | grep -q '^FAIL' && rc=1
	echo "$out" | grep -q '^done$' || { echo "FAIL: -c$c: the driver did not finish"; echo "$out" | tail -20; rc=1; }
	echo "$out" | grep -E 'replacements|calls beside' | sed "s/^/-c$c: /"

	cp appl/lib/styx.b "$D/new/styx.b"
	sed 's/if(count < 0 || count > len f-O)/if(count > len f-O)/' appl/lib/styx.b > "$D/old/styx.b"
	cmp -s "$D/old/styx.b" "$D/new/styx.b" && { echo "FAIL: -c$c: styx.b has no such check to take out"; rc=1; }
	for v in old new; do (cd "$D/$v" && "$LIMBO" -g -I"$ROOT/module" -o styx.dis styx.b) || rc=1; done
	with_timeout 100 python3 tests/host/relink/stream.py "$ROOT" $c $T $(freeport) || rc=1
	rm -rf "$D"
}
case "$1" in
1|0)	one $1 ;;
*)	sh "$0" 1 > "$ROOT/tmp/relink_test.1" 2>&1 &
	sh "$0" 0 > "$ROOT/tmp/relink_test.0" 2>&1; r0=$?
	wait $!; r1=$?
	cat "$ROOT/tmp/relink_test.1" "$ROOT/tmp/relink_test.0"; rm -f "$ROOT/tmp/relink_test.1" "$ROOT/tmp/relink_test.0"
	[ $r0 = 0 ] && [ $r1 = 0 ] || rc=1 ;;
esac
[ $rc = 0 ] && echo "relink_test: PASS" || echo "relink_test: FAIL"
exit $rc
