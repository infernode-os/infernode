#!/bin/sh
#
# charon_twoemus_test.sh — several emulators of one root each show pages
# with scripts at the same time, and every page's scripts run.  A page's
# script engine is given a name space made in a directory of /tmp, which
# is the host's: named by its process number alone, two emulators' were
# the same directory, one's was taken away as the other's page ended,
# and that other page was shown without its scripts ("confine: ... does
# not exist", "permission denied").  WPT's runs have an emulator a
# processor, and lost a page or two in ten thousand this way.
#
# Six emulators, started together, show forty pages each; every page's
# script must have run (it logs a line), and none is refused its engine.

set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
EMU="${EMU:-}"
if [ -z "$EMU" ]; then
	for e in "$ROOT/emu/Linux/o.emu" "$ROOT/emu/MacOSX/o.emu"; do
		[ -x "$e" ] && EMU="$e" && break
	done
fi
[ -n "$EMU" ] && [ -x "$EMU" ] || { echo "SKIP: no emulator"; exit 77; }
[ -f "$ROOT/dis/tests/charonbatch.dis" ] || { echo "SKIP: tests not built"; exit 77; }

mkdir -p "$ROOT/tmp"
d=$(mktemp -d "$ROOT/tmp/twoemus.XXXXXX") || exit 1
trap 'rm -rf "$d"' EXIT
rel="/${d#"$ROOT"/}"
cat >"$d/p.html" <<'P'
<!DOCTYPE html><title>p</title><body style="margin:0"><div id="a" style="width:10px;height:10px;background:red"></div>
<script>document.getElementById("a").style.background = "lime";</script>
P
for e in 1 2 3 4 5 6; do
	i=0
	while [ $i -lt 40 ]; do
		echo "file://$rel/p.html $rel/$e-$i.img -s"
		i=$((i+1))
	done >"$d/list.$e"
done
pids=
for e in 1 2 3 4 5 6; do
	SDL_VIDEODRIVER=dummy timeout -s KILL 100 "$EMU" -c1 -pheap=256m -pmain=256m -pimage=128m \
		-r"$ROOT" /dis/tests/charonbatch.dis 20 20 "$rel/list.$e" </dev/null >"$d/log.$e" 2>&1 &
	pids="$pids $!"
done
for p in $pids; do wait "$p"; done
if grep -qh 'no display' "$d"/log.*; then
	echo "SKIP: no display"
	exit 77
fi
failed=0
n=$(cat "$d"/log.* | grep -c '^ok ')
[ "$n" = 240 ] && echo "PASS: 240 pages shown" || { echo "FAIL: $n of 240 pages shown"; failed=1; }
bad=$(cat "$d"/log.* | grep '^charon: scripts')
[ -z "$bad" ] && echo "PASS: every page had its script engine" ||
	{ echo "FAIL: pages shown without their scripts:"; echo "$bad" | head -5; failed=1; }
# the picture a page whose script did not run leaves is another's
u=$(cksum "$d"/*.img 2>/dev/null | awk '{print $1}' | sort -u | wc -l)
[ "$u" -eq 1 ] && echo "PASS: every page's script had run" || { echo "FAIL: $u different pictures of one page"; failed=1; }
[ $failed = 0 ] && echo "ALL PASS"
exit $failed
