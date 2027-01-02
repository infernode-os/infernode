#!/bin/bash
#
# relink_history_test.sh: the gate for a release. The last release's modules
# are replaced, as they run, by this tree's (relink(1), docs/RELINK.md).
#
#   relink_history_test.sh [-r] [-w] [-k dir] [release]
#
# release is a tag or a commit; the newest v* tag that is not this commit if
# it is not given. -k keeps the release's tree in dir, and uses what is there.
# -w writes tests/relink/restarts as it should be: run it before a release is
# tagged, and read the diff. -r only reports what is not in that, which is how
# CI runs it between releases; anything else wrong still fails.
#
# Its sources are compiled by this tree's compiler: what is asked is whether
# the changes made since can be put in, not what an older compiler wrote.
#
#  1. every module that differs is loaded by one program, and each replaced;
#  2. the release's own system, logged in, has each that it runs replaced, and
#     goes on.
# Both compiled and interpreted.
#
# One that is refused has to be in tests/relink/restarts, with the reason:
# that is the list of what needs a restart. One that is not fails the test.
# One listed that is no longer refused is only said: that is so of all of them
# once a release is made.
#
. "$(dirname "$0")/common.sh"
ROOT=$(cd "$ROOT" && pwd); cd "$ROOT" || exit 1
keep= report= write=
while :; do
	case $1 in
	-k) keep=$2; shift 2;;
	-r) report=1; shift;;
	-w) write=1; shift;;
	*) break;;
	esac
done
[ -x "$EMU" ] || { echo "relink_history_test: SKIP (no emu)"; exit 77; }
[ -x "$LIMBO" ] || { echo "relink_history_test: SKIP (no native limbo)"; exit 77; }
[ -f dis/relink.dis ] || { echo "relink_history_test: SKIP (dis is not built)"; exit 77; }
git rev-parse HEAD > /dev/null 2>&1 || { echo "relink_history_test: SKIP (no git history)"; exit 77; }

rel=$1
if [ -z "$rel" ]; then
	here=$(git tag --points-at HEAD | tr '\n' ' ')
	# a clone of CI's has no tags: the origin is asked
	tags=$(git tag -l 'v[0-9]*')
	[ -n "$tags" ] || tags=$(git ls-remote --tags --refs origin 'v[0-9]*' | sed 's,.*refs/tags/,,')
	for t in $(echo "$tags" | sort -t. -k1.2,1nr -k2,2nr -k3,3nr); do
		case " $here " in *" $t "*) ;; *) rel=$t; break;; esac
	done
fi
[ -n "$rel" ] || { echo "FAIL: no release to start from"; exit 1; }
git rev-parse -q --verify "$rel^{commit}" > /dev/null ||
	git fetch -q --depth 1 origin "refs/tags/$rel:refs/tags/$rel" || { echo "FAIL: release $rel cannot be had"; exit 1; }

mkdir -p "$ROOT/tmp"
W=$(mktemp -d "$ROOT/tmp/relinkhist.XXXXXX") || exit 1
trap 'rm -rf "${W:?}"' EXIT
O=${keep:-$W/old}
rc=0

# its modules
if [ ! -f "$O/built" ]; then
	mkdir -p "$O"; O=$(cd "$O" && pwd)
	git archive "$rel" | tar xf - -C "$O" || exit 1
	mkdir -p "$O/$EMUHOST/$OBJTYPE/bin" "$O/dis/lib"
	cp "$BINDIR/mk" "$BINDIR/limbo" "$O/$EMUHOST/$OBJTYPE/bin/"
	(cd "$O" && find appl -name mkfile -exec dirname {} \; | sed 's#^appl#dis#; s#^dis/cmd#dis#' | while read d; do mkdir -p "$d"; done)
	# (those of tools/verify-dis-build.sh: two are not reached from appl)
	for d in appl appl/veltro appl/mpeg; do
		(cd "$O/$d" && ROOT=$O PATH="$O/$EMUHOST/$OBJTYPE/bin:$PATH" NPROC=${NPROC:-4} mk -k install)
	done > "$O/build.log" 2>&1
	: > "$O/built"
