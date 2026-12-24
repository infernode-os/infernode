#!/bin/sh
#
# speechcmd_tmp_test.sh -- speechcmd(4) keeps what is said and heard out
# of the host's shared /tmp.  It wrote each utterance's WAV to
# /tmp/infernode-stt-<pid>-<seq>.wav and had macOS's say write
# /tmp/infernode-tts-<pid>.wav: names anyone on the host can make
# first.  A create of a name that is there opens and truncates it,
# through a link too, so another user who made the names read the
# owner's speech from files of their own, or had the owner write a WAV
# over a file of the owner's.
#
# Here those names are made first, for the Inferno process numbers 1 to
# 300, half of them files and half links to a file of the test's; then
# speechcmd runs with stand-ins for whisper-cli, espeak-ng and say
# (tests/speech/tmp.sh), as Linux and as macOS ($emuhost set for it):
#  - no name made first is written, through a link or as a file
#  - the recogniser has each utterance whole, as a WAV on its standard
#    input (-f -), and a hint of two words as one argument
#  - say's file is in a directory made for the call (mktemp -d under
#    $TMPDIR): mode 0700, a name not known before, gone afterwards
#  - the sound said comes back as the synthesiser made it
#  - by the source: speechcmd makes no host file and names none in /tmp
# No espeak-ng, whisper or macOS needed.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/veltro/speechcmd.dis" ] || { echo "SKIP: speechcmd not built"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

T=tmp/speechcmd_tmp_test.$$
D="$ROOT/$T"
mkdir -p "$D/hosttmp"
MADE="$D/made"
: > "$MADE"
cleanup() {
	while read -r n; do rm -f "$n"; done < "$MADE"
	[ -n "${KEEP:-}" ] || rm -rf "$D"
}
trap cleanup EXIT
cd "$ROOT"

failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }

src=appl/veltro/speechcmd.b
if grep -v '^[ 	]*#' "$src" | grep -q '#U\*\|"/tmp/'; then
	fail "by the source: speechcmd names a host file or a name in /tmp: $(grep -v '^[ 	]*#' "$src" | grep -n '#U\*\|"/tmp/' | head -3)"
else
	pass "by the source: speechcmd makes no host file and names none in /tmp"
fi

# five seconds of an utterance (16 kHz mono), and what the synthesisers give
python3 -I - "$D" <<'PY'
import sys, struct, math
D = sys.argv[1]
with open(D + '/utter.raw', 'wb') as f:
    f.write(b''.join(struct.pack('<h', int(6000 * math.sin(2 * math.pi * 300 * i / 16000))) for i in range(16000 * 5)))
