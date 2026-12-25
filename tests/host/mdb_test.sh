#!/bin/sh
#
# tests/host/mdb_test.sh -- mdb(1), the binary file editor
#
#   - a command it cannot read, or an expression with no value (a
#     division by zero, a bracket with nothing in it), is said and the
#     next command taken: each ended it
#   - with -w, a write at an address below 0 writes nothing: the seek
#     failed unseen and the write went to the start of the file
#   - what is past the end of the file is said not to be there: it was
#     printed as zeros
#   - 0-4 is -4: the number after a 0 took the sign with it (-8)
#   - a module with no types has its data listed
#
# Skips (exit 77) with no emulator, or mdb not built.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/mdb.dis" ] || { echo "SKIP: dis/mdb.dis not built"; exit 77; }
D=tmp/mdb_test.$$
mkdir -p "$ROOT/$D"
trap 'rm -rf "$ROOT/$D"' EXIT
rc=0

# mdb with the arguments $1, its commands from standard input
mdb() {
	cat >"$ROOT/$D/in"
	with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "mdb $1 < /$D/in; echo halt > /dev/sysctl" </dev/null 2>&1 | grep -Ev '^(fs: fsqid|sdl3_)'
}
check() {	# what expected got
	if [ "$2" = "$3" ]; then
		echo "PASS: $1"
	else
		echo "FAIL: $1: expected"; echo "$2"; echo "got"; echo "$3"; rc=1
	fi
}

printf 'ABCDEFGH' >"$ROOT/$D/f"
for c in '?' '$' '(' '((' '1%0=D' '070/'; do
	out=$(printf '%s\n0?c\n' "$c" | mdb /$D/f)
	case $out in
	*"mdb: bad command"*A)	echo "PASS: after $c, the next command" ;;
	*)	echo "FAIL: after $c: $out"; rc=1 ;;
	esac
done

printf '0-4?w 0x7878\n' | mdb "-w /$D/f" >/dev/null
check "a write below 0 leaves the file" ABCDEFGH "$(cat "$ROOT/$D/f")"
printf '2?w 0x7a79 0x7c7b\n' | mdb "-w /$D/f" >/dev/null
check "values are written one after another" 'AByz{|GH' "$(cat "$ROOT/$D/f")"
check "past the end of the file" "mdb: cannot read 2 bytes at 100" "$(echo '100,3?x' | mdb /$D/f)"
check "0-4, 10-0-4, 0x10-4, 010+1" "-4 6 12 9" \
	"$(printf '0-4=D\n10-0-4=D\n0x10-4=D\n010+1=D\n' | mdb /$D/f | xargs)"

# a header with no counts, no code, no types, no data; its name and source
printf '\300\014\200\060\0\0\0\0\0\0\0\0\0N\0/x.b\0' >"$ROOT/$D/n.dis"
check "a module with no types" "/x.b" "$(printf '$d\n$s\n' | mdb /$D/n.dis)"
exit $rc