fi
O=$(cd "$O" && pwd)
# each of them that both have is there, or it has not been tried (the tests are not put in a system that runs)
miss=$(cd "$O" && grep '^dis/' tools/dis-manifest.txt | grep -v '^dis/tests/' | while read f; do [ -f "$f" ] || [ ! -f "$ROOT/$f" ] || echo "$f"; done)
[ -z "$miss" ] || { echo "FAIL: not built from $rel:" $miss; rc=1; }

(cd "$O" && find dis -name '*.dis' | sort) | while read f; do
	[ "$f" != dis/relink.dis ] && [ -f "$f" ] && ! cmp -s "$O/$f" "$f" && echo "$(cksum < "$O/$f" | tr ' ' .) /n$ROOT/$f /n$O/$f"
done | awk '!had[$1]++ { print $2, $3 }' > "$W/list"	# (a file that is there twice is one module to the VM)
n=$(wc -l < "$W/list" | tr -d ' ')
echo "$rel to $(git rev-parse --short HEAD): $n modules differ"
[ "$n" != 0 ] || { echo "relink_history_test: PASS"; exit 0; }

# 1: all of them, held by one program
cat > "$W/hold.b" <<'M'
implement Hold;
include "sys.m"; sys: Sys;
include "draw.m";
include "bufio.m"; bufio: Bufio; Iobuf: import bufio;
Hold: module { init: fn(nil: ref Draw->Context, nil: list of string); };
Any: module { };
init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	f := bufio->open(hd tl args, Bufio->OREAD);
	held: list of Any;
	while((l := f.gets('\n')) != nil){
		(nil, w) := sys->tokenize(l, " \n");
		m := load Any hd tl w;
		if(m == nil)
			sys->print("cannot load %s: %r\n", hd tl w);
		else
			held = m :: held;
	}
	sys->print("holds %d\n", len held);
	<-chan of int;
	held = nil;
}
M
"$LIMBO" -I"$ROOT/module" -gw -o "$W/hold.dis" "$W/hold.b" || exit 1

all() {	# mode
	with_timeout 300 "$EMU" -c$1 -pheap=768m -pmain=512m -r"$ROOT" /dis/sh.dis -c "
		bind '#U*' /n
		/n$W/hold.dis /n$W/list > /n$W/held.$1 &
		while {! grep -s '^holds' /n$W/held.$1 > /dev/null} {sleep 1}
		relink < /n$W/list
		echo went on
		echo halt > /dev/sysctl" < /dev/null > "$W/all.$1" 2>&1
}

# 2: its system
sys() {	# mode
	o=$W/sys$1
	cp -Rp "$O" "$o" || return
	cp dis/relink.dis "$o/dis/relink.dis"; cp dis/lib/dis.dis "$o/dis/lib/dis.new"
	# the control file is for the trial
	sed 's#^if {ftest -e /dev/relink}.*#\# left for the trial#' "$O/lib/sh/profile" > "$o/lib/sh/profile"
	sed "s# /n$O/# /n$o/#" "$W/list" > "$W/list.$1"
	{	sleep 8
		echo "load std; bind '#U*' /n"
		echo "fn rl {pctl forkns; bind /dis/lib/dis.new /dis/lib/dis.dis; relink < /n$W/list.$1}; rl"
		echo 'ls /dis/lib | wc -l; ps > /dev/null; echo went on'
		echo 'echo halt > /dev/sysctl'
		for i in $(seq 280); do [ -f "$W/over.$1" ] && break; sleep 1; done
	} | { with_timeout 300 "$EMU" -c$1 -pheap=512m -pmain=512m -r"$o" /dis/sh.dis -l > "$W/sys.$1" 2>&1; : > "$W/over.$1"; }
}
for c in 1 0; do all $c & sys $c & done
wait

