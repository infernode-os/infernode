#!/bin/sh
#
# sha1sum(1): its digests against the host's sha1sum and sha224sum to
# sha512sum, of an empty file, one byte, and sizes about a hash's block
# and a read's; named files and standard input; what it refuses.  Plain
# sha1sum's output is what the login profile compares (lib/sh/profile).
# Under -c1 and -c0.
#
# Skips (exit 77) with no emulator or none of the host's commands.
#
. "$(dirname "$0")/common.sh"
[ -x "$EMU" ] || { echo "SKIP: no emulator"; exit 77; }
command -v sha384sum >/dev/null 2>&1 || { echo "SKIP: no sha384sum on the host"; exit 77; }

W=$(mktemp -d "$ROOT/tmp/sha1sum.XXXXXX") || exit 1
trap 'rm -rf "${W:?}"' EXIT
I=/tmp/$(basename "$W")
for n in 0 1 111 112 128 8191 8192 8193 70000; do
	head -c $n /dev/urandom > "$W/f$n"
done
cat > "$W/run" <<'END'
load std
cd $1
sha1sum f* > out160
for b in 224 256 384 512 {sha1sum -2 $b f* > out$b; sha1sum -2 $b < f8193 > in$b}
sha1sum < f8193 > in160
fn refused {if {$* >[2] /dev/null > /dev/null} {echo TAKEN $*} {echo refused}}
{refused sha1sum -2 160 f1; refused sha1sum -2 384x f1; refused sha1sum -2; refused sha1sum -x f1; refused sha1sum -2 384 f1 absent} > refusals
echo halt > /dev/sysctl
END
rc=0
ok() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1"; rc=1; fi; }
for m in 1 0; do
	timeout -s KILL 60 "$EMU" -c$m -r"$ROOT" /dis/sh.dis "$I/run" "$I" </dev/null >"$W/log" 2>&1
	for b in 160 224 256 384 512; do
		h=sha${b}sum; [ $b = 160 ] && h=sha1sum
		ok "-c$m: $h, files" "$(cat "$W/out$b")" "$(cd "$W" && $h f* | sed 's/  /	/')"
		ok "-c$m: $h, standard input" "$(cat "$W/in$b")" "$($h < "$W/f8193" | sed 's/ .*//')"
	done
	ok "-c$m: another size, no size, another option and an absent file refused" \
		"$(cat "$W/refusals")" "$(printf 'refused\nrefused\nrefused\nrefused\nrefused')"
	rm -f "$W"/out* "$W"/in* "$W/refusals"
done
exit $rc
