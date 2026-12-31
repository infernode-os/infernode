#!/bin/sh
#
# settings_save_test.sh — what wm/settings says it saved, it saved
# (tests/wm/settingssave.sh, under wm/wm with the SDL dummy driver): the
# LLM panel's Apply writes /lib/ndb/llm, and where that cannot be
# written does not say the same as when it was (it said "LLM config
# saved"); Register Email Now gives msg9p every setting of email.conf,
# one a line, as boot does (msg9p takes a command's first line, and it
# was given the file as it is: the settings after the first were lost).
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in wm/wm wm/settings memfs post; do
	[ -f "$ROOT/dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/settings_save_test.$$
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
run() {
	mkdir -p "$T/$1"
	SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -pheap=256m -pimage=256m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T/$1 /tmp; wm/wm sh /tests/wm/settingssave.sh $1" \
		</dev/null >"$T/$1/log" 2>&1 || true
}
run llm & run llmro & run email &
wait

failed=0
bad() { echo "FAIL: $1"; cat "$T/$2/log"; failed=1; }
# the status line, y 428 to 442
same=$(python3 -I - "$T/llm/s.img" "$T/llmro/s.img" <<'PY' || echo error
import sys
sys.path.insert(0, 'tools')
import p9img2png
a, b = [p9img2png.load(f) for f in sys.argv[1:]]
row = lambda i: [i.px(x, y) for y in range(428, 443) for x in range(6, 560)]
ra, rb = row(a), row(b)
if len(set(ra)) < 3 or len(set(rb)) < 3:
	print('blank')
else:
	print('same' if ra == rb else 'differ')
PY
)
if grep -q '^R .*llm' "$T/llm/log" && ! grep -q '^R .*llm' "$T/llmro/log" && grep -q '^R' "$T/llmro/log"; then
	if [ "$same" = differ ]; then
		echo "PASS: a configuration that could not be written is not said to be saved"
	else
		bad "the status line of a save refused and one done: $same" llmro
	fi
else
	cat "$T/llm/log"
	bad "the LLM configuration was not written, or was where it cannot be" llmro
fi
if grep -qxF 'R register email /dis/veltro/sources/email.dis server=imap.example.com smtpserver=smtp.example.com' "$T/email/log"; then
	echo "PASS: every setting of the mail account is registered"
else
	bad "msg9p was not given every setting on its command's line" email
fi
[ $failed = 0 ] || exit 1
echo "settings_save_test: PASS"
