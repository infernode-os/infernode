#!/bin/sh
#
# dist_parts_test.sh — what a release has (lib/dist/parts, dist(8)) is what an
# InferNode that is installed has:
#
#  G  every directory release.yml ships is in lib/dist/parts, as a part or as one
#     no release has, with why; every part is shipped
#  M  a machine on an older tree, in every directory of it a file that the new
#     one has not, one it has otherwise and one missing, takes the new one as a release:
#     then, and after a restart, each part is file for file a fresh install's,
#     each directory that is no part is as it was, and a mount point the new
#     one has is there.  What is mounted in the machine's /mnt is in no copy
#
#  R  what a review found: a file with a blank in its name, put in the tree shipped
#     by hand, held every release off for ever; a file that a release has as a directory,
#     and the other way round, the same; an install that ended badly was said to run;
#     a list naming usr was put over the user's files; the machine's / installed by hand
#     copied /mnt; an emulator started while a release is put saw a part of its parts
#
# Skips (exit 77) with no emulator.
#
. "$(dirname "$0")/common.sh"
rc=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; rc=1; }
P=$ROOT/lib/dist/parts
parts=$(sed -n 's/^\([a-z]*\)$/\1/p' "$P")
nots=$(awk '$1 == "not" {print $2}' "$P")
shipped=$(sed -n 's/^ *for d in \(dis .*\); do$/\1/p' "$ROOT/.github/workflows/release.yml" | tr ' ' '\n' | grep . | sort -u)
shipped="$shipped
$(sed -n 's/.*cp -a \([a-z]*\) "\$[A-Z]*\/".*/\1/p' "$ROOT/.github/workflows/release.yml" | sort -u)"
bad=; for d in $shipped; do echo $parts $nots | tr ' ' '\n' | grep -qx "$d" || bad="$bad $d"; done
if [ -z "$bad" ] && [ "$(echo "$shipped" | grep -c .)" -gt 10 ]; then pass "G: all that is shipped is accounted for: $(echo $parts) in releases, not $(echo $nots)"; else fail "G: shipped, and lib/dist/parts says nothing of:$bad"; fi
bad=; for d in $parts; do echo "$shipped" | grep -qx "$d" || bad="$bad $d"; done
[ -z "$bad" ] && pass "G: every part is shipped" || fail "G: parts that are not shipped:$bad"
if awk '$1 == "not" && NF < 3 {bad = 1} END {exit bad}' "$P"; then pass "G: each left out with why"; else fail "G: left out with no reason"; fi

[ -x "$EMU" ] || { echo "SKIP: M: no emulator at $EMU"; [ $rc = 0 ] && exit 77; exit 1; }
S=$ROOT/tmp/distparts; rm -rf "$S"; mkdir -p "$S/new" "$S/old"
[ -n "$KEEP" ] || trap 'rm -rf "$S"' EXIT
for d in $parts services locale; do cp -r "$ROOT/$d" "$S/new/$d"; done
rm -rf "$S/new/mnt"; mkdir "$S/new/mnt"	# a tree in use has its own mount points
(cd "$ROOT" && git ls-files mnt 2>/dev/null | tar -cf - -T -) | tar -xf - -C "$S/new"
rm -rf "$S/new/dis/tests"	# most of the files, and no different
cp -r "$S/new/." "$S/old"
for d in $parts services locale; do
	[ $d = mnt ] && continue
	f=$(cd "$S/new/$d" && find . -type f ! -name '*.dis' ! -path './sh/*' ! -path './dist/*' ! -path './crypt/*' | LC_ALL=C sort | tail -1)
	echo older >> "$S/old/$d/$f"
	echo gone > "$S/old/$d/zz.gone"; mkdir -p "$S/new/$d/zznew"; echo new > "$S/new/$d/zznew/zz.new"
