#!/bin/sh
#
# settings_network_test.sh — wm/settings's Network panel under wm/wm,
# driven by the pointer and keyboard through tests/wm/network.sh, with
# Wi-Fi from files laid out as ether4330 serves them and Bluetooth
# from bt9p(4) over btmock(4):
#
#  - Wi-Fi: a scan listed (one row a network, a name with quotes
#    whole), a passphrase typed and joined: the key in factotum under
#    the network's name and nowhere else (not in ip/wpa's log, not
#    shown), wifi(1) listing it as known;
#  - Bluetooth: a scan listed, a classic device paired by numeric
#    comparison answered Yes in the panel (bt9p's iocap yesno for the
#    pairing, put back after), a PIN given for a device into bt9p's
#    factotum, the device forgotten, an LE mouse connected (bthid);
#  - hosted, with no interfaces and no bt9p: each view says so;
#  - every file of /net/bt and the radio's ifstats never answering:
#    the views still come up and nothing is left blocked behind them.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/settings.dis dis/scap.dis dis/wifi.dis dis/bt9p.dis dis/btmock.dis dis/bthid.dis dis/auth/factotum.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/settings_network_test.$$
LOG=$(mktemp)
trap 'rm -f "$LOG"; rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
failed=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; failed=1; }
line() { grep "^R $1\( \|\$\)" "$LOG" | head -1 | cut -d' ' -f3-; }

