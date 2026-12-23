#!/bin/sh
#
# charon_imgmem_test.sh — pages shown with the image memory full, as on a
# small board, raise nothing and are done.  An image that cannot be made
# is nil, and Charon used two of them: the coverage of a clip path in an
# SVG whose own picture had been refused (readsvg.b; page-fuzz-native
# 3000148, a Pi's 268 MB of images full), and the one-pixel image of a
# colour, which was kept as that colour's for good: what was drawn in it
# was black until the program was started again.  An SVG with no memory
# for it is a broken image (it was "dereference of nil"); a colour is the
# display's black or white until there is memory for it.
#
# Runs tests/charon_fuzz.dis on the SVG in an emulator with a small image
# pool, and tests/charon_imgmem.dis on the colours with all of it held,
# under -c1 and -c0: every fault raised, caught or not, is printed by
# emu -E, and fails.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/tests/charon_fuzz.dis dis/tests/charon_imgmem.dis dis/lib/web/browser.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/charon_imgmem_test.$$
W="$ROOT/$T"
mkdir -p "$W/svg" "$W/colours"
trap 'rm -rf "$W"' EXIT

# larger than the pool: the picture is refused, then what its clip covers
cat > "$W/svg/index.html" <<'EOF'
<p>before</p>
<svg width="4096" height="4096" viewBox="0 0 10 10"><defs><clipPath id="c"><circle cx="5" cy="5" r="4"/></clipPath>
<mask id="m"><rect width="10" height="5" fill="white"/></mask></defs>
<rect width="10" height="10" fill="red" clip-path="url(#c)"/><rect width="10" height="10" fill="blue" mask="url(#m)"/></svg>
<p>after</p>
EOF
# drawn with all the image memory held (tests/charon_imgmem.b)
cat > "$W/colours/index.html" <<'EOF'
<body style="margin: 0"><p style="color: #ff0000; font-size: 40px; text-decoration: underline">Red text</p>
<div style="background: #00ff00; width: 100px; height: 100px; border: 3px solid #1234ff; border-radius: 9px"></div>
EOF
echo "svg file:///$T/svg/index.html 800 600 3" > "$W/list"

for mode in c1 c0; do
	with_timeout 200 "$EMU" -E -$mode -pheap=512m -pmain=512m -pimage=2m -r"$ROOT" \
		/dis/tests/charon_fuzz.dis -t 60000 "/$T/list" > "$W/log.$mode" 2>&1 < /dev/null &
	with_timeout 60 "$EMU" -E -$mode -pheap=512m -pmain=512m -pimage=2m -r"$ROOT" \
		/dis/tests/charon_imgmem.dis "file:///$T/colours/index.html" > "$W/held.$mode" 2>&1 < /dev/null &
done
wait

fail=0
for mode in c1 c0; do
	f=0
	if grep -a -q '^fault: ' "$W/log.$mode"; then
		echo "FAIL: -$mode: $(grep -a '^fault: ' "$W/log.$mode" | sort | uniq -c | sort -rn | head -3)"; f=1
	fi
	grep -a -q 'newimage FAIL' "$W/log.$mode" || { echo "FAIL: -$mode: no image was refused: nothing was tested"; f=1; }
	grep -a -q "^ok svg " "$W/log.$mode" || { echo "FAIL: -$mode: svg: not ok: $(grep -a -E '^(broken|hung|internal) ' "$W/log.$mode" | head -1)"; f=1; }
	if ! grep -a -q '^ok ' "$W/held.$mode" || grep -a -q '^fault: ' "$W/held.$mode"; then
		echo "FAIL: -$mode: with the image memory held: $(grep -a -E '^(fail|fault)' "$W/held.$mode" | head -1)"; f=1
	fi
	[ $f = 0 ] && echo "PASS: -$mode: the pages shown with no memory for their images"
	[ $f = 0 ] || { fail=1; [ -z "${VERBOSE:-}" ] || cat "$W/log.$mode" "$W/held.$mode"; }
done
[ $fail = 0 ] && echo "ALL PASS"
exit $fail
