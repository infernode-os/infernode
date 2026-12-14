#!/bin/sh
#
# tests/host/codec_race_test.sh
#
# codec(3)'s device (#Ψ, emu/port/devcodec.c) used by several Progs at
# once: runs tests/codec_race.b in emulators of its own, since what it is
# for ended the emulator.
#  - with no codec (the stub refuses every encode and decode): readers of
#    data beside refused commands to ctl (each refused command freed the
#    output queue a reader was in: a fault within a second); clones and
#    closes beside opens of status (a status opened on a conversation
#    whose last file had just closed held the slot the next clone was
#    given, and its close ended the new owner's session); a refused
#    command leaving the conversation idle
#  - with the stub's fake ($INFERNODE_CODEC_FAKE: what is written comes
#    out as it went in): three writers waiting for room at once (a
#    "double sleep" panic), one of them killed, `encode h264 3840 2160'
#    taken and a frame through it (it was refused after the conversation
#    was marked started with no buffer: the next write faulted), an
#    access unit past 8 MB refused
#  - by the source: data's reader does not wait for ql, which a writer
#    holds while the hardware decodes (VideoToolbox hands its frames out
#    then: a reader waiting for ql made no room for them, and a write
#    holding several access units lost frames, macOS's codec_test
#    DecodePieces 54 of 60)
# CODEC_RACE_EMU for another emulator (tools/sanemu's), CODEC_RACE_EMUFLAGS
# for its flags (default -c1).
#
# Skips (exit 77) when there is no emulator, the program is not built, or
# the emulator has no #Ψ.  The fake is the stub's: where the host has a
# codec (macOS) the second set skips its tests and the first its two that
# need a refusal.
#
. "$(dirname "$0")/common.sh"

EMU=${CODEC_RACE_EMU:-$EMU}
FLAGS=${CODEC_RACE_EMUFLAGS:--c1}
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/codec_race.dis" ] || { echo "SKIP: dis/tests/codec_race.dis not built"; exit 77; }

TIMEOUT=${TIMEOUT:-120}
rc=0
run() {
	# $1 the program's argument, $2 what passing shows
	out=$(with_timeout "$TIMEOUT" "$EMU" $FLAGS -r"$ROOT" /dis/sh.dis -c "/dis/tests/codec_race.dis -v $1; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	if echo "$out" | grep -q '^SKIP: no #Ψ'; then
		echo "SKIP: this emulator has no #Ψ"
		exit 77
	fi
	if echo "$out" | grep -q "^PASS$" && ! echo "$out" | grep -q -- '--- FAIL\|SEGV: addr=\|BUS: addr=\|panic:\|Broken:\|vmwatchdog:\|ERROR: AddressSanitizer'; then
		echo "$out" | grep -- '^--- SKIP' | sed 's/^--- //'
		echo "PASS: $2"
	else
		echo "FAIL: $2:"
		echo "$out" | grep -v 'sdl3\|caller in\|^$' | tail -25
		rc=1
	fi
}
# codecread's Qdata case, to the case after it
src=$ROOT/emu/port/devcodec.c
body=$(awk '/^codecread\(/{f=1} f&&/case Qdata:/{d=1} d&&/^	case Q|^}/&&!/case Qdata:/{exit} d{print}' "$src")
if [ -z "$body" ]; then
	echo "FAIL: by the source: codecread's Qdata case not found"
	rc=1
elif echo "$body" | grep -q 'qlock('; then
	echo "FAIL: by the source: data's reader takes a qlock (a writer holds ql while frames come out)"
	rc=1
else
	echo "PASS: by the source: data's reader takes no qlock"
fi
unset INFERNODE_CODEC_FAKE
run "" "readers beside refused commands, clones and closes beside opens: the emulator goes on, no slot given twice"
INFERNODE_CODEC_FAKE=1
export INFERNODE_CODEC_FAKE
run fake "clones and closes beside opens; writers wait for room in turn, one killed; a 3840 by 2160 encoder; a long access unit refused"
exit $rc
