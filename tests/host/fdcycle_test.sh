#!/bin/sh
#
# fdcycle_test.sh — a command whose module data is in a cycle, holding
# a descriptor of the pipe it writes on, does not keep its reader
# waiting after it exits.
#
# tests/fdcycle.b sets a global ref fn to one of its own functions (so
# its module data refers to itself, and is freed by the collector, not
# by its last Prog's exit) and writes a line through a global Iobuf of
# fildes(1).  That FD holds its fd group (inferno.c, mkfd), and the
# group the pipe's write end, so `fdcycle | wc` has wc wait for an end
# of file until the collector goes round.  With every Prog waiting, the
# VM was idle, the idle collector resting after a round that had freed
# nothing (emu/port/dis.c, idlegap), and nothing ended the rest: about
# two runs in three waited for good.  appl/cmd/look.b was such a
# command (`look a lk | wc; echo x`).
#
# Each of -c0 and -c1: several emulators, each running the pipeline
# many times; each must print every count and finish within its limit.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "fdcycle_test: SKIP (no emu)"; exit 77; }
[ -f "$ROOT/dis/tests/fdcycle.dis" ] || { echo "fdcycle_test: SKIP (no dis/tests/fdcycle.dis)"; exit 77; }

runs=${FDCYCLE_RUNS:-8}		# emulators per mode
pipes=${FDCYCLE_PIPES:-20}	# pipelines in each
limit=${FDCYCLE_LIMIT:-30}	# seconds an emulator may take

out="$ROOT/tmp/fdcycle_test.$$"
mkdir -p "$ROOT/tmp"
trap 'rm -f "$out"' EXIT

list=
i=0
while [ $i -lt "$pipes" ]; do
	list="$list $i"
	i=$((i+1))
done

fail=0
for mode in 0 1; do
	bad=0
	r=0
	while [ $r -lt "$runs" ]; do
		with_timeout "$limit" "$EMU" -c$mode -r"$ROOT" /dis/sh.dis -c \
			"load std; for i in $list { /dis/tests/fdcycle.dis | wc }; echo done" \
			</dev/null >"$out" 2>&1
		st=$?
		n=$(grep -c '^ *1 *1 *6$' "$out")
		if [ $st -ne 0 ] || [ "$n" -ne "$pipes" ] || ! grep -q '^done$' "$out"; then
			echo "FAIL: -c$mode run $r: status $st, $n of $pipes pipelines finished"
			bad=$((bad+1))
		fi
		r=$((r+1))
	done
	if [ $bad -eq 0 ]; then
		echo "PASS: -c$mode: $runs emulators, $pipes pipelines each, none waited"
	else
		fail=1
	fi
done
exit $fail
