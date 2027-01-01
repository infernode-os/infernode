#!/bin/sh
#
# charon_frames_test.sh — a page's frames as pages of their own
# (docs/CHARON-FRAMES.md, stage 1; appl/lib/web/frames.b), in a browser
# session driven as Charon's window drives one (tests/charon_frames.b),
# against two sites on the loopback: 127.0.0.1 and localhost, each its
# own origin and its own site.  A frame shown, clicked in, gone back
# from, scrolled, made narrower and closed with its page; links that
# name a frame or the window, and a sandbox that does not let them;
# X-Frame-Options and frame-ancestors; a form in a frame under the
# window's approval gate; another site's frame given no cookies, by a
# redirection either; sixteen frames at most, the rest pictures, three
# deep; a script that sends, adds and removes frames, and none run in
# one with framescripts off; and, with it same (as shipped), those
# of a frame of the page's own origin run in the page's engine under a
# global of their own, and nobody else's (run.html); whose may not, and
# what those that run are held to (guard.html, gated.html): a policy of
# the frame's own or the page's, each sandbox, another site's frame and
# one of ours in it, one that leaves before its scripts are done, the
# approval gate, scripts off, a script that never ends.  Skipped without
# python3.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "charon_frames_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "charon_frames_test: SKIP (no python3)"; exit 77; }
[ -f dis/tests/charon_frames.dis ] || { echo "charon_frames_test: SKIP (tests not built)"; exit 77; }

d=$(mktemp -d "${TMPDIR:-/tmp}/frames.XXXXXX")
trap 'kill $srv 2>/dev/null; rm -rf "$d"' EXIT
python3 tests/host/charon_frames/site.py >"$d/port" 2>"$d/log" &
srv=$!
i=0
while [ ! -s "$d/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
port=$(cat "$d/port")
[ -n "$port" ] || { echo "FAIL: the server did not start"; exit 1; }

out=$(SDL_VIDEODRIVER=dummy with_timeout 400 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" /dis/sh.dis -c \
	"bind -a '#I' /net; ndb/cs; webfs /mnt/web; /dis/tests/charon_frames.dis http://127.0.0.1:$port http://localhost:$port; echo halt > '#c/sysctl'" 2>&1)
echo "$out" | grep -E '^(PASS|FAIL)'
if echo "$out" | grep -q '^DONE' && ! echo "$out" | grep -qE '^FAIL|[Bb]roken|array bounds|dereference'; then
	echo "ALL PASS"
	exit 0
fi
echo "$out" | grep -vE '^PASS' | tail -20 | sed 's/^/    /'
exit 1
