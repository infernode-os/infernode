#!/bin/sh
#
# tests/host/debugfs_test.sh -- debugfs(4), debug(2) served as files
#
# tests/debugfs/drive.sh drives debugfs through its files from the
# Inferno shell, in an emu started with -D -c0, against
# tests/debug_target.b; this checks what it printed:
#
#   - a breakpoint added before its module loads is "pending", then set
#     at its line once the program starts; the program stops at entry,
#     then at the breakpoint; the stack (function, file, line) and the
#     variables (a frame's groups, its locals by name and value, an
#     adt's fields) read back; next steps; the breakpoint deleted, cont
#     runs it to its end;
#   - a spawned Prog is debugged with its parent ("new"), stops at a
#     breakpoint in it, and both go on to the end;
#   - a Prog that breaks is held where it broke: procs, stack and vars
#     answer, a step is refused, cont ends it and it is gone; a Prog
#     that exits is let go at once (each was kept for as long as emu ran);
#   - a session's files closed, the Prog it started is gone;
#   - an unknown command, a step of no Prog and a start of no module are
#     refused, saying why;
#   - with -s, the root lists nothing and the secret walks;
#   - a module whose symbols are beside its .dis, as tools/compile-limbo.sh
#     (limbo -o) leaves them, and not beside its source, as mk does: its
#     breakpoint is set and stopped at (they were looked for beside the
#     source alone, and stayed pending).
#
# Skips (exit 77) with no emulator, or debugfs or the target not built.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in debugfs.dis tests/debug_target.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done
TIMEOUT=${TIMEOUT:-120}

out=$(with_timeout "$TIMEOUT" "$EMU" -D -c0 -r"$ROOT" /dis/sh.dis -c "run /tests/debugfs/drive.sh; echo halt > /dev/sysctl" 2>&1 < /dev/null)
rc=0
mark() { grep -n "MARK:$1\b" "$ROOT/tests/debug_target.b" | cut -d: -f1; }
SUM=$(mark sum); CALL=$(mark call); WORKER=$(mark worker); NEXT=$((SUM+1))

check() {	# what, pattern
	if echo "$out" | grep -qE -- "$2"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1 (no line matching: $2)"; rc=1
	fi
}