done
echo by hand > "$S/old/man/my page"; echo by hand > "$S/old/man/it's  mine"
mkdir "$S/new/icons/zzturn" "$S/old/icons/zzback"; echo f > "$S/new/icons/zzturn/f"; echo f > "$S/old/icons/zzturn"; echo f > "$S/new/icons/zzback"; echo f > "$S/old/icons/zzback/f"
mkdir "$S/new/mnt/zzpoint"; : > "$S/new/mnt/zzpoint/.gitkeep"
for d in dev env net prog chan fd n tmp usr/inferno/dist fonts root; do mkdir -p "$S/old/$d"; done
: > "$S/old/usr/inferno/dist/on"
mkdir "$S/old/n/rel"; mv "$S/new" "$S/old/n/rel/new"; N=$S/old/n/rel/new
cat > "$S/old/tmp/m.sh" <<'M'
load std
distdir=$3	# by the device's own name
# a key service, as if this were run by hand with one mounted
mkdir -p /mnt/factotum; memfs /mnt/factotum; echo secret > /mnt/factotum/zzsecret
run /lib/sh/distboot start
run /lib/sh/distboot done
if {! ~ $1 ''} {run /lib/sh/distboot install /n/rel/new $1}
for p in `{cat /tmp/dirs} {cd /$p; fs exec -n 5000 @{sha1sum -2 384 $file} {select {mode -d} {walk .}} | sed 's,	\.*/*,	'^$p^'/,'} > /tmp/$2
if {ftest -d /mnt/zzpoint} {echo point there}
echo halt > /dev/sysctl
M
for d in $parts services locale; do [ $d = mnt ] || echo $d; done > "$S/old/tmp/dirs"
sums() { (cd "$1" && find $(cat "$S/old/tmp/dirs") -type f -exec "$SHA" $SHAOPT {} +) | sed 's/  */	/' | LC_ALL=C sort; }
if command -v sha384sum > /dev/null; then SHA=sha384sum SHAOPT=; else SHA=shasum SHAOPT="-a 384"; fi
sums "$N" > "$S/fresh"; sums "$S/old" > "$S/was"
emu() { with_timeout 110 "$EMU" -c1 -r"$S/old" /dis/sh.dis -c "sh /tmp/m.sh '$1' $2 '#U*$S/old/usr/inferno/dist'" < /dev/null > "$S/$2.out" 2>&1; }
emu 1 live; emu '' again
for w in live again; do
	LC_ALL=C sort "$S/old/tmp/$w" > "$S/$w" 2>/dev/null
	for d in $(cat "$S/old/tmp/dirs"); do
		if echo "$parts" | grep -qx $d; then x=$S/fresh; y="is a fresh install's"; else x=$S/was; y="is as it was, the machine's own"; fi
		grep "	$d/" "$x" > "$S/x"; grep "	$d/" "$S/$w" > "$S/y"
		if [ -s "$S/x" ] && cmp -s "$S/x" "$S/y"; then pass "M: $w: /$d $y ($(grep -c . "$S/x") files)"
		else fail "M: $w: /$d not so:"; diff "$S/x" "$S/y" | cut -c1-20,100-200 | head -5; tail -3 "$S/$w.out"; fi
	done
	grep -q '^point there$' "$S/$w.out" && pass "M: $w: a new mount point there" || fail "M: $w: no new mount point"
done
if [ -z "$(find "$S/old/usr/inferno/dist" -name zzsecret)" ] && [ -d "$S/old/usr/inferno/dist/b/dis" ]; then pass "M: nothing mounted in /mnt was copied"; else fail "M: /mnt was copied"; fi
grep -q '(10 files in all): what was put there by hand' "$S/live.out" && pass "R: what was put there by hand, two with blanks in their names, said" || fail "R: files put there by hand not said"

cat > "$S/old/tmp/r.sh" <<'M'
load std
distdir=$2
fn usr {
	mkdir -p /n/rel/bad/usr /n/rel/bad/lib/sh; cp /lib/sh/core /n/rel/bad/lib/sh/core; echo x > /n/rel/bad/usr/x
	sh /lib/sh/dist /tmp list /n/rel/bad > /tmp/bad.list
	run /lib/sh/distboot start; run /lib/sh/distboot done
	run /lib/sh/distboot install /n/rel/bad 2 0 /tmp/bad.list
}
fn badend {
	run /lib/sh/distboot start; run /lib/sh/distboot done
	run /lib/sh/distboot install /n/rel/new 3
	echo ended $status; run /lib/sh/distboot status
}
fn byhand {
	mkdir -p /usr/inferno/hand /mnt/factotum; memfs /mnt/factotum; echo secret > /mnt/factotum/zzsecret
	distdir=/usr/inferno/hand; > $distdir/on
	run /lib/sh/distboot install / handy
}
fn first {run /lib/sh/distboot start; rm $distdir/a/list $distdir/b/list; echo started > /tmp/first; sleep 40}
fn second {run /lib/sh/distboot start; ns | grep ' /mnt/dist/'}
$1
echo halt > /dev/sysctl
M
r() { with_timeout 100 "$EMU" -c1 -r"$S/old" /dis/sh.dis /tmp/r.sh $1 "#U*$S/old/usr/inferno/dist" < /dev/null > "$S/$1.out" 2>&1; }
ok() { w=$1; t=$2; shift 2; if "$@"; then pass "R: $w"; else fail "R: $w"; tail -6 "$S/$t.out"; fi; }
r usr
ok "a release with a directory usr refused" usr grep -q 'has a directory ./usr, which no release may have' "$S/usr.out"
r byhand
ok "/ installed by hand: a copy" byhand grep -q 'handy starts at the next restart' "$S/byhand.out"
ok "with nothing that is mounted in /mnt" byhand [ -z "$(find "$S/old/usr/inferno/hand" -name zzsecret)" ]
(r first) & f=$!
n=0; while [ ! -s "$S/old/tmp/first" ] && [ $n -lt 300 ]; do sleep .2; n=$((n+1)); done
r second; wait $f
ok "an emulator started while the running copy has no list: all its parts" second [ "$(grep -cE ' /mnt/dist/(acme|dis|icons|lib|man|module|xenith) /' "$S/second.out")" = 7 ]
rm -rf "$S/old/usr/inferno/dist"; mkdir "$S/old/usr/inferno/dist"; : > "$S/old/usr/inferno/dist/on"
emu 1 live
# a name with a newline in it is no line of a list, and nothing here can remove it
for x in a b; do mkdir -p "$S/old/usr/inferno/dist/$x/icons"; : > "$S/old/usr/inferno/dist/$x/icons/$(printf 'x\ny')"; done
sed -i.was '/^	run .*start; run .*done$/d' "$S/old/tmp/r.sh"
echo a > "$S/old/usr/inferno/dist/run"
r badend
ok "an install that ends badly fails" badend grep -q '^ended fail' "$S/badend.out"
if grep -q '^running a 3$' "$S/badend.out"; then fail "R: and the release is said to run"; else pass "R: and is not said to run"; fi
exit $rc
