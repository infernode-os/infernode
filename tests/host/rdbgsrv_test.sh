#!/bin/bash
#
# tests/host/rdbgsrv_test.sh
#
# auxi/rdbgsrv (rdbgsrv(8)) mounts what a board serves over a serial line,
# here one of the test's own (tests/serialfar.b): a directory listed and a
# file read whole.  It never did: the first message ended it.  And it finds
# the board's ok after an o of noise, for which it waited for ever.
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/rdbgsrv.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
mkdir "$D/dir" "$D/m"
head -c 100000 /dev/urandom > "$D/dir/big"
rc=0
for noise in "" xo; do
	what="a file read over the line"
	[ -n "$noise" ] && what="$what, noise before the ok"
	rm -f "$D/copy"
	cat > "$D/run.sh" <<EOF
load std
/dis/tests/serialfar.dis $T/dir $noise
auxi/rdbgsrv -f /chan/eia0 $T/m
cp $T/m/big $T/copy
echo halt > '#c/sysctl'
EOF
	SDL_VIDEODRIVER=dummy with_timeout 15 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/out" 2>&1
	if cmp -s "$D/dir/big" "$D/copy"; then
		echo "PASS: $what"
	else
		echo "FAIL: $what: $(cat "$D/out")"
		rc=1
	fi
done
[ $rc = 0 ] && echo "PASS: rdbgsrv_test"
exit $rc