pcm = b''.join(struct.pack('<h', int(5000 * math.sin(2 * math.pi * 440 * i / 22050))) for i in range(22050 // 2))
open(D + '/say.pcm', 'wb').write(pcm)
open(D + '/say.wav', 'wb').write(b'RIFF' + struct.pack('<I', 36 + len(pcm)) + b'WAVEfmt ' +
    struct.pack('<IHHIIHH', 16, 1, 1, 22050, 44100, 2, 16) + b'data' + struct.pack('<I', len(pcm)) + pcm)
PY

# whisper-cli: the bytes of the WAV it was given (a file's, or its
# standard input's for -f -), and the prompt as one argument
cat > "$D/whisper" <<'SH'
#!/bin/sh
f= prompt=
while [ $# -gt 0 ]; do
	case "$1" in
	--prompt) prompt=$2; shift ;;
	-f) f=$2; shift ;;
	esac
	shift
done
if [ "$f" = - ]; then n=$(wc -c | tr -d ' '); else n=$(wc -c < "$f" | tr -d ' '); fi
echo "heard $n bytes from $f prompt $prompt"
SH
# espeak-ng --stdin --stdout: a WAV on its standard output
cat > "$D/espeak" <<SH
#!/bin/sh
cat > /dev/null
cat "$D/say.wav"
SH
# say ... -o file: a WAV in the file it is named; where, and that directory's mode, recorded
cat > "$D/say" <<SH
#!/bin/sh
out=
while [ \$# -gt 0 ]; do
	[ "\$1" = -o ] && { out=\$2; shift; }
	shift
done
cat > /dev/null
echo "\$out" >> "$D/say.out"
ls -ld "\$(dirname "\$out")" | cut -c1-10 >> "$D/say.dir"
cp "$D/say.wav" "\$out"
SH
chmod +x "$D/whisper" "$D/espeak" "$D/say"

# the old names, made first: files of another's, and links to a file of the owner's
echo "the owner's file" > "$D/victim"
p=1
while [ $p -le 300 ]; do
	for n in /tmp/infernode-tts-$p.wav /tmp/infernode-stt-$p-1.wav /tmp/infernode-stt-$p-2.wav; do
		[ -e "$n" ] || [ -L "$n" ] && continue
		if [ $((p % 2)) -eq 0 ]; then
			ln -s "$D/victim" "$n" 2>/dev/null || continue
		else
			(umask 0; echo "another user's file" > "$n") 2>/dev/null || continue
		fi
		echo "$n" >> "$MADE"
	done
	p=$((p + 1))
done
[ -s "$MADE" ] || { echo "SKIP: cannot make names in /tmp"; exit 77; }

# none of the names made first has been written
untouched() {
	bad=0
	[ "$(cat "$D/victim")" = "the owner's file" ] || { bad=1; echo "  the owner's file was written through a link: $(wc -c < "$D/victim" | tr -d ' ') bytes, $(head -c 4 "$D/victim")"; }
	while read -r n; do
		if [ -L "$n" ]; then
			continue
		elif [ ! -f "$n" ]; then
			bad=1; echo "  $n was removed"
		elif [ "$(cat "$n")" != "another user's file" ]; then
			bad=1; echo "  $n was written: $(wc -c < "$n" | tr -d ' ') bytes"
		fi
	done < "$MADE"
	return $bad
}

drive() {
	# $1 the host to be (or none), $2 the synthesiser
	rm -f "$D"/t.* "$D/say.out" "$D/say.dir"
	TMPDIR="$D/hosttmp" with_timeout 120 "$EMU" -c1 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T /tmp; sttcmd=$D/whisper; ttscmd=$2; ashost=$1; run /tests/speech/tmp.sh; echo halt > /dev/sysctl" \
		</dev/null >"$D/log.$1" 2>&1 || true
	grep -q '^R done' "$D/log.$1" || { fail "as $1: the driver did not finish"; tail -20 "$D/log.$1"; exit 1; }
}
finals() {
	n=$(grep -c '^final heard 160044 bytes from - prompt call Sarah$' "$D/t.text" 2>/dev/null || true)
	[ "$n" -eq 2 ] && pass "as $1: each utterance whole on the recogniser's standard input (a WAV of 160044 bytes), the two-word hint one argument" ||
		fail "as $1: the recogniser's finals: $(tr '\n' '|' < "$D/t.text" 2>/dev/null)"
}
said() {
	# read on from the write's 12 bytes: the sound from there
	tail -c +13 "$D/say.pcm" > "$D/say.rest"
	cmp -s "$D/t.tts.raw" "$D/say.rest" && pass "as $1: the sound said is the synthesiser's ($(wc -c < "$D/t.tts.raw" | tr -d ' ') bytes)" ||
		fail "as $1: tts gave $(wc -c < "$D/t.tts.raw" 2>/dev/null | tr -d ' ') bytes, the synthesiser's rest $(wc -c < "$D/say.rest" | tr -d ' ')"
}

drive Linux "$D/espeak"
finals Linux
said Linux
if why=$(untouched); then pass "as Linux: no name made first in /tmp was written"; else fail "as Linux: names made first in /tmp were written:"; echo "$why" | head -5; fi

echo "the owner's file" > "$D/victim"
drive MacOSX "$D/say"
grep -q '^tts .*/say$' "$D/t.ctl" || fail "as MacOSX: the synthesiser is not say: $(tr '\n' '|' < "$D/t.ctl")"
finals MacOSX
said MacOSX
if why=$(untouched); then pass "as MacOSX: no name made first in /tmp was written"; else fail "as MacOSX: names made first in /tmp were written:"; echo "$why" | head -5; fi
out=$(head -1 "$D/say.out" 2>/dev/null || true)
case "$out" in
"$D/hosttmp"/infernode-tts.??????????/say.wav)
	[ "$(head -1 "$D/say.dir")" = "drwx------" ] &&
		pass "as MacOSX: say's file is in a directory made for the call, mode 0700 (${out#$D/})" ||
		fail "say's directory is $(head -1 "$D/say.dir")"
	;;
*)
	fail "say was given ${out:-nothing} to write" ;;
esac
[ -z "$(ls -A "$D/hosttmp")" ] && pass "as MacOSX: the directory is gone afterwards" || fail "left behind: $(ls -A "$D/hosttmp" | head -3)"
left=$(ls -d /tmp/infernode-tts.* 2>/dev/null | head -3 || true)
[ -z "$left" ] || fail "left in /tmp: $left"

exit $failed