check "a breakpoint is pending before its module loads" "^ctl: bpt /tests/debug_target.b $SUM pending$"
check "and set at its line once the program starts" "^ctl: bpt /tests/debug_target.b $SUM $SUM$"
check "the program stops at entry" "^event: stopped [0-9]+ entry$"
check "then at the breakpoint" "^event: stopped [0-9]+ breakpoint$"
check "procs: stopped in sum at the breakpoint" "^procs: [0-9]+ stopped /tests/debug_target.b:$SUM sum$"
check "stack: sum on top" "^0	sum	/tests/debug_target.b	$SUM	[0-9]+	/dis/tests/debug_target.dis$"
check "stack: init below, at the call" "^1	init	/tests/debug_target.b	$CALL	[0-9]+	/dis/tests/debug_target.dis$"
check "a frame's groups" "^0	locals	.*	1	$"
check "a local by name and value" "^[0-9]+	n	int	0	42$"
check "a string" "	s	string	0	\[5\] \"hello\"$"
check "a big" "	b	big	0	1099511627776$"
check "an adt's field" "^0	x	int	0	3$"
check "a negative field" "^1	y	int	0	-4$"
check "next steps a line" "^event: stopped [0-9]+ step$"
check "and is at the next line" "^procs: [0-9]+ stopped /tests/debug_target.b:$NEXT sum$"
check "cont with the breakpoint gone runs to the end" "^42 hello 3 3 1099511627776 2.5 50 glo2$"
check "and the program exits" "^event: exited [0-9]+$"
check "a spawned Prog is debugged with its parent" "^event: new [0-9]+$"
check "and stops at a breakpoint in it, at its first instruction" "^event: stopped [0-9]+ breakpoint$"
check "procs: the spawned one stopped in worker" "^spawnprocs: .*[0-9]+ stopped /tests/debug_target.b:$WORKER worker"
check "and the spawning program runs to its end" "^42 hello 3 3 1099511627776 2.5 61 glo2$"
DIE=$(mark die)
check "a program that breaks is told broken, with why" "^event: broken [0-9]+ dereference of nil$"
check "procs: broken where it broke" "^brokenprocs: [0-9]+ broken /tests/debug_target.b:$DIE init$"
check "its stack answers, at the line it broke on" "^brokenstack: 0	init	/tests/debug_target.b	$DIE	"
check "its variables answer" "^brokenvars: [0-9]+	n	int	0	42$"
check "a step of it is refused, saying why" "^brokenstep: .*broken: it can only be looked at"
check "it is held while it is looked at" "^brokenheld: yes$"
check "cont ends it, and it is gone" "^brokengone: yes$"
check "a program that exits is let go at once (it was kept as long as emu ran)" "^exitgone: yes$"
check "a session gone takes what it started" "^gone: yes$"
check "an unknown command is refused" "unknown command bogus"
check "a step of no Prog is refused" "no such prog"
check "a start of no module is refused" "start: module not loaded"
check "with -s the root lists nothing" "^rootlist:$"
check "and the secret walks" "^secretclone: [0-9]+$"
check "and a guess does not" "/mnt/dbg2/guess.*(does not exist|not found)"
check "the script ran to its end" "^DONE$"
# symbols beside the .dis: the target compiled as limbo -o compiles it, in
# a directory of its own
SCR=tests/debugfs/sbl.$$
mkdir -p "$ROOT/$SCR/src" "$ROOT/$SCR/dis"
trap 'rm -rf "$ROOT/$SCR"' EXIT
cp "$ROOT/tests/debug_target.b" "$ROOT/$SCR/src/t.b"
if [ -x "$LIMBO" ] && (cd "$ROOT" && "$LIMBO" -I"$ROOT/module" -gw -o "$ROOT/$SCR/dis/t.dis" "$SCR/src/t.b") >/dev/null 2>&1 &&
	[ -f "$ROOT/$SCR/dis/t.sbl" ] && [ ! -f "$ROOT/$SCR/src/t.sbl" ]; then
	sout=$(with_timeout "$TIMEOUT" "$EMU" -D -c0 -r"$ROOT" /dis/sh.dis -c "
		load std
		debugfs -m /mnt/dbgsbl
		{
			n=\`{read}
			c=/mnt/dbgsbl/\$n/ctl
			echo bpt add /$SCR/src/t.b $SUM > \$c
			echo start /$SCR/dis/t.dis > \$c
			read < /mnt/dbgsbl/\$n/event > /dev/null
			echo cont > \$c
			echo sblevent: \`{read < /mnt/dbgsbl/\$n/event}
			echo sblctl: \`{cat \$c}
			echo kill > \$c
		} < /mnt/dbgsbl/clone
		echo halt > /dev/sysctl" 2>&1 < /dev/null)
	out="$out
$sout"
	check "symbols beside the .dis: the breakpoint is set" "^sblctl: bpt /$SCR/src/t.b $SUM $SUM$"
	check "and stopped at" "^sblevent: stopped [0-9]+ breakpoint$"
else
	echo "FAIL: could not compile the target with limbo -o"; rc=1
fi

# the target broken on purpose prints its own Broken line; nothing else may
crash=$(echo "$out" | grep -E 'SEGV: addr=|BUS: addr=|panic:|Broken:' | grep -v '^\[DebugTarget\] Broken: "dereference of nil"$')
if [ -n "$crash" ]; then
	echo "FAIL: a crash:"; echo "$crash" | head; rc=1
fi
[ $rc -eq 0 ] || { echo "--- output:"; echo "$out" | head -80; }
exit $rc
