#!/bin/bash
#
# #Θ, sensor(3): the phone's sensors that are not a position, through the
# desktop's stub (emu/port/sensorbridge-stub.c) and tests/sensor/drive.sh:
#   with none, every sensor absent, a stream's open and power refused
#   with the reason;
#   with $INFERNODE_SENSOR_FAKE, the files; heading, pressure and motion
#   lines as sensor(3) gives them (time, then the values; pressure's
#   altitude the standard atmosphere's), a second reader of a stream
#   given its lines from its open on, motion ten a second; power's
#   attributes.
#
. "$(dirname "$0")/common.sh"
set -u
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
T=tmp/sensor_test.$$
D="$ROOT/$T"
mkdir -p "$D/none" "$D/fake"
trap 'rm -rf "$D"' EXIT
cd "$ROOT"
(unset INFERNODE_SENSOR_FAKE
with_timeout 30 "$EMU" -r"$ROOT" /dis/sh.dis /tests/sensor/drive.sh "/$T/none" none \
	</dev/null >"$D/none/log" 2>&1) || true
(export INFERNODE_SENSOR_FAKE='87.5 85.0 1001.3'
with_timeout 30 "$EMU" -r"$ROOT" /dis/sh.dis /tests/sensor/drive.sh "/$T/fake" fake \
	</dev/null >"$D/fake/log" 2>&1) || true

failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }
f() { cat "$D/$1" 2>/dev/null || true; }
for r in none fake; do
	grep -q '^R done' "$D/$r/log" || { fail "the $r driver did not finish"; tail -20 "$D/$r/log"; exit 1; }
done

[ "$(f none/ls | tr '\n' ' ')" = "#Θ/heading #Θ/motion #Θ/power #Θ/pressure #Θ/status " ] && pass "its files" ||
	fail "ls: $(f none/ls | tr '\n' ' ')"
[ "$(f none/status | tr '\n' ' ')" = "heading absent pressure absent motion absent power absent " ] &&
	pass "none: every sensor absent" || fail "status: $(f none/status | tr '\n' ' ')"
f none/err.heading | grep -q 'no heading sensor on this host' && pass "none: a stream's open refused, saying why" ||
	fail "open: '$(f none/err.heading)'"
f none/err.power | grep -q 'no power information' && pass "none: power refused, saying why" ||
	fail "power: '$(f none/err.power)'"

[ "$(f fake/status | tr '\n' ' ')" = "heading present pressure present motion present power present " ] &&
	pass "fake: every sensor present" || fail "status: $(f fake/status | tr '\n' ' ')"
[ "$(f fake/power)" = "battery=0.50 charging=no thermal=nominal lowpower=no" ] && pass "power read whole" ||
	fail "power: '$(f fake/power)'"
if python3 -I - "$D/fake" <<'PY'
import sys, time, os
d = sys.argv[1]
def lines(n):
    return [l.split() for l in open(os.path.join(d, n)) if l.strip()]
now = time.time()
h = lines("heading")
assert len(h) >= 2, h
for i, l in enumerate(h[:2]):
    assert len(l) == 4 and abs(float(l[0]) - now) < 60, l
    assert float(l[1]) == 87.5 + i and float(l[2]) == 85.0 + i and l[3] == "5.0", l
h2 = lines("heading2")
assert h2 and all(l in h for l in h2), "two readers: the second's lines the first's, from its open on"
p = lines("pressure")
assert p and len(p[0]) == 3 and p[0][1] == "1001.30", p
assert p[0][2] == "100.0", p      # 1001.3 hPa in the standard atmosphere
m = lines("motion")
assert len(m) >= 20 and all(len(l) == 7 and l[3] == "9.8100" for l in m), m[:3]
PY
then pass "heading, pressure and motion lines; a second reader given them from its open"
else fail "streams: $(f fake/heading | head -2) / $(f fake/pressure | head -1) / $(f fake/motion | head -1)"
fi
[ $failed = 0 ] && echo "sensor_test: PASS"
exit $failed
