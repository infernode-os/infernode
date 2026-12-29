#!/bin/sh
#
# settings_updates_test.sh — wm/settings's Updates panel (dist(8)), under wm/wm,
# driven by tests/wm/updates.sh: a machine that is not set up given a code, the
# line as it was mailed pasted, half of one and a wrong one refused and said;
# one that is set up shown as dist's status has it, paused and resumed, the
# watcher told to look; a watcher that never answers leaving the window working.
# Where the buttons are is for -g1000x800 and Tk's Go face.
#
. "$(dirname "$0")/common.sh"
[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
if ! nm "$EMU" 2>/dev/null | grep -q sdl3_mainloop; then echo "SKIP: $EMU is a headless build and has no display"; exit 77; fi
T=tmp/settings_updates_test.$$
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT" || exit 1
rc=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; tail -n 12 "$T/$k/log"; rc=1; }
is() { what=$1; shift; if "$@"; then pass "$what"; else fail "$what"; fi; }
run() {
	SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -pheap=256m -pimage=256m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T/$1 /tmp; wm/wm sh /tests/wm/updates.sh $1" </dev/null >"$T/$1/log" 2>&1
}
said() { grep -qxF -- "R $1" "$T/$k/log"; }
# do two shots differ in the panel (not the list, nor the entry's caret)?
differ() { python3 -I - "$T/$k/$1.img" "$T/$k/$2.img" <<'PY'
import sys
sys.path.insert(0, 'tools')
import p9img2png
a, b = [p9img2png.load(f) for f in sys.argv[1:]]
sys.exit(a.rgb == b.rgb)
PY
}
mkdir -p "$T/new" "$T/on" "$T/stuck"
cat > "$T/new/steps.sh" <<'M'
click 300 85; type tcp!h!1; click 275 117; shot half
click 500 85; type ' bad-code'; click 275 117; sleep 2; shot bad
echo '	sh /lib/sh/enrol tcp!h!1 abcd-2345' > /chan/snarf
click 206 117; click 275 117; sleep 3; shot good
M
cat > "$T/on/steps.sh" <<'M'
click 234 158; sleep 3; shot paused
if {ftest -e /tmp/st/paused} {echo R is paused}
click 234 158; sleep 3; shot resumed
if {! ftest -e /tmp/st/paused} {echo R is resumed}
M
cat > "$T/stuck/steps.sh" <<'M'
click 60 280; sleep 1; shot theme
click 60 324; sleep 24; shot told
M
run new & run on & run stuck & wait
for k in new on stuck; do is "$k: Settings still there at the end" grep -q '^R alive [1-9]' "$T/$k/log"; done
k=new
is "half a line: nothing asked, and said" differ new0 half
is "typed, a code that is refused" said "enrol 2 tcp!h!1 bad-code"
is "and why is shown" differ half bad
is "the line as it was mailed, pasted" said "enrol 2 tcp!h!1 abcd-2345"
is "the panel is a machine's that is set up" differ bad good
is "asked twice, no more" [ "$(grep -c '^R enrol' "$T/new/log")" = 2 ]
k=on
is "paused" said "is paused"
is "and shown" differ on0 paused
is "resumed" said "is resumed"
is "the watcher told to look" said "ctl look"
k=stuck
is "a watcher that never answers: the other panels still come" differ stuck0 theme
is "what dist said before that is shown, in time" differ stuck0 told
exit $rc