grep -v '^#' tests/relink/restarts | grep . | LC_ALL=C sort > "$W/known"
for c in 1 0; do
	for k in all sys; do
		f=$W/$k.$c; w="-c$c: "; [ $k = all ] && w="$w loaded" || w="$w in its system"
		if ! grep -aq 'went on$' "$f" || grep -aq 'panic\|Segmentation\|SIGSEGV\|signal:' "$f"; then
			echo "FAIL:$w: it did not go on"; tail -20 "$f"; rc=1
		fi
		# (one that waited for another is refused, and then replaced)
		grep -a ': replaced [1-9]' "$f" | sed 's/: replaced .*//' > "$W/in"
		grep -a 'not replaced: ' "$f" | awk -v f="$W/in" 'BEGIN { while((getline l < f) > 0) was[l] = 1 } { p = $0; sub(/: not replaced: .*/, "", p) } !(p in was)' > "$W/out"
		cat "$W/out" >> "$W/refused"
		sed -e "s#^.*/n$ROOT/\(dis/[^:]*\): not replaced: #\1 #" -e "s#/n$ROOT/##g" "$W/out" | LC_ALL=C sort -u > "$W/no"
		y=$(grep -ac ': replaced [1-9]' "$f"); x=$(wc -l < "$W/no" | tr -d ' ')
		echo "$w: $y replaced, $x refused"
		LC_ALL=C comm -23 "$W/no" "$W/known" > "$W/new"
		if [ -s "$W/new" ]; then
			cat "$W/new" >> "$W/more"
			if [ -n "$report$write" ]; then
				echo "note:$w: refused, and to be put in tests/relink/restarts:"; cat "$W/new"
			else
				echo "FAIL:$w: refused, and not in tests/relink/restarts:"; cat "$W/new"; rc=1
			fi
		else
			echo "PASS:$w: each that is refused is known to need a restart"
		fi
		# What InferNode runs by itself is not restarted without it: from the
		# first release that was made by the rules (docs/RELINK.md) none of it
		# may be refused, known or not.
		if [ $k = sys ] && [ -s "$W/no" ] && git cat-file -e "$rel:module/relink.m" 2>/dev/null; then
			echo "$([ -n "$report" ] && echo note || echo FAIL):$w: InferNode would have to be restarted for these:"; cat "$W/no"
			[ -n "$report" ] || rc=1
		fi
		[ $k = sys ] && { [ "$y" -gt 0 ] || { echo "FAIL:$w: nothing was replaced"; rc=1; }; continue; }
		if grep -q . <(grep '^cannot load' "$W/held.$c"); then
			grep '^cannot load' "$W/held.$c" | head; echo "FAIL:$w: not all were loaded"; rc=1
		fi
		[ $((y+x)) = "$n" ] || { echo "FAIL:$w: $n differ, and $((y+x)) were answered for"; grep -a "^/n$ROOT" "$f" | grep -av 'replaced' | head; rc=1; }
		LC_ALL=C comm -13 "$W/no" "$W/known" | sed 's/^/note: no longer refused: /'
	done
done
if [ -n "$write" ] && [ $rc = 0 ]; then
	{	sed -n '/^#/p' tests/relink/restarts
		echo "# release $rel"
		sed -e "s#^.*/n$ROOT/\(dis/[^:]*\): not replaced: #\1 #" -e "s#/n$ROOT/##g" "$W/refused" | LC_ALL=C sort -u
	} | awk '/^# release/ { r = $0; next } r != "" && !/^#/ && !d { print r; d = 1 } { print } END { if(!d) print r }' > "$W/r" && cp "$W/r" tests/relink/restarts
fi
[ $rc = 0 ] && echo "relink_history_test: PASS" || echo "relink_history_test: FAIL"
exit $rc
