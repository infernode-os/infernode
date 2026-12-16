#!/bin/sh
#
# alphabet_test.sh -- sh-alphabet(1), the typed shell, and its fs typeset
# (alphabet-fs(1)), restored from Inferno's 2006 tree.
#
# Runs the man pages' own examples under -c0 and -c1 on a tree the test
# makes, and checks each answer against the host's:
#   - a pipeline rewritten through autoconvert and define prints the
#     pipeline it will run, and run, gives wc's count of the same bytes;
#   - size of a tree is the sum of its files' bytes;
#   - the files of x not in y (merge, compose -d AoutB, select);
#   - select '*.dis' | exec rm removes those and nothing else;
#   - write copies a tree byte for byte;
#   - a pipeline with a type error is refused before it runs: an exec rm
#     in it removes nothing.
# Runs on any emulator build, headless included.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "alphabet_test: SKIP (no emu)"; exit 77; }
[ -f dis/sh/alphabet.dis ] || { echo "alphabet_test: SKIP (alphabet not built)"; exit 77; }

dir=$(mktemp -d "$ROOT/.alphabet.XXXXXX")
trap 'rm -rf "$dir"' EXIT
name=${dir##*/}

fail=0
pass() { echo "PASS: alphabet: $1"; }
bad() { echo "FAIL: alphabet: $1"; fail=1; }

for mode in -c0 -c1; do
	rm -rf "$dir"/*
	mkdir -p "$dir/x/sub" "$dir/y" "$dir/t/sub"
	for f in a b c; do printf 'file %s\nsecond line\n' $f > "$dir/x/$f.b"; done
	printf 'only in x\n' > "$dir/x/sub/d.b"
	cp "$dir/x/a.b" "$dir/y/a.b"
	printf 'one\n' > "$dir/t/keep.b"; printf 'two\n' > "$dir/t/drop.dis"
	printf 'three\n' > "$dir/t/sub/drop2.dis"; printf 'four\n' > "$dir/t/sub/keep2.m"

	out=$(with_timeout 120 "$EMU" $mode -r"$ROOT" /dis/sh.dis -c "
load alphabet
type /string /fd /status
import /cat /filter
autoconvert string fd /read
autoconvert fd status {(fd); /print \$1 1}
define wc {(fd); /filter \$1 \"{wc -c}}
echo REWRITE \${rewrite {cat /$name/x/a.b /$name/x/b.b | wc} status}
echo -n 'WC '; - {cat /$name/x/a.b /$name/x/b.b | wc}
echo END
echo halt > /dev/sysctl" 2>&1)
	want="REWRITE {/read /$name/x/a.b|/cat {/read /$name/x/b.b}|/filter \"{wc -c}|/print 1} -> status"
	if printf '%s\n' "$out" | grep -qxF "$want"; then pass "$mode rewrite"; else bad "$mode rewrite"; printf '%s\n' "$out"; fi
	n=$(cat "$dir/x/a.b" "$dir/x/b.b" | wc -c | tr -d ' ')
	got=$(printf '%s\n' "$out" | sed -n 's/^WC *//p' | tr -d ' ')
	[ "$got" = "$n" ] && pass "$mode run ($n bytes)" || { bad "$mode run: got '$got', want $n"; printf '%s\n' "$out"; }

	out=$(with_timeout 120 "$EMU" $mode -r"$ROOT" /dis/sh.dis -c "
load alphabet
typeset /fs
type /string /fd /fs/fs /fs/entries /fs/gate /status
import /fs/size /fs/walk /fs/select /fs/mode /fs/merge
import /fs/compose /fs/exec /fs/write /fs/print
autoconvert string fs walk
autoconvert fs entries /fs/entries
autoconvert string gate /fs/match
autoconvert entries fd /fs/print
autoconvert fd /status {(/fd); /print \$1 1}
echo -n 'SIZE '; -{size /$name/x}
-{walk /$name/x | merge -c {compose -d AoutB} /$name/y | select {mode -d}}
-{write /$name/x /$name/copy}
-{size /$name/t /$name/t | exec \"{rm \$file}}
echo TYPEERROR
ls /$name/t/drop.dis /$name/t/sub/drop2.dis
-{walk /$name/t | select '*.dis' | exec \"{rm \$file}}
echo END
echo halt > /dev/sysctl" 2>&1)

	n=$(cat "$dir"/x/*.b "$dir"/x/sub/*.b | wc -c | tr -d ' ')
	got=$(printf '%s\n' "$out" | sed -n 's/^SIZE *//p')
	[ "$got" = "$n" ] && pass "$mode size ($n)" || { bad "$mode size: got '$got', want $n"; printf '%s\n' "$out"; }

	got=$(printf '%s\n' "$out" | grep "^/$name/x/" | sort | tr '\n' ' ')
	want="/$name/x/b.b /$name/x/c.b /$name/x/sub/d.b "
	[ "$got" = "$want" ] && pass "$mode merge AoutB" || { bad "$mode merge: got '$got', want '$want'"; printf '%s\n' "$out"; }

	if diff -r "$dir/x" "$dir/copy" >/dev/null 2>&1; then pass "$mode write"; else bad "$mode write: copy differs"; fi

	if printf '%s\n' "$out" | grep -q 'usage: size entries -> fd' &&
	   printf '%s\n' "$out" | grep -qx "/$name/t/drop.dis" &&
	   printf '%s\n' "$out" | grep -qx "/$name/t/sub/drop2.dis"; then
		: # refused, and its exec rm removed nothing
	else
		bad "$mode type error not refused before running"; printf '%s\n' "$out"
	fi
	if printf '%s\n' "$out" | grep -q '^END$' &&
	   [ ! -e "$dir/t/drop.dis" ] && [ ! -e "$dir/t/sub/drop2.dis" ] &&
	   [ -f "$dir/t/keep.b" ] && [ -f "$dir/t/sub/keep2.m" ]; then
		pass "$mode type error refused; select '*.dis' | exec rm removed those alone"
	else
		bad "$mode select | exec rm"; ls -R "$dir/t"; printf '%s\n' "$out"
	fi
done
exit $fail
