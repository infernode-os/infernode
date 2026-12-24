#!/bin/sh
#
# restrict_reserve_test.sh — a restricted Prog (prog(3)) cannot take the
# last eighth of a pool, not even in one allocation.
#
# The allocator refused a restricted Prog only when the pool was already
# past seven eighths: the size asked for was not counted, so a Prog under
# the mark by a byte took as large a block as it liked, the reserve with
# it, and the browser's own loader (not restricted) was then refused
# (page-fuzz 962448: the page never finished).  emu/port/alloc.c and
# os/port/alloc.c now count the request.
#
# tests/restrict_reserve.b in a 64M heap, under -c1 and -c0: a restricted
# Prog fills the heap to just short of its mark, asks for most of the
# eighth left and is refused; the heap is then within the mark, and an
# unrestricted Prog gets three quarters of the eighth.  Then images, in a
# 64M image pool, beside busy Progs: an image is allocated with the VM let
# go, and the Prog then running was the one asked about, so a restricted
# one took the whole pool.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "restrict_reserve_test: SKIP (no emu)"; exit 77; }
[ -f dis/tests/restrict_reserve.dis ] || { echo "restrict_reserve_test: SKIP (dis/tests/restrict_reserve.dis not built)"; exit 77; }

rc=0
for mode in -c1 -c0; do
	out=$(SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" $mode -pheap=64m -pimage=64m -r"$ROOT" /dis/tests/restrict_reserve.dis 2>&1 < /dev/null)
	bad=
	echo "$out" | grep -q '^DONE$' || bad="it did not finish"
	echo "$out" | grep -q '^FAIL' && bad="$(echo "$out" | grep '^FAIL' | head -1)"
	echo "$out" | grep -q '^RESULT big=refused' || bad="${bad:-the large block a restricted Prog asked for was not refused}"
	echo "$out" | grep -q '^RESULT reserve=ok' || bad="${bad:-the unrestricted Prog was refused the reserve}"
	# no display to make images on in a headless build
	if ! echo "$out" | grep -q '^RESULT image=none'; then
		echo "$out" | grep -q '^RESULT image=held' || bad="${bad:-a restricted Prog took the image pool past its mark: $(echo "$out" | grep '^RESULT image=')}"
		echo "$out" | grep -q '^RESULT imagereserve=4$' || bad="${bad:-an unrestricted Prog was refused images beside a busy restricted one}"
	fi
	if [ -n "$bad" ]; then
		echo "FAIL ($mode): $bad"
		echo "$out" | head -20
		rc=1
	else
		echo "PASS ($mode): restricted Prog refused at its mark with its request counted; reserve left"
	fi
done
exit $rc
