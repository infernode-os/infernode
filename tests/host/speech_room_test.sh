#!/bin/sh
#
# speech_room_test.sh — a talk that ends at the talker's pause, in a room
# with other voices, with voices and not tones; and what speech(4) gives
# an engine to say for an answer as an agent writes one.
#
# These are the faults that were found on two phones in a room, each of
# which cost a build, an install and a walk to find (hellaphone,
# rig/results/NOTES.md, 2026-12-12 and 13): the room's talk sent as a
# command; a question shut out by a moment of noise; a fix for the one
# that ran on into the other voice after the question (it passed every
# test made of tones: a tone is steady and a voice is not).  Here the
# talker and the other voice are the emulator's own flite voices saying
# sentences, mixed at the levels that were tried, put to speech(4)
# through the fake microphone, and the fake engine says how much sound
# it was given.
#
# Skipped where the emulator has no flite.  Usage: tests/host/speech_room_test.sh [emu]
#
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
EMU=${1:-$ROOT/Linux/amd64/bin/emu}
[ -x "$EMU" ] || EMU=$ROOT/emu/Linux/o.emu
[ -x "$EMU" ] || { echo "SKIP: no emulator"; exit 77; }
[ -f "$ROOT/dis/veltro/speech9p.dis" ] && [ -f "$ROOT/tests/speechfake.dis" ] || { echo "SKIP: speech9p or tests/speechfake.dis not built"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }
T=tmp/speech_room_test.$$
mkdir -p "$ROOT/$T"
trap '[ -n "${KEEP:-}" ] || rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
run() {	# seconds, script and its arguments
	secs=$1; shift
	INFERNODE_AUDIO_FAKE=1 SDL_VIDEODRIVER=dummy timeout "$secs" "$EMU" -c1 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T /tmp; run $*" </dev/null >>"$T/log" 2>&1 || true
}
failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }
num() { sed -n "s/^$2 //p" "$T/$1" 2>/dev/null | head -1; }

: > "$T/script"
run 60 /tests/speech/room.sh voices
if ! grep -q '^tts flite' "$T/voices.tts" 2>/dev/null || [ ! -s "$T/talker.raw" ] || [ ! -s "$T/other.raw" ]; then
	echo "SKIP: the room's voices (this emulator has no flite)"
else
	# the rooms: (when the talker begins, the other voice's level against the talker's and when it sounds)
	python3 -I - "$T" <<'PY' > "$T/talker.ms"
