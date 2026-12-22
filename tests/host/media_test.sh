#!/bin/sh
#
# media_test.sh — media(3), the host's volume and media keys, over the
# stub's fake (emu/port/mediabridge-stub.c): with none, every file
# refused with the reason; with one, a volume set, changed, held to 0 and
# 100, muted and back; what is not a volume refused and nothing changed,
# of two lines neither; the keys, and what is not a key.
#
. "$(dirname "$0")/common.sh"
set -u
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
T=tmp/media_test.$$
D="$ROOT/$T"
mkdir -p "$D/none" "$D/fake"
trap 'rm -rf "$D"' EXIT
cd "$ROOT"
(unset INFERNODE_MEDIA_FAKE
with_timeout 30 "$EMU" -r"$ROOT" /dis/sh.dis /tests/media/drive.sh "/$T/none" </dev/null >"$D/none/log" 2>&1) || true &
(export INFERNODE_MEDIA_FAKE=40
with_timeout 30 "$EMU" -r"$ROOT" /dis/sh.dis /tests/media/drive.sh "/$T/fake" </dev/null >"$D/fake/log" 2>&1) || true &
wait
failed=0
f() { cat "$D/$1" 2>/dev/null | tr '\n' ' '; }
is() { if [ "$(f "$1")" = "$2" ]; then echo "PASS: $3"; else echo "FAIL: $3: $1: '$(f "$1")'"; failed=1; fi; }
has() { if f "$1" | grep -q -- "$2"; then echo "PASS: $3"; else echo "FAIL: $3: $1: '$(f "$1")'"; failed=1; fi; }
for r in none fake; do
	grep -q '^R done' "$D/$r/log" || { echo "FAIL: the $r driver did not finish"; tail -20 "$D/$r/log"; exit 1; }
done
is none/ls '#Ω/ctl #Ω/playing #Ω/volume ' "its files"
has none/err.start 'no media control on this host' "none: a read refused, saying why"
has none/err.set 'no media control on this host' "none: a write refused, saying why"
is fake/start 'media 40 ring 50 alarm 60 ' "the volumes"
is fake/set 'media 20 ring 50 alarm 60 ' "set"
is fake/up 'media 30 ring 50 alarm 60 ' "louder"
is fake/down 'media 25 ring 50 alarm 60 ' "quieter"
is fake/top 'media 100 ring 50 alarm 60 ' "no louder than 100"
is fake/mute 'media 0 ring 50 alarm 60 ' "muted"
is fake/unmute 'media 100 ring 50 alarm 60 ' "and back"
is fake/ring 'media 100 ring 10 alarm 60 ' "another stream"
is fake/zero 'media 0 ring 10 alarm 60 ' "0"
for t in over word bare signs; do has fake/err.$t 'usage: stream' "refused: $t"; done
has fake/err.none 'no such stream' "a stream there is not, refused"
is fake/signs 'media 0 ring 10 alarm 60 ' "and nothing changed"
has fake/err.two 'usage: stream' "two lines, one no good, refused"
is fake/two 'media 0 ring 10 alarm 60 ' "and neither done"
is fake/playing0 'stopped ' "nothing plays"
is fake/playing.play 'playing ' "play"
is fake/playing.pause 'stopped ' "pause"
is fake/playing.next 'playing ' "next"
is fake/playing.stop 'stopped ' "stop"
has fake/err.bogus 'usage: play' "a key there is not, refused"
[ $failed = 0 ] && echo "media_test: PASS"
exit $failed
