#!/bin/sh
#
# settings_snapshots_test.sh — wm/settings's Snapshots panel under
# wm/wm, driven by the pointer and keyboard through
# tests/wm/snapshots.sh: sealed snapshots and the copies of them kept
# elsewhere, a client of ventikeys(8), snapd(8) and offsite(8).
#
#  - with snapshots off, the panel's first button turns them on
#    encrypted: it makes the ring of keys and the class snapshots are
#    sealed under and names the class for snapd before any snapshot is
#    taken (one in clear would stay in the store for good); the ring's
#    two recovery keys are shown alone, whole, until dismissed;
#  - "Snapshot now" then stores a sealed snapshot: no block of the
#    store in clear, and the log names the class;
#  - the days a key is used and kept, changed from the panel;
#  - the copies' view: the keys copied to a directory and the store to
#    another, each listed as up to date, the copies what offsite(8)
#    makes; one chosen in the list and unlisted, its files as they were;
#  - no recovery key is left in the log.
#
# The clicks are at the places the panel puts its controls in a 560 by
# 440 window; shots are kept in $T when a step fails.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/settings.dis dis/scap.dis dis/ventikeys.dis dis/ventiblocks.dis dis/snapd.dis dis/auth/factotum.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/settings_snapshots_test.$$
LOG="$ROOT/$T/log"
cd "$ROOT"
rm -rf "$T"; mkdir -p "$T"
failed=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; failed=1; }
line() { grep "^R $1\( \|\$\)" "$LOG" | head -1 | cut -d' ' -f3-; }
is() { if [ "$(line "$1")" = "$2" ]; then pass "$3"; else fail "$3 ($1: $(line "$1"), wanted $2)"; fi; }

cat > "$T/steps.sh" <<'EOF2'
shot s0
check plain0 cat /usr/inferno/snapshots/class
# Enable daily snapshots, encrypted
click 360 69
sleep 8
shot s1
check on ls /usr/inferno/snapshots/on
check ring ls /tmp/ring
check class cat /usr/inferno/snapshots/class
check rule1 ventikeys ls '|' grep '''^class'''
check slots ventikeys slot '|' wc -l
# its page is dismissed
click 267 301
sleep 2
shot s2
# Snapshot now
click 438 68
sleep 6
check log awk '''{print $4}''' /usr/inferno/snapshots/log
check plain ventiblocks /tmp/store/data '|' grep ''' -$''' '|' wc -l
check sealed ventiblocks /tmp/store/data '|' grep -v ''' -$''' '|' sed 1q '|' wc -l
# the days
click 301 198
type 30
click 455 198
type 200
click 517 198
sleep 4
check rule2 ventikeys ls '|' grep '''^class'''
# days that are none change nothing
click 301 198
type x
click 517 198
sleep 2
check rule3 ventikeys ls '|' grep '''^class'''
# the copies: the keys to one directory, the store to another
click 300 235
sleep 3
shot s5
click 420 135
type /tmp/usb
click 252 166
sleep 8
shot s6
check ringcopy cmp /tmp/ring /tmp/usb/ventikeys '>[2=1];' echo cmp '$status'
click 420 177
type /tmp/vault
click 410 208
sleep 10
shot s7
check storecopy ls /tmp/vault
check storewhole cat /tmp/vault/data.* '|' ventiblocks '|' wc -l
check storehas ventiblocks /tmp/store/data '|' wc -l
check listed sh /lib/sh/offsite '|' awk '''{print $1, $2, $3}'''
# the second chosen and unlisted
click 300 140
click 300 182
sleep 4
check listed2 sh /lib/sh/offsite '|' awk '''{print $1, $2, $3}'''
check kept ls /tmp/vault
# back
click 202 245
sleep 3
shot s8
EOF2

SDL_VIDEODRIVER=dummy with_timeout 300 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "bind -c /$T /tmp; wm/wm sh /tests/wm/snapshots.sh" </dev/null >"$LOG" 2>&1 || true

grep -q '^R done' "$LOG" && pass "the driver finished" || fail "the driver did not finish"
[ "$(line alive)" -ge 1 ] 2>/dev/null && pass "Settings still running" || fail "Settings not running: $(line alive)"
is open "0 0 0 568 448" "the panel's window is up"
case "$(line plain0)" in *"does not exist"*) pass "no class before one is asked for";; *) fail "a class before any was asked for: $(line plain0)";; esac
is ring /tmp/ring "enabled encrypted: the ring of keys is made"
is on /usr/inferno/snapshots/on "snapshots are on"
is class snapshots "names the class for snapd"
is rule1 "class snapshots period 90 keep 365" "and makes it: a key for 90 days, kept 365"
is slots 2 "the ring has its two recovery keys"
is log snapshots "Snapshot now: the log names the class"
is plain 0 "no block of the store in clear"
is sealed 1 "and it holds sealed ones"
is rule2 "class snapshots period 30 keep 200" "the days changed from the panel"
is rule3 "class snapshots period 30 keep 200" "days that are no number change nothing"
is ringcopy "cmp" "the keys copied to a directory: the ring's file"
is storecopy "/tmp/vault/data.0000000000000000" "the store copied to another"
[ -n "$(line storewhole)" ] && [ "$(line storewhole)" = "$(line storehas)" ] && pass "every block of it" || fail "the store's copy: $(line storewhole) of $(line storehas) blocks"
is listed "ring /tmp/usb current store /tmp/vault current" "both listed, up to date"
is listed2 "ring /tmp/usb current" "the second chosen in the list and unlisted"
is kept "/tmp/vault/data.0000000000000000" "its files as they were"
if grep -q -E '([0-9a-f]{4}-){16}[0-9a-f]{4}' "$LOG"; then fail "a recovery key is in the log"; else pass "no recovery key in the log"; fi

# the shots: what is on the screen
python3 - "$ROOT/tools" "$ROOT/$T" <<'EOF2' || failed=1
import sys
sys.path.insert(0, sys.argv[1])
from p9img2png import load
d = sys.argv[2]
ok = True
def region(name, box):
    im = load(d + '/' + name + '.img')
    x0, y0, x1, y1 = box
    return [im.px(x, y) for y in range(y0, y1) for x in range(x0, x1)]
def ink(name, box):
    r = region(name, box)
    bg = max(set(r), key=r.count)
    return sum(1 for p in r if p != bg)
def check(what, cond):
    global ok
    print(('PASS: ' if cond else 'FAIL: ') + what)
    ok = ok and cond
check("off, the panel offers them encrypted first, and in clear", ink('s0', (175, 55, 560, 125)) > 600)
check("the recovery keys are shown: four lines", ink('s1', (175, 105, 560, 210)) > 1200)
check("and nothing of the panel under their button", ink('s1', (175, 325, 560, 425)) == 0)
check("dismissed, the panel is back, with the days and the copies", ink('s2', (175, 165, 560, 230)) > 600)
check("the copies' view begins with none", ink('s5', (175, 105, 560, 122)) > 30 and ink('s5', (175, 230, 560, 425)) == 0)
check("the keys' copy is listed", ink('s6', (175, 108, 560, 126)) > 100)
check("and the store's under it", ink('s7', (175, 130, 560, 150)) > 100)
check("back, the panel says how the copies stand", ink('s8', (175, 222, 560, 250)) > 300)
sys.exit(0 if ok else 1)
EOF2
if [ "$failed" = 0 ]; then rm -rf "$ROOT/$T"; else echo "--- $LOG"; grep -v '^R ' "$LOG" | tail -5; fi
exit $failed
