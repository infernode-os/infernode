#!/bin/sh
#
# The login screen's choice of interface, Assistant or Desktop, and what
# lib/lucifer/boot.sh starts from it (tests/logon/interface.sh drives
# each boot), by pixel and by what each interface serves:
#
#   - the screen shows both under the field, Assistant chosen at first,
#     and under them the line the boot gives the one chosen (-d), at
#     least 4.5:1 against the background in every theme, light and dark
#   - a click on Desktop chooses it, and keys typed after the click
#     still go to the password field; up and down choose round
#   - skipped there (Escape twice), the boot starts the Desktop: wm/wm
#     with a shell window, the choice kept in the user's
#     /usr/inferno/lib/interface, a file plumbed opening in a window of
#     its own (Xenith under wm/wm, not over it)
#   - the next login screen has Desktop chosen
#   - at the Raspberry Pi panel's 800x480, the keyboard on the screen
#     shown by a touch (wm/osk, as the boot starts it): the picker above
#     its strip, a touch on Desktop choosing it, a word tapped on the
#     keys going to the field, the keyboard still shown
#   - a password: set on the first boot with Desktop chosen, a key put
#     in factotum and saved to secstore; the next boot, Assistant chosen,
#     unlocks with it and has the key; a wrong one refused (factotum
#     still empty) and the right one after it taken
#   - with $skiplogon the boot starts Assistant whatever was chosen;
#     $interface starts that one; a phone ($infmobile) offers the Desktop too
#
# The boots with the login screen have the keyboard on the screen
# running, as every boot has: it read /dev/pointer, which has one
# reader, and the login screen, opening it second, had no clicks or
# taps at all.  Each boot has a HOME of its own (~/.infernode with
# it), so the developer's own choice is neither read nor changed.
# Needs the SDL emulator (SDL_VIDEODRIVER=dummy).
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/logon.dis dis/wm/osk.dis dis/wm/wm.dis dis/xenith.dis dis/scap.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }

W=1024
H=768
T=tmp/interface_test.$$
mkdir -p "$ROOT/$T/home"
trap '[ -n "${KEEP:-}" ] || rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"

# boot NAME VARS [WxH]: a boot with the shell variables VARS set
# before boot.sh runs and the driver beside it; its output to
# $T/NAME.log
boot() {
	name=$1
	vars=$2
	geom=${3:-${W}x$H}
	# the user's home in this $HOME, there before the boot: else /usr/$user
	# is the tree's when an earlier run left one there, and the interface
	# kept in it by one boot was chosen at the next run's first
	mkdir -p "$ROOT/$T/${home:-home}/.infernode/usr/$(id -un)/lib"
	SDL_VIDEODRIVER=dummy HOME="$ROOT/$T/${home:-home}" with_timeout 150 "$EMU" -c1 \
		-pheap=512m -pmain=512m -pimage=512m -g$geom -r"$ROOT" \
		/dis/sh.dis -l -c "$vars run /lib/lucifer/boot.sh & bind -c /$T /tmp; run /tests/logon/interface.sh" \
		</dev/null >"$ROOT/$T/$name.log" 2>&1 || true
	grep -q '^R done' "$ROOT/$T/$name.log" || {
		echo "FAIL: the $name boot's driver did not finish"
		grep -v '^fs:' "$ROOT/$T/$name.log" | tail -20
		exit 1
	}
}

failed=0
check() {
	if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2"; failed=1; fi
}
has() { grep -q "$2" "$ROOT/$T/$1.log"; }

