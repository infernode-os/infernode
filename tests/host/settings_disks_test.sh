#!/bin/sh
#
# settings_disks_test.sh — wm/settings's Disks panel under wm/wm, driven
# by the pointer and keyboard through tests/wm/disks.sh: the user's
# encrypted volumes (volumes(8)), a client of lib/sh/volumes and
# disk/crypt.
#
#  - the panel comes up on a listed volume, with the host's answer
#    about its own disk and the volume's keys;
#  - a recovery key added, by one of the volume's recovery keys typed
#    into the panel: the new key shown alone and whole until dismissed,
#    and it opens the volume;
#  - "At login" kept and not kept (the key in factotum and out of it);
#  - a wrong recovery key changes nothing, and Settings says why;
#  - the key taken away again;
#  - a password's slot added, by a recovery key and the password typed
#    into the panel, which then opens the volume; one under 8
#    characters adds nothing;
#  - a new volume made of an empty file, listed, with gefs on it and two
#    keys, its recovery keys shown and one of them opening it;
#  - the second volume chosen in the list and unlisted, the volume
#    itself as it was;
#  - no recovery key typed is left on the screen or in the log.
#
# The clicks are at the places the panel puts its controls in a 560 by
# 440 window; shots are kept in $T when a step fails.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/settings.dis dis/scap.dis dis/disk/crypt.dis dis/disk/gefs.dis dis/auth/factotum.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/settings_disks_test.$$
LOG="$ROOT/$T/log"
cd "$ROOT"
rm -rf "$T"; mkdir -p "$T"
truncate -s 200M "$T/a.img" "$T/n.img"
failed=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; failed=1; }
line() { grep "^R $1\( \|\$\)" "$LOG" | head -1 | cut -d' ' -f3-; }
is() { if [ "$(line "$1")" = "$2" ]; then pass "$3"; else fail "$3 ($1: $(line "$1"), wanted $2)"; fi; }

cat > "$T/steps.sh" <<'EOF'
shot d0
# a recovery key added, by the first recovery key
click 478 257
type spare
click 410 231
type `{sed 1q /tmp/akeys}
click 372 128
sleep 4
shot d1
check slots1 disk/crypt ls /tmp/a.img '|' grep '''^slot''' '|' wc -l
check spare disk/crypt ls /tmp/a.img '|' grep '''^slot spare recovery''' '|' wc -l
# its page is dismissed
click 255 185
shot d1b
# opened at login from now on, and not again
click 410 231
type `{sed 1q /tmp/akeys}
click 238 128
sleep 4
check kept1 disk/crypt ls /tmp/a.img '|' grep kept
click 238 128
sleep 3
check kept2 disk/crypt ls /tmp/a.img '|' grep kept
# a wrong recovery key changes nothing
click 478 257
type other
click 410 231
type 0000-1111
click 372 128
sleep 3
shot d3
check slots2 disk/crypt ls /tmp/a.img '|' grep '''^slot''' '|' wc -l
# the key taken away again
click 478 257
type spare
click 410 231
type `{sed 1q /tmp/akeys}
click 228 164
sleep 4
check slots3 disk/crypt ls /tmp/a.img '|' grep '''^slot''' '|' wc -l
# a password's slot, by a recovery key: the key first, the password after
click 478 257
type word
click 410 231
type `{sed 1q /tmp/akeys}
click 495 283
type correct-horse-9
click 408 164
sleep 6
shot d3b
check slots4 disk/crypt ls /tmp/a.img '|' grep '''^slot word password''' '|' wc -l
check pwopens echo correct-horse-9 '|' disk/crypt keep -P /tmp/a.img '>[2=1];' disk/crypt ls /tmp/a.img '|' grep kept
check pwforget disk/crypt forget /tmp/a.img '>[2=1];' disk/crypt ls /tmp/a.img '|' grep kept
# one too short is refused before anything is asked of the volume
click 478 257
type short
click 495 283
type abc
click 408 164
sleep 2
check slots5 disk/crypt ls /tmp/a.img '|' grep '''^slot''' '|' wc -l
# a new volume
click 460 305
type /tmp/n.img
click 454 331
type /tmp/mn
click 272 363
sleep 12
shot d4
check list1 sh -n /lib/sh/volumes '|' wc -l
check newvol disk/crypt ls /tmp/n.img '|' grep '''^slot''' '|' wc -l
check newfs sh -n /lib/sh/volumes '|' grep n.img
click 255 255
shot d5
# the second volume chosen and unlisted
click 300 104
click 316 200
sleep 3
check list2 sh -n /lib/sh/volumes
check still disk/crypt ls /tmp/n.img '|' grep '''^slot''' '|' wc -l
EOF

INFERNODE_HOSTCRYPT_FAKE="on LUKS" SDL_VIDEODRIVER=dummy with_timeout 300 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "bind -c /$T /tmp; wm/wm sh /tests/wm/disks.sh" </dev/null >"$LOG" 2>&1 || true

grep -q '^R done' "$LOG" && pass "the driver finished" || fail "the driver did not finish"
[ "$(line alive)" -ge 1 ] 2>/dev/null && pass "Settings still running" || fail "Settings not running: $(line alive)"
is open "0 0 0 568 448" "the panel's window is up"
is slots1 3 "a recovery key added from the panel, by a recovery key typed there"
is spare 1 "under the name given"
is kept1 "kept yes" "At login: the volume's key kept"
is kept2 "kept no" "and not kept again"
is slots2 3 "a wrong recovery key changes nothing"
is slots3 2 "the key taken away"
is slots4 1 "a password's slot added from the panel"
is pwopens "kept yes" "and the password typed there opens the volume"
is pwforget "kept no" "(its key forgotten again)"
is slots5 3 "a password under 8 characters adds nothing"
is list1 2 "a new volume made and listed"
is newvol 2 "with two recovery keys"
is newfs "/tmp/n.img /tmp/mn gefs locked notkept" "and gefs on it"
is list2 "/tmp/a.img /tmp/ma gefs locked notkept" "the second volume chosen in the list and unlisted"
is still 2 "the volume itself as it was"
if grep -q 'correct-horse' "$LOG"; then fail "the password is in the log"; else pass "the password is not in the log"; fi
if grep -q -E '([0-9a-f]{4}-){16}[0-9a-f]{4}' "$LOG"; then fail "a recovery key is in the log"; else pass "no recovery key in the log"; fi

# the shots: what is on the screen
python3 - "$ROOT/tools" "$ROOT/$T" <<'EOF' || failed=1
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
# the key's page: two lines of key where the volumes list was, and no controls below its button
check("a new key is shown alone: its two lines", ink('d1', (175, 50, 560, 92)) > 600)
check("and nothing of the panel under its button", ink('d1', (180, 215, 540, 430)) == 0)
check("dismissed, the panel is back", ink('d1b', (170, 200, 560, 400)) > 600)
# a wrong key: Settings says why, at the foot
check("a wrong recovery key is answered in the panel", ink('d3', (175, 382, 560, 420)) > 100)
check("the new volume's keys are shown: four lines", ink('d4', (175, 50, 560, 150)) > 1200)
check("dismissed, two volumes are listed", ink('d5', (175, 92, 560, 112)) > 100)
sys.exit(0 if ok else 1)
EOF
if [ "$failed" = 0 ]; then rm -rf "$ROOT/$T"; else echo "--- $LOG"; grep -v '^R ' "$LOG" | tail -5; fi
exit $failed
