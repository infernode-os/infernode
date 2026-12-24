#!/bin/sh
#
# charon_watch_test.sh - a person watching an agent's browser, and taking
# it over, with no code for it: the person's machine lends the browser's
# machine a window (its window manager and draw device, exported to key
# holders), and the browser runs in it by wmimport(1), in its own name
# space, so its session's files are posted as for any Charon and the
# agent drives the same session through them (#1398, piece 4; it was to
# be a `wm/charon -s`).
#
#	viewer:  mount {wmexport} lend/wm; bind /dev/draw lend/dev/draw
#	         listen -k key -a aes_256_gcm tcp!*!port {export lend}
#	browser: mount -k key -C aes_256_gcm tcp!viewer!port /n/viewer
#	         wmimport -d /n/viewer/dev -w /n/viewer/wm wm/charon url
#	agent:   the session at #scharon/fs (exported as charon_remote_test
#	         does), driven by the Veltro charon tool
#
# One emu under SDL's dummy driver plays the three, over the loopback
# with a signer and certificate made for the test, under wm/wm:
#   1. the window is in the viewer's window manager, the page drawn in
#      it, by pixel
#   2. the session gated, the agent's submit with no approval posts
#      nothing
#   3. the agent's navigation shows in the window, by pixel
#   4. a person's click in the window posts the form with no approval
#      (a person's input is theirs, as in any Charon window), and the
#      session's files show where it went
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in wm/wm.dis wm/charon.dis wmimport.dis wmexport.dis listen.dis export.dis \
	auth/createsignerkey.dis auth/mkauthinfo.dis scap.dis tests/toolcall.dis veltro/tools/charon.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

W="$ROOT/tmp/charon_watch_test.$$"
E=/tmp/charon_watch_test.$$
rm -rf "$W"
mkdir -p "$W"
spid=
cleanup() {
	[ -n "$spid" ] && kill "$spid" 2>/dev/null
	[ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT INT TERM
PORT=$(freeport)
HP=$(freeport)
# the charon tool is not sent to a local address: the site has a name
# of the test's own, which a database given to cs makes the loopback's
U="http://testsite:$HP"
echo 'ip=127.0.0.1 sys=testsite' > "$W/ndb"

: > "$W/posts"
python3 "$ROOT/tests/host/charon_gate/site.py" "$HP" "$W/posts" &
spid=$!

cat > "$W/run.sh" <<RUN
load std
ndb/cs -f $E/ndb
user=\`{cat /dev/user}
mkdir -p /usr/\$user/keyring $E/keys
auth/createsignerkey -f $E/keys/signer watch-signer
auth/mkauthinfo -k 'key=$E/keys/signer' \$user $E/keys/default
cp $E/keys/default /usr/\$user/keyring/'tcp!127.0.0.1!$PORT'
# the viewer lends a window
mkdir -p $E/lend/dev $E/lend/wm
bind /dev/draw $E/lend/dev/draw
mount {wmexport} $E/lend/wm
listen -k $E/keys/default -a aes_256_gcm 'tcp!127.0.0.1!$PORT' {export $E/lend} &
sleep 1
# the browser's machine takes it
mkdir -p /n/viewer /mnt/charon
mount -k $E/keys/default -C aes_256_gcm 'tcp!127.0.0.1!$PORT' /n/viewer
wmimport -d /n/viewer/dev -w /n/viewer/wm wm/charon $U/watch > $E/charon.out >[2=1] &
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
# the agent's side
mount -A '#scharon/fs' /mnt/charon
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ~ \`{cat /mnt/charon/status} done} { sleep 1 } }
sleep 1
echo WINS \`{ls $E/lend/wm}
echo TITLE1 \`{cat /mnt/charon/title}
scap $E/one.img
/dis/tests/toolcall.dis /dis/veltro/tools/charon.dis 'submit 1' > $E/submit.out >[2=1]
sleep 1
echo AGENTPOSTS \`{grep '^POST' $E/posts >[2] /dev/null | wc -l}
/dis/tests/toolcall.dis /dis/veltro/tools/charon.dis 'navigate $U/find?q=agent' > /dev/null >[2=1]
sleep 2
echo TITLE2 \`{cat /mnt/charon/title}
scap $E/two.img
/dis/tests/toolcall.dis /dis/veltro/tools/charon.dis 'navigate $U/watch' > /dev/null >[2=1]
sleep 2
echo TITLE3 \`{cat /mnt/charon/title}
# the person clicks the button in the window
echo m 300 150 1 > /dev/pointer
echo m 300 150 0 > /dev/pointer
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ~ \`{cat /mnt/charon/title} posted} { sleep 1 } }
echo TITLE4 \`{cat /mnt/charon/title}
echo WATCH-DONE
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
grep -q '^WATCH-DONE' "$W/log" || { echo "FAIL: the session did not finish"; grep -v fsqid "$W/log" | tail -10; exit 1; }

fail=0
pass() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
val() { sed -n "s/^$1 //p" "$W/log"; }

case " $(val WINS) " in
*"/wm/1 "*) pass "the browser's window is in the viewer's window manager" ;;
*) bad "no window in the viewer's window manager: '$(val WINS)' ($(tr '\n' ' ' < "$W/charon.out" 2>/dev/null))" ;;
esac
[ "$(val TITLE1)" = watch ] && pass "the session's files are the window's page" || bad "title through the files: '$(val TITLE1)'"

# the page's red button, counted on a grid of the screen
red() {
	python3 - "$ROOT/tools" "$1" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from p9img2png import load
im = load(sys.argv[2])
rgb = im.rgb
n = 0
for y in range(0, 600, 6):
    for x in range(0, 800, 6):
        p = (y * 800 + x) * 3
        if rgb[p] > 170 and rgb[p+1] < 40 and rgb[p+2] < 40:
            n += 1
print(n)
PY
}
r1=$(red "$W/one.img"); r2=$(red "$W/two.img")
[ "$r1" -gt 2000 ] && pass "the page is drawn on the viewer's screen ($r1 red cells)" || bad "the page is not drawn on the viewer's screen ($r1 red cells)"

grep -q 'not sent: a post needs the user.s approval' "$W/submit.out" && [ "$(val AGENTPOSTS)" = 0 ] &&
	pass "the agent's submit with no approval posts nothing" ||
	bad "the agent's submit: $(tr '\n' ' ' < "$W/submit.out"); posts then: '$(val AGENTPOSTS)'"

[ "$(val TITLE2)" = found ] && [ "$r2" -lt 100 ] && pass "the agent's navigation is shown in the window ($r2 red cells)" ||
	bad "the agent's navigation: title '$(val TITLE2)', $r2 red cells"
[ "$(val TITLE3)" = watch ] || bad "back to the form: '$(val TITLE3)'"

grep -q '^POST /post by=person' "$W/posts" 2>/dev/null && [ "$(val TITLE4)" = posted ] &&
	pass "a person's click in the window posts with no approval, and the files show it" ||
	bad "the person's click: title '$(val TITLE4)', posts: $(cat "$W/posts" 2>/dev/null)"
[ "$(grep -c '^POST' "$W/posts" 2>/dev/null)" = 1 ] || bad "posts: $(cat "$W/posts" 2>/dev/null)"

[ $fail = 0 ] && echo "charon_watch_test: all passed"
exit $fail
