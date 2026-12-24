#!/bin/sh
#
# tests/host/selfbuild_test.sh
#
# InferNode builds Charon from inside: in a copy of the tree, one
# emulator, given only what is in it, runs appl/cmd/mk/selfbuild over
# the compiler, the JavaScript engine, the page engine and Charon (its
# own sh, mk and limbo; no host command), every module made is the one
# the host's build made, byte for byte, and then Charon's page tests and
# a script run on them. A directory with an error in it is a failure
# said, not passed over. (limbo_parity_test.sh compares the compilers
# over every source; this is that a build can be driven from there: the
# mkfiles had two recipes in the host's shell, and mk inside said what
# failed and then exited as though all were well.) So is one that has
# given up its devices, as a source not trusted is built.
# SELFBUILD_ALL=1 builds the whole tree instead (some four minutes).
#
# Skips (exit 77) with no emulator, or no built dis/.
#
. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f dis/mk.dis ] && [ -f dis/limbo.dis ] || { echo "SKIP: dis/ not built"; exit 77; }

TIMEOUT=${TIMEOUT:-900}
rc=0
fail() { echo "FAIL: $*"; rc=1; }
pass() { echo "PASS: $*"; }

W=$ROOT/tmp/selfbuild_test.$$
mkdir -p "$W/tmp" || { echo "SKIP: cannot make $W"; exit 77; }
trap 'rm -rf "$W"' EXIT INT TERM
for f in appl module mkfiles mkconfig lib fonts icons locale services tests usr dev env chan net nvfs prog n mnt tool fd xenith acme dis; do
	[ -e "$f" ] && cp -pR "$f" "$W/"
done
find "$W/appl" "$W/tests" -name '*.dis' -exec rm -f {} +
mkdir -p "$W/bad/good" "$W/bad/sub"
printf '<../mkconfig\nDIRS=good sub\n<$ROOT/mkfiles/mksubdirs\n' > "$W/bad/mkfile"
printf '<../../mkconfig\nTARG=bad.dis\nDISBIN=$ROOT/dis\nMODULES=\nSYSMODULES=\n<$ROOT/mkfiles/mkdis\n' > "$W/bad/sub/mkfile"
echo 'implement Bad; this is not limbo' > "$W/bad/sub/bad.b"
sed "s/bad.dis/good.dis/" "$W/bad/sub/mkfile" > "$W/bad/good/mkfile"
cat > "$W/bad/good/good.b" <<'EOF'
implement Good;
include "sys.m";
include "draw.m";
Good: module { init: fn(nil: ref Draw->Context, nil: list of string); };
init(nil: ref Draw->Context, nil: list of string) {}
EOF

dirs="appl/cmd/limbo appl/lib/js appl/lib/web appl/charon"
[ -n "${SELFBUILD_ALL:-}" ] && dirs=
touch "$W/start"; sleep 1

inside() { with_timeout "$TIMEOUT" "$EMU" -c1 -pheap=1024m -pmain=1024m -r"$W" /dis/sh.dis -c "$1; echo halt > /dev/sysctl" 2>&1 < /dev/null | grep -v '^fs: '; }

out=$(inside "sh /appl/cmd/mk/selfbuild -a $dirs")
if echo "$out" | grep -q '^selfbuild: done$'; then
	pass "built from inside: ${dirs:-the whole tree}"
else
	fail "selfbuild did not finish: $(echo "$out" | tail -4 | tr '\n' ' ')"
fi
new=$(cd "$W/dis" && find . -name '*.dis' -newer ../start | sort)
n=$(echo "$new" | grep -c dis)
bad=
for f in $new; do cmp -s "dis/$f" "$W/dis/$f" || bad="$bad $f"; done
if [ "$n" -gt 20 ] && [ -z "$bad" ]; then
	pass "its $n modules are the host build's, byte for byte"
else
	fail "$n modules made, different from the host's:$bad"
fi
for m in limbo.dis lib/js/js.dis lib/web/layout.dis lib/web/browser.dis wm/charon.dis; do
	echo "$new" | grep -q "^./$m\$" || fail "$m was not built"
done

echo 'print([1, 2, 3].map(x => x ** 2).join() + " " + "\u{1F680}".length);' > "$W/tmp/t.js"
case $(inside '/dis/js.dis /tmp/t.js') in
"1,4,9 2")	pass "the JavaScript engine it built runs a script" ;;
*)	fail "the JavaScript engine it built" ;;
esac
out=$(inside '/dis/tests/web_page_test.dis')
if echo "$out" | grep -q ' passed$' && ! echo "$out" | grep -q '^--- FAIL'; then
	pass "Charon's page tests on it: $(echo "$out" | tail -1)"
else
	fail "Charon's page tests on it: $(echo "$out" | grep -A3 -- '--- FAIL' | head -4 | tr '\n' ' ')"
fi
out=$(inside 'sh /appl/cmd/mk/selfbuild bad')
if echo "$out" | grep -q 'selfbuild: failed in bad' && [ -f "$W/dis/good.dis" ] && ! echo "$out" | grep -q 'parse error'; then
	pass "a source with an error in it, a directory down, is a failed build"
else
	fail "a source with an error in it passed"
fi
# with its devices given up, as a build that is not trusted is run: mk
# opened its wait file as #p, by the device's name, and could wait for nothing
rm -f "$W/dis/good.dis"
out=$(inside "load std; pctl nodevs; sh /appl/cmd/mk/selfbuild -a bad/good; if {ftest -e '#c/time'} {echo has devices}")
if echo "$out" | grep -q '^selfbuild: done$' && [ -f "$W/dis/good.dis" ] && ! echo "$out" | grep -q 'wait\|has devices'; then
	pass "a build with its devices given up (pctl nodevs)"
else
	fail "a build with its devices given up: $(echo "$out" | tail -4 | tr '\n' ' ')"
fi
exit $rc
