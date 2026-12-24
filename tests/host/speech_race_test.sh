#!/bin/sh
#
# tests/host/speech_race_test.sh
#
# speech(3)'s tts file (#W/tts, emu/port/devspeech.c) read and written
# through one open file by several Progs at once: runs
# tests/speech_race.b in an emulator of its own (what it is for can end
# the emulator), with the device's fake synthesiser
# ($INFERNODE_SPEECH_FAKE: a tone, 100 ms for each byte written),
# under -c0 and -c1.
#  - the fake: a write's sound read to its end, the next write's from
#    its start
#  - one Prog writing a long text and then none, again and again, while
#    four read: every byte read is the sound's and the file answers
#    after.  A write freed the sound and put the next in its place with
#    no lock a read took, so a read copied from the freed block or past
#    the end of a shorter one: the emulator's heap, or a fault
#  - by the source: the read of tts copies under the Said's lock, and
#    nothing but setsaid, under that lock, changes or frees its sound
# SPEECH_RACE_EMU for another emulator (tools/sanemu's).
#
# Skips (exit 77) when there is no emulator, the program is not built,
# or the emulator has no #W.
#
. "$(dirname "$0")/common.sh"

EMU=${SPEECH_RACE_EMU:-$EMU}
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/speech_race.dis" ] || { echo "SKIP: dis/tests/speech_race.dis not built"; exit 77; }

TIMEOUT=${TIMEOUT:-120}
rc=0

src=$ROOT/emu/port/devspeech.c
body=$(awk '/^speechread\(/{f=1} f&&/case Qtts:/{d=1} d&&/^	case Q|^}/&&!/case Qtts:/{exit} d{print}' "$src")
if [ -z "$body" ]; then
	echo "FAIL: by the source: speechread's Qtts case not found"; rc=1
elif echo "$body" | awk '/qlock\(&s->l\)/{l=1} /memmove/{if(!l) bad=1; m=1} /qunlock\(&s->l\)/{if(!m) bad=1; u=1} END{exit !(l && m && u && !bad)}'; then
	echo "PASS: by the source: the read of tts copies under the Said's lock"
else
	echo "FAIL: by the source: the read of tts does not copy between qlock(&s->l) and qunlock(&s->l)"; rc=1
fi
# s->pcm is assigned and freed in setsaid alone (and freed at close)
n=$(awk '/^setsaid\(/{f=1} /^speechclose\(/{f=1} f&&/^}/{f=0} !f' "$src" | grep -c 's->pcm *=[^=]\|free(s->pcm)\|s->n *=[^=]' || true)
if [ "$n" -eq 0 ] && grep -q '^setsaid(' "$src"; then
	echo "PASS: by the source: a tts file's sound is replaced in setsaid alone, under its lock"
else
	echo "FAIL: by the source: $n places outside setsaid change or free a tts file's sound"; rc=1
fi

INFERNODE_SPEECH_FAKE=1
export INFERNODE_SPEECH_FAKE
for mode in -c0 -c1; do
	out=$(with_timeout "$TIMEOUT" "$EMU" $mode -r"$ROOT" /dis/sh.dis -c "/dis/tests/speech_race.dis -v; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	if echo "$out" | grep -q '^SKIP: no #W'; then
		echo "SKIP: this emulator has no #W"
		exit 77
	fi
	if echo "$out" | grep -q '^SKIP: no fake'; then
		echo "FAIL: $mode: the emulator has #W and no fake synthesiser"
		rc=1
		continue
	fi
	if echo "$out" | grep -q "^PASS$" && ! echo "$out" | grep -q -- '--- FAIL\|SEGV: addr=\|BUS: addr=\|panic:\|Broken:\|vmwatchdog:\|ERROR: AddressSanitizer'; then
		echo "PASS: $mode: tts read beside its writes: only the sound read, the emulator goes on ($(echo "$out" | grep -o "[0-9][0-9]* writes beside [0-9]* reads" | head -1))"
	else
		echo "FAIL: $mode: tts read beside its writes:"
		echo "$out" | grep -v 'sdl3\|caller in\|^$' | tail -25
		rc=1
	fi
done
exit $rc