# run SECONDS VARS: tests/wm/network.sh with $ROOT/$T/steps.sh
run() {
	rm -rf "$ROOT/$T/fakenet" "$ROOT/$T"/*.img "$ROOT/$T/wpa.log" "$ROOT/$T/btkeys" "$ROOT/$T/sb"
	SDL_VIDEODRIVER=dummy with_timeout "$1" "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T /tmp; $2 wm/wm sh /tests/wm/network.sh" \
		</dev/null >"$LOG" 2>&1 || true
	grep -q '^R done' "$LOG" || { fail "the driver did not finish"; sed -n '/^R /!p' "$LOG" | tail -5; }
	[ "$(line alive)" -ge 1 ] 2>/dev/null && pass "Settings still running" || fail "Settings not running: $(line alive)"
}

# a shot's rectangle, its digest: did the panel change?
digest() {
	python3 - "$ROOT/tools" "$ROOT/$T/$1.img" "$2" <<'EOF'
import sys, hashlib
sys.path.insert(0, sys.argv[1])
from p9img2png import load
x0, y0, x1, y1 = [int(v) for v in sys.argv[3].split(',')]
try:
	im = load(sys.argv[2])
	h = hashlib.md5()
	for y in range(y0, y1):
		p = (y*im.w + x0)*3
		h.update(im.rgb[p:p + (x1 - x0)*3])
	print(h.hexdigest())
except Exception as e:
	print('none:' + str(e))
EOF
}

mkdir -p "$ROOT/$T"

# ── Wi-Fi and Bluetooth, the panel's buttons at -g1000x800 ──
# Where the Network panel's controls are, set in Go (Tk's face) at
# -g1000x800: the views' buttons at y 30, Wi-Fi's Scan and Join selected
# at 211 and 302 by 225, its list's first row at y 104, the passphrase at
# 365 275; Bluetooth's Scan and Connect at 294 and 369 by 110, its nearby
# list's rows from y 182, 22 apart, Yes at 240 298, the PIN and Set at
# 344 and 398 by 284, Forget selected at 303 318, the paired list's
# first row at y 352.
cat > "$ROOT/$T/steps.sh" <<'EOF'
shot ifc
click 322 28; sleep 2; shot wifi
click 211 225; sleep 4; shot scanned
check wrows wifi -i /net/ether1 scan 1
click 300 104
click 365 275; type 'correct horse battery'
click 302 225; sleep 4
check wkey grep wpapsk /mnt/factotum/ctl
check wknown wifi known
check wlog cat /tmp/wpa.log '|' grep horse '|' wc -l
click 402 28; sleep 2; shot bt
click 294 110; sleep 32
click 280 182; click 369 110; sleep 6; shot confirm
check pairiocap grep iocap /net/bt/status
click 240 298; sleep 6
check paired cat /net/bt/paired
check iocap grep iocap /net/bt/status
click 280 182; click 344 284; type 9731; click 398 284; sleep 3
check pin grep btpin /mnt/factotum/ctl
click 280 352; click 303 318; sleep 3
check forgot grep classic /net/bt/paired '|' wc -l
click 280 204; click 369 110; sleep 15
check le cat /net/bt/paired
check bthid ps '|' grep Bthid '|' wc -l
EOF
run 240 ""
[ "$(digest ifc 186,40,568,440)" != "$(digest wifi 186,40,568,440)" ] && pass "the Wi-Fi view replaced Interfaces" || fail "the Wi-Fi view did not change the panel"
r=$(line wrows)
case "$r" in
*"-31 5 wpa2 Home Net"*"-55 6 open Cafe"*"Neighbour's \"Net\""*)
	pass "wifi scan: strongest first, one row a network, a quoted name whole" ;;
*)	fail "wifi scan: $r" ;;
esac
case "$(line wkey)" in
*"proto=wpapsk essid='Home Net' !password?"*) pass "the passphrase went to factotum for Home Net, shown as !password?" ;;
*) fail "factotum's keys: $(line wkey)" ;;
esac
[ "$(line wknown)" = "Home Net" ] && pass "wifi known lists Home Net" || fail "wifi known: $(line wknown)"
[ "$(line wlog)" = 0 ] && pass "the passphrase is not in ip/wpa's log" || fail "ip/wpa's log has it: $(line wlog)"
grep -q 'correct horse' "$LOG" && fail "the passphrase reached the console" || pass "the passphrase is on no console"
[ "$(line pairiocap)" = "iocap yesno" ] && pass "pairing from the panel asks for a numeric comparison" || fail "iocap while pairing: $(line pairiocap)"
[ "$(digest bt 186,264,568,280)" != "$(digest confirm 186,264,568,280)" ] && pass "the panel showed the comparison's question" || fail "no question shown"
[ "$(line paired)" = "bb:bb:bb:bb:bb:02 classic" ] && pass "Yes paired bb:bb:bb:bb:bb:02" || fail "paired: $(line paired)"
[ "$(line iocap)" = "iocap none" ] && pass "bt9p's iocap put back after" || fail "iocap after: $(line iocap)"
case "$(line pin)" in
"proto=btpin addr=bb:bb:bb:bb:bb:02 !pin?") pass "the PIN went to bt9p's factotum, not shown" ;;
*) fail "PIN in factotum: $(line pin)" ;;
esac
grep -q 9731 "$LOG" && fail "the PIN reached the console" || pass "the PIN is on no console"
[ "$(line forgot)" = 0 ] && pass "Forget took the pairing away" || fail "after Forget: $(line forgot)"
case "$(line le)" in
*"ee:ee:ee:ee:ee:05 le"*) pass "Connect on the LE mouse paired it" ;;
*) fail "LE: $(line le)" ;;
esac
[ "$(line bthid)" -ge 1 ] 2>/dev/null && pass "bthid runs for it" || fail "bthid: $(line bthid)"
# what bt9p, btmock and the rest said, which the checks above do not
# show: a server that went ("mount rpc error") says why only there
if [ $failed != 0 ]; then
	echo "--- the emulator's console, less the driver's lines:"
	sed -n '/^R /!p' "$LOG" | tail -60
fi

# ── hosted: no interface of its own, no bt9p ──
cat > "$ROOT/$T/steps.sh" <<'EOF'
shot h0
click 322 28; sleep 3; shot h1
click 402 28; sleep 3; shot h2
check net ls /net
EOF
run 90 "nofakenet=1; nobt=1;"
a=$(digest h0 186,40,568,440); b=$(digest h1 186,40,568,440); c=$(digest h2 186,40,568,440)
[ "$a" != "$b" ] && [ "$b" != "$c" ] && [ "$a" != "$c" ] && pass "hosted: three views, each its own" || fail "hosted views: $a $b $c"
case "$(line net)" in
*ether*) fail "hosted /net has an interface: $(line net)" ;;
*) pass "hosted /net: $(line net)" ;;
esac

# ── every Bluetooth file and the radio's ifstats never answering ──
cat > "$ROOT/$T/steps.sh" <<'EOF'
click 322 28; sleep 6
click 402 28; sleep 6
click 242 28; sleep 6
click 322 28; sleep 6
click 402 28; sleep 6
shot s0
EOF
run 150 "stall=1;"
p=$(line procs)
[ -n "$p" ] && [ "$p" -le 3 ] && pass "stalled: $p Settings procs left after five views" || fail "stalled: $p Settings procs left (blocked readers kept)"
grep -q 'no answer from /net/bt/status' "$LOG" && pass "stalled: it says which file did not answer" || fail "stalled: no word of the stall"

if [ $failed = 0 ]; then echo "ALL PASS"; exit 0; fi
exit 1