import sys, struct, math
T = sys.argv[1]
def load(name):
    d = open(T + '/' + name, 'rb').read()
    return list(struct.unpack('<%dh' % (len(d) // 2), d[:len(d) // 2 * 2]))
def trim(x):	# the voice without the silence flite puts round it
    loud = [i for i, v in enumerate(x) if abs(v) > 500]
    return x[loud[0]:loud[-1] + 1]
def rms(x):
    return math.sqrt(sum(v * v for v in x) / len(x))
talker, other, short = trim(load('talker.raw')), trim(load('other.raw')), trim(load('short.raw'))
k = 9000.0 / max(abs(v) for v in talker)
talker = [v * k for v in talker]
short = [v * k for v in short]
g = rms(talker) / rms(other)
other = [v * g for v in other]	# as loud as the talker, before its level is set
R = 16000
def room(name, start, level, frm, to, blip=0, talker=talker):
    n = int(R * 10)
    out = [0.0] * n
    for i, v in enumerate(talker):
        if int(start * R) + i < n: out[int(start * R) + i] += v
    for i in range(int(frm * R), min(n, int(to * R))):
        out[i] += other[(i - int(frm * R)) % len(other)] * level
    for i in range(int(blip * R)):
        out[i] += other[i % len(other)] * 2.0
    with open(T + '/room.' + name + '.raw', 'wb') as f:
        for v in out:
            s = struct.pack('<hh', *(2 * [max(-32768, min(32767, int(v)))]))
            f.write(s * 3)	# the microphone is 48 kHz, two channels
room('quiet',   0.5, 0.0, 0, 0)
room('trail14', 0.5, 0.2, 0.5, 9.5)		# another voice 14 dB under, under the talker and on after them
room('trail8',  0.5, 0.4, 0.5, 9.5)		# 8 dB under
room('lead14',  2.5, 0.2, 0.0, 9.5)		# the room talking when the microphone opens, the talker over it
room('lead8',   2.5, 0.4, 0.0, 9.5)
room('blip',    1.2, 0.0, 0, 0, blip=0.3)	# a moment of someone louder as the microphone opens, then the talker
# a question of four short words, said as the microphone opens (the first
# 0.3 s are not judged), another voice going on after it: few chunks of
# it are loud, and the talker's level must still be theirs
room('short14', 0.2, 0.2, 0.2, 9.5, talker=short)
room('short8',  0.2, 0.4, 0.2, 9.5, talker=short)
# the same question in a room quiet while it is said (so the quiet inside
# and between its words is quiet), the other voice beginning 0.3 s after it
e = 0.5 + len(short) / R + 0.3
room('after14', 0.5, 0.2, e, 9.5, talker=short)
room('after8',  0.5, 0.4, e, 9.5, talker=short)
print(int(len(talker) * 1000 / R), int(len(short) * 1000 / R))
PY
	set -- $(cat "$T/talker.ms"); ms=$1; sms=$2
	for c in quiet trail14 trail8 lead14 lead8 blip short14 short8 after14 after8; do run 40 /tests/speech/pause.sh $c; done
	check() {	# case, the least the engine must be given, the most, what it shows
		h=$(num pause.$1 heard)
		grep -q '^talk off' "$T/pause.$1.at9" 2>/dev/null && [ "${h:-0}" -ge "$2" ] && [ "${h:-0}" -le "$3" ] &&
			pass "$4 (the engine given ${h} ms; the question is ${ms} ms)" ||
			fail "$4: the engine given ${h:-nothing} ms, wanted $2 to $3; talk at 9 s: $(cat "$T/pause.$1.at9" 2>/dev/null)"
	}
	check quiet   $((ms + 300)) $((ms + 1300)) "a quiet room: the question and its pause"
	check trail14 $((ms + 300)) $((ms + 1300)) "another voice 14 dB under, talking on: the question, not what follows"
	check trail8  $((ms + 300)) $((ms + 1300)) "another voice 8 dB under, talking on: the question, not what follows"
	check lead14  $((ms + 300)) $((ms + 1500)) "the room talking first, 14 dB under: begun again at the talker, and ended after them"
	check lead8   $((ms + 300)) $((ms + 1500)) "the room talking first, 8 dB under: begun again at the talker, and ended after them"
	check blip    $((ms + 900)) $((ms + 2300)) "a moment of someone louder as the microphone opens: the talker after it is heard whole"
	# keep: the talk's microphone as it came, 16 kHz mono, until the pause closed it (the question's start, its length, 1.2 s)
	kb=$(wc -c < "$T/kept.raw" 2>/dev/null || echo 0)
	grep -q '^keep /tmp/kept.raw' "$T/kept.ctl" 2>/dev/null && [ ! -s "$T/kept.off" ] && [ "$kb" -ge $(( (ms + 1200) * 32 )) ] && [ "$kb" -le $(( (ms + 2700) * 32 )) ] &&
		pass "keep: the talk's microphone kept in the file named (${kb} bytes), ctl saying so, and no more after keep off" ||
		fail "keep: ${kb} bytes kept, ctl: $(cat "$T/kept.ctl" 2>/dev/null), after off: $(cat "$T/kept.off" 2>/dev/null)"
	ms=$sms
	check short14 $((ms + 150)) $((ms + 1300)) "a short question as the microphone opens, another voice 14 dB under going on: the question, not what follows"
	check after14 $((ms + 450)) $((ms + 1700)) "a short question in quiet, another voice 14 dB under beginning 0.3 s after it: the question, not what follows"
	check after8  $((ms + 450)) $((ms + 1700)) "a short question in quiet, another voice 8 dB under beginning 0.3 s after it: the question, not what follows"
	check short8  $((ms + 150)) $((ms + 1300)) "a short question as the microphone opens, another voice 8 dB under going on: the question, not what follows"
fi

run 40 /tests/speech/room.sh pieces
want='said Your calendar is empty today | (the 13th of December 2026). | Lunch costs 5 pounds 50 at noon, and it is 21 degrees Celsius outside. | See example.com for more.'
[ "$(cat "$T/pieces" 2>/dev/null)" = "$want" ] &&
	pass "an answer as an agent writes it, as the engine is given it: begun at its parenthesis, a sentence at a time, the date, the money, the degrees and the address as said, no marks" ||
	fail "what the engine was given to say: $(cat "$T/pieces" 2>/dev/null)"

exit $failed