# findpicker IMAGE W H: where the picker is on the login screen shown
# in $T/IMAGE.img: "x y top bottom field", x y a point in Desktop's
# word, or "none"
findpicker() {
	python3 - "$ROOT" "$T" "$1" "$2" "$3" <<'PY'
import sys, os
root, T, name, W, H = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
sys.path.insert(0, os.path.join(root, 'tools'))
import p9img2png as P
im = P.load(os.path.join(root, T, name + '.img'))
bg = im.px(4, 4)
# the field: the first line wide and of few colours, not the
# background; the picker is the second line drawn below it (the
# status line the first)
def rowink(y):
    return [x for x in range(0, W) if im.px(x, y) != bg]
field = None
for y in range(0, H):
    xs = rowink(y)
    if len(xs) > 250 and len(set(im.px(x, y) for x in xs)) <= 3:
        field = y
        break
if field is None:
    print('none'); sys.exit()
y = field
while y < H and rowink(y):	# past the field
    y += 1
rows = []
while y < H and len(rows) < 2:
    while y < H and not rowink(y):
        y += 1
    y0 = y
    while y < H and rowink(y):
        y += 1
    rows.append((y0, y))
if len(rows) < 2:
    print('none'); sys.exit()
y0, y1 = rows[1]
xs = sorted(set(x for yy in range(y0, y1) for x in rowink(yy)))
# Desktop is the rightmost of the line: a point inside its word
print(xs[-1] - 15, (y0 + y1) // 2, y0, y1, field)
PY
}

# the screen as it first shows, to find the picker on it
boot look 'phase=look;'
set -- $(findpicker look $W $H)
[ "$1" != none ] && [ $# = 5 ] || { echo "FAIL: no picker found below the field"; exit 1; }
X=$1 Y=$2 PY0=$3 PY1=$4 FY=$5
echo "PASS: the picker is under the field (row $PY0-$PY1, Desktop at $X $Y)"

boot pick "phase=pick; x=$X; y=$Y;"
# the line under the picker in each theme (the theme named by a file
# bound over the tree's current, which is left alone)
themes=$(cd lib/lucifer/theme && ls | grep -v '^current$')
for t in $themes; do
	echo $t > "$ROOT/$T/theme.$t"
	home=home-$t
	mkdir -p "$ROOT/$T/$home"
	boot themed-$t "phase=themed; theme=$t; x=$X; y=$Y; bind /$T/theme.$t /lib/lucifer/theme/current;"
done
home=home
boot again 'phase=again;'
cp "$ROOT/$T/home/.infernode/usr/$(id -un)/lib/interface" "$ROOT/$T/kept" 2>/dev/null || :
boot skip 'phase=which; skiplogon=1;'
boot override 'phase=which; skiplogon=1; interface=Desktop;'
boot phone 'phase=which; skiplogon=1; interface=Desktop; infmobile=1;'
boot phonekbd 'phase=which; skiplogon=1; infmobile=1; echo kbd attach kb1 Test Keyboard > /dev/consctl;'
boot oldname 'phase=which; skiplogon=1; interface=Lucia;'

# a password, in a home where none was set
home=home3
mkdir -p "$ROOT/$T/$home"
boot setpw 'phase=setpw;'
boot unlock 'phase=unlock;'
boot retry 'phase=retry;'

# at the Pi's panel, the keyboard on the screen shown; a home where
# nothing was chosen yet
TW=800
TH=480
home=home2
mkdir -p "$ROOT/$T/$home"
boot shown 'phase=shown; osk=on;' ${TW}x$TH
set -- $(findpicker shown $TW $TH)
[ "$1" != none ] && [ $# = 5 ] || { echo "FAIL: no picker found above the keyboard"; exit 1; }
TX=$1 TY=$2 TY0=$3 TY1=$4 TFY=$5
KH=$(sed -n 's/^height //p' "$ROOT/$T/status.shown")
[ "$(sed -n 's/^state //p' "$ROOT/$T/status.shown")" = shown ] && [ "$TY1" -lt $((TH - ${KH:-0})) ]
check $? "a touch shows the keyboard (a strip of ${KH:-0}) and the picker above it (row $TY0-$TY1)"
boot touch "phase=touch; osk=on; x=$TX; y=$TY;" ${TW}x$TH
[ "$(sed -n 's/^state //p' "$ROOT/$T/status.keyed")" = shown ]
check $? 'the keyboard still shown after the picker and its keys are touched'

# the checks: each says what it found, and one failing does not stop
# the rest
set +e

python3 - "$ROOT" "$T" "$W" "$PY0" "$PY1" "$FY" <<'PY' || failed=1
import sys, os
root, T, W, y0, y1, fy = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6])
sys.path.insert(0, os.path.join(root, 'tools'))
import p9img2png as P
d = os.path.join(root, T)
im = {s: P.load(os.path.join(d, s + '.img')) for s in ('look', 'start', 'click', 'typed', 'up', 'down', 'again')}
failed = 0
def check(ok, msg):
    global failed
    print(('PASS: ' if ok else 'FAIL: ') + msg)
    if not ok: failed = 1
def band(i, a, b):
    return [i.px(x, y) for y in range(a, b) for x in range(0, W)]
def same(a, b, ya, yb):
    return band(im[a], ya, yb) == band(im[b], ya, yb)
pick = (y0 - 4, y1 + 4)
field = (fy - 4, fy + 24)
check(same('look', 'start', *pick), 'the picker shows the same each boot')
check(not same('start', 'click', *pick), 'a click on Desktop chooses it')
check(same('click', 'typed', *pick) and not same('click', 'typed', *field),
      'keys typed after the click go to the password field')
check(same('start', 'up', *pick), 'up chooses the interface before it (Assistant)')
check(same('click', 'down', *pick), 'down chooses the one after (Desktop)')
check(same('down', 'again', *pick), 'the next login screen has Desktop chosen')
about = (y1 + 6, y1 + 40)
check(band(im['start'], *about) != [im['start'].px(4, 4)] * (W * (about[1] - about[0]))
      and not same('start', 'click', *about) and same('start', 'up', *about) and same('click', 'down', *about),
      'under the picker a line says what the interface chosen is, and changes with the choice')
sys.exit(failed)
PY

python3 - "$ROOT" "$T" "$W" "$PY1" $themes <<'PY' || failed=1
import sys, os
root, T, W, y1, themes = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5:]
sys.path.insert(0, os.path.join(root, 'tools'))
import p9img2png as P
d = os.path.join(root, T)
def lum(p):	# p as px gives it: RRGGBB in hex
    v = [int(p[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    c = [x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in v]
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
def ratio(a, b):
    a, b = sorted((lum(a), lum(b)))
    return (b + 0.05) / (a + 0.05)
failed = 0
for t in themes:
    worst = None
    for s in ('start', 'click'):
        im = P.load(os.path.join(d, 'themed-%s-%s.img' % (t, s)))
        bg = im.px(4, 4)
        # the text's own colour: the pixel of the line furthest from the background
        ink = [im.px(x, y) for y in range(y1 + 6, y1 + 40) for x in range(W) if im.px(x, y) != bg]
        r = max((ratio(p, bg) for p in ink), default=0)
        worst = r if worst is None else min(worst, r)
    ok = worst >= 4.5
    print(('PASS: ' if ok else 'FAIL: ') + 'in %s the line under the picker is %.1f:1 against the background' % (t, worst))
    if not ok: failed = 1
sys.exit(failed)
PY

python3 - "$ROOT" "$T" "$TW" "$TY0" "$TY1" "$TFY" <<'PY' || failed=1
import sys, os
root, T, W, y0, y1, fy = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6])
sys.path.insert(0, os.path.join(root, 'tools'))
import p9img2png as P
d = os.path.join(root, T)
im = {s: P.load(os.path.join(d, s + '.img')) for s in ('shown', 'tapped', 'keyed')}
failed = 0
def check(ok, msg):
    global failed
    print(('PASS: ' if ok else 'FAIL: ') + msg)
    if not ok: failed = 1
def band(i, a, b):
    return [i.px(x, y) for y in range(a, b) for x in range(0, W)]
def same(a, b, ya, yb):
    return band(im[a], ya, yb) == band(im[b], ya, yb)
pick = (y0 - 4, y1 + 4)
field = (fy - 4, fy + 24)
check(not same('shown', 'tapped', *pick), 'a touch on Desktop, the keyboard shown, chooses it')
check(same('tapped', 'keyed', *pick) and not same('tapped', 'keyed', *field),
      'a word tapped on the keyboard after it goes to the password field')
sys.exit(failed)
PY

has pick 'boot: interface Desktop'; check $? 'skipped at the screen, the boot starts the interface chosen'
has pick '^R windows 1$'; check $? 'the Desktop is wm/wm with a shell window'
has pick '^R windows 2$'; check $? 'a file plumbed on the Desktop opens in a window of its own'
[ "$(cat "$ROOT/$T/kept" 2>/dev/null)" = Desktop ]; check $? 'the choice is kept in lib/interface of the user'"'"'s home'
has skip '^R started Assistant$'; check $? 'with $skiplogon the boot starts Assistant, whatever was chosen'
has override '^R started Desktop$'; check $? '$interface starts the interface it names'
has phone '^R started Desktop$'; check $? 'a phone ($infmobile) asked for the Desktop starts it (its keyboard and mouse attached, the phone the screen)'
has phonekbd '^R started Assistant$'; check $? 'a phone with a keyboard attached and $skiplogon starts Assistant (the Desktop comes first in its offer; the iOS Simulator, the Mac'"'"'s keyboard attached, started it and CI waited for Lucifer)'
has skip '^R osk no$'; check $? 'a hosted boot starts no keyboard on the screen ($osk unset: a hosted desktop has a keyboard)'
has phone '^R osk yes$'; check $? 'a phone starts the keyboard on the screen'
has setpw 'boot: logged in' && has setpw 'boot: interface Desktop' && [ "$(grep '^R key' "$ROOT/$T/setpw.log" | tr '\n' ' ')" = 'R key no R key yes ' ]
check $? 'a password set on the first boot logs in to the Desktop, and a key added there is in factotum'
has unlock 'logon: loaded 1 keys from secstore' && has unlock 'boot: interface Assistant' && has unlock '^R key yes$'
check $? 'the next boot, Assistant chosen, unlocks with the password and has the key back from secstore'
[ "$(sed -n '/^R_WAITING/{n;p;}' "$ROOT/$T/retry.log")" = 'R key no' ] && has retry 'boot: logged in' && [ "$(grep '^R key' "$ROOT/$T/retry.log" | tail -1)" = 'R key yes' ]
check $? 'a wrong password is refused (factotum empty while the screen waits), the right one after it taken'
has oldname 'boot: interface Assistant' && has oldname '^R started Assistant$'
check $? 'Lucia, the old name kept in a file or set in $interface, starts Assistant'
for b in pick again skip override phone phonekbd oldname shown touch setpw unlock retry; do
	if grep -q 'R timeout' "$ROOT/$T/$b.log"; then
		echo "FAIL: the $b boot timed out: $(grep 'R timeout' "$ROOT/$T/$b.log")"
		failed=1
	fi
done
exit $failed
