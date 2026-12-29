#!/bin/sh
#
# remote_window_test.sh - a program run on another machine with
# REMOTE-DESKTOP.md's 3b (cpu -e, wmimport over a wmexport of the
# viewer's window manager) gets its window, whatever its init does.
#
# wm/sh's init spawns its main and returns.  wmimport ran the command
# and returned with it, so cpu ended the session and the proxy serving
# the program's window went with it: the program waited for ever on a
# proxy that had gone, and nothing was drawn (a phone running the Pi's
# shell this way saw an empty window manager).  wm/clock, whose init
# never returns, worked, which hid it.
#
# One emu under SDL's dummy driver, as the viewer and the far machine
# both: a signer and a certificate made for the test, rstyxd on the
# loopback, and in a shell inside wm/wm:
#   1. wm/sh through 3b: a window in the exported window manager
#      (wmx/1), the shell drawn in it, by pixel
#   2. wm/clock the same way: a window too
#   3. the windows' files looked at (ls -l wmx/*/*): they are still
#      served.  wmexport took the end of any fid on a window's wmctl, a
#      stat's too, for the program's own, and dropped the window
#   4. a command that opens no window: cpu returns, after the grace
#      wmimport gives a first window
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in wm/wm.dis wm/sh.dis wm/clock.dis wmimport.dis wmexport.dis cpu.dis auxi/rstyxd.dis \
	auxi/cpuslave.dis listen.dis auth/createsignerkey.dis auth/mkauthinfo.dis scap.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

W="$ROOT/tmp/remote_window_test.$$"
rm -rf "$W"
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT
E=/tmp/remote_window_test.$$
PORT=$(freeport)

cat > "$W/run.sh" <<RUN
load std expr
run /tests/inferno/serveon.rc
ndb/cs
user=\`{cat /dev/user}
mkdir -p /usr/\$user/keyring $E/keys
auth/createsignerkey -f $E/keys/signer rw-signer
auth/mkauthinfo -k 'key=$E/keys/signer' \$user $E/keys/default
fn srv { listen -k $E/keys/default \$1 auxi/rstyxd }
announce $PORT srv
addr=tcp!127.0.0.1!\$port
cp $E/keys/default /usr/\$user/keyring/\$addr
mkdir -p $E/cx/dev $E/cx/wmx
bind /dev $E/cx/dev
mount {wmexport} $E/cx/wmx
cpu -e $E/cx \$addr wmimport -w /n/client/wmx wm/sh > $E/sh.out >[2=1] &
sleep 8
echo SHWINS \`{ls $E/cx/wmx}
scap $E/sh.img
cpu -e $E/cx \$addr wmimport -w /n/client/wmx wm/clock > $E/clock.out >[2=1] &
sleep 6
echo CLOCKWINS \`{ls $E/cx/wmx}
ls -l $E/cx/wmx/*/* > /dev/null
sleep 1
echo LISTEDWINS \`{ls $E/cx/wmx}
t0=\`{cat /dev/time}
cpu -e $E/cx \$addr wmimport -w /n/client/wmx echo nowindow > $E/none.out >[2=1]
t1=\`{cat /dev/time}
echo NONE \`{calc '(' \$t1 - \$t0 ')' / 1000000}
echo REMOTE-DONE
echo halt > '#c/sysctl'
RUN
SDL_VIDEODRIVER=dummy with_timeout 150 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m \
	-g800x600 -r"$ROOT" wm/wm sh "$E/run.sh" > "$W/log" 2>&1 < /dev/null || true
if ! grep -q 'scap: wrote' "$W/log"; then
	if grep -q -i 'no display\|headless\|cannot.*draw\|winctl' "$W/log"; then
		echo "SKIP: no display in this emulator (a headless build)"
		exit 77
	fi
	echo "FAIL: no screen captured"; grep -v fsqid "$W/log" | tail -10; exit 1
fi
grep -q '^REMOTE-DONE' "$W/log" || { echo "FAIL: the session did not finish"; grep -v fsqid "$W/log" | tail -10; exit 1; }

fail=0
pass() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }

shwins=$(sed -n 's/^SHWINS //p' "$W/log")
case " $shwins " in
*"/wmx/1 "*) pass "a remote wm/sh, whose init returns, has a window ($shwins)" ;;
*) bad "a remote wm/sh has no window: '$shwins' ($(cat "$W/sh.out" 2>/dev/null | tr '\n' ' '))" ;;
esac

# the shell drawn: its text area's near-black across the window
python3 - "$ROOT/tools" "$W/sh.img" <<'PY' && pass "the remote shell is drawn in it" || bad "the remote shell's window is not drawn"
import sys
sys.path.insert(0, sys.argv[1])
from p9img2png import load
im = load(sys.argv[2])
x0, y0, x1, y1 = im.r if hasattr(im, "r") else (0, 0, 800, 600)
w = x1 - x0
rgb = im.rgb
dark = 0
for y in range(20, 200, 4):
    for x in range(40, 400, 4):
        p = (y * w + x) * 3
        if rgb[p] + rgb[p+1] + rgb[p+2] < 90:
            dark += 1
sys.exit(0 if dark > 2000 else 1)
PY
clockwins=$(sed -n 's/^CLOCKWINS //p' "$W/log")
case " $clockwins " in
*"/wmx/2 "*) pass "a remote wm/clock, whose init does not return, has one too ($clockwins)" ;;
*) bad "a remote wm/clock has no window: '$clockwins'" ;;
esac

listed=$(sed -n 's/^LISTEDWINS //p' "$W/log")
case " $listed " in
*"/wmx/1 "*) pass "a remote window whose files are listed is still served" ;;
*) bad "a remote window went when its files were listed: '$listed'" ;;
esac

none=$(sed -n 's/^NONE //p' "$W/log")
secs=${none%%.*}
if [ -n "$secs" ] && [ "$secs" -le 30 ]; then
	pass "a command that opens no window ends its session (${secs}s, the grace for a first window among them)"
else
	bad "a command that opens no window did not end its session: '$none'"
fi

exit $fail
