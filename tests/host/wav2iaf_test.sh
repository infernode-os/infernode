#!/bin/sh
#
# wav2iaf_test.sh — wav2iaf(1), raw2iaf(1) and auplay(1) on files as they
# come.  WAV files made here, the chunks before the sound of random
# kinds and lengths, are converted, and what comes out compared with a
# reader of the format in Python: a chunk of odd length has a byte after
# it, which wav2iaf took for the next chunk's name; a file cut short
# gives the sound it has and an error (the last 8K was lost); one
# written to a pipe, its length unknown (ffffffff), the same (it gave no
# sound and no error); a chunk that says it is 2GB in a file of 47 bytes
# is refused at once (it was read past the end 2^31 times).  A failure
# is the command's status (it was success).
#
# Runs on any emulator build, headless included.  Needs python3.
#
set -e
. "$(dirname "$0")/common.sh"
set -u
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
[ -f dis/wav2iaf.dis ] || { echo "SKIP: dis/wav2iaf.dis not built"; exit 77; }

D=$(mktemp -d "$ROOT/.wav2iaf.XXXXXX")
trap 'rm -rf "$D"' EXIT

python3 -I - "$D" <<'PY'
import random, struct, sys
D = sys.argv[1]
random.seed(1)
def chunk(tag, data, n=None):
	return tag + struct.pack('<I', len(data) if n is None else n) + data + b'\0' * (len(data) & 1)
def sound(n):
	return bytes(random.randrange(256) for _ in range(n))
def wav(name, *chunks):
	b = b'WAVE' + b''.join(chunks)
	open('%s/%s.wav' % (D, name), 'wb').write(b'RIFF' + struct.pack('<I', len(b)) + b)
fmt = struct.pack('<HHIIHH', 1, 1, 8000, 16000, 2, 16)
want = {}
def case(name, ok, data, *chunks):
	wav(name, *chunks)
	want[name] = (ok, data)
for i in range(30):
	ch, rate, bits = random.choice([1, 2]), random.choice([8000, 11025, 44100, 48000]), random.choice([8, 16])
	f = struct.pack('<HHIIHH', 1, ch, rate, rate*ch*bits//8, ch*bits//8, bits) + sound(random.choice([0, 0, 2, 3]))
	junk = lambda: [chunk(random.choice([b'LIST', b'fact', b'JUNK']), sound(random.randrange(40))) for _ in range(random.randrange(3))]
	s = sound(random.choice([0, 1, 100, 9001, 20000]))
	hdr = 'rate\t%d\nchans\t%d\nbits\t%d\nenc\tpcm' % (rate, ch, bits)
	hdr += ' ' * (-(len(hdr) + 2) % 4) + '\n\n'
	case('r%d' % i, 'ok', hdr.encode() + s, *junk(), chunk(b'fmt ', f), *junk(), chunk(b'data', s), *junk())
s = sound(10000)
hdr = b'rate\t8000\nchans\t1\nbits\t16\nenc\tpcm\n\n'
hdr = hdr[:-2] + b' ' * (-len(hdr) % 4) + b'\n\n'
F = chunk(b'fmt ', fmt)
case('cut', 'failed', hdr + s, F, chunk(b'data', s, 20000))
case('pipe', 'failed', hdr + s, F, chunk(b'data', s, 0xffffffff))
case('past', 'failed', b'', F, chunk(b'LIST', b'abc', 0x7fffffff))
case('past2', 'failed', b'', F, chunk(b'LIST', b'abc', 0xffffffff))
case('shortfmt', 'failed', b'', chunk(b'fmt ', fmt[:14]), chunk(b'data', s))
case('noraw', 'failed', None)
case('noplay', 'failed', None)
with open(D + '/run.sh', 'w') as r:
	r.write("load std\ncd /%s\n" % D.split('/')[-1])
	for n in want:
		cmd = {'noraw': 'raw2iaf -o noraw.iaf none', 'noplay': 'auplay none'}.get(n, 'wav2iaf %s.wav > %s.iaf' % (n, n))
		r.write("if {%s} {echo R %s ok} {echo R %s failed}\n" % (cmd, n, n))
	r.write("echo R done\necho halt > '#c/sysctl'\n")
open(D + '/want', 'w').write(repr(want))
PY

with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/${D##*/}/run.sh" </dev/null >"$D/log" 2>&1 || true

python3 -I - "$D" <<'PY'
import ast, sys
D = sys.argv[1]
want = ast.literal_eval(open(D + '/want').read())
log = open(D + '/log', errors='replace').read()
got = dict(l.split()[1:3] for l in log.split('\n') if l.startswith('R ') and len(l.split()) == 3)
bad = 0
for n, (ok, data) in want.items():
	why = []
	if got.get(n) != ok:
		why.append('%s, not %s' % (got.get(n, 'no answer'), ok))
	if data is not None:
		try:
			b = open('%s/%s.iaf' % (D, n), 'rb').read()
		except OSError:
			b = None
		if b != data:
			why.append('%s bytes, not the %d there are' % (None if b is None else len(b), len(data)))
	if why:
		bad += 1
		print('FAIL: %s: %s' % (n, '; '.join(why)))
if bad:
	print(log[-1500:])
	sys.exit(1)
print('PASS: %d files, the sound of each and the status right' % len(want))
PY
