#!/bin/sh
# A page's script engine makes no Dis code and has no C of its own.
#
# The compiled tier (appl/lib/js/jsjit.b) turns a script's functions into
# Dis modules.  That is for scripts the user trusts (js -J, Js->jit); a
# page's must never reach it.  This holds the structure that keeps it so:
#   - js.dis has no code generator in it and does not load Dis
#   - the tier is a module of its own, loaded by jstier.b only when asked
#   - nothing in the environment turns it on
#   - an engine with a DOM locks it off, and its name space has no /tmp
#   - the emulator has no JavaScript kernel in C ($Jskern, removed)
#   - asked for, the tier still compiles (so the checks above are not
#     passing because it is broken)
# No display needed.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}
cd "$ROOT" || exit 1
fail=0
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
J=appl/lib/js

# source
grep -q '^include "jsjit.b"' $J/js.b && bad "js.b includes the code generator" || ok "js.b does not include jsjit.b"
grep -q 'include "dis.m"' $J/js.b $J/jstier.b && bad "the engine includes dis.m" || ok "the engine does not include dis.m"
head -1 $J/jsjit.b | grep -q '^implement Jsjit;' && ok "jsjit.b is a module of its own" || bad "jsjit.b is not its own module"
if grep -n 'writeobj\|Dis->I[A-Z]' $J/*.b | grep -v "^$J/jsjit.b:" | grep -q .; then bad "Dis code is made outside jsjit.b"; else ok "only jsjit.b makes Dis code"; fi
n=$(grep -c 'load Jsjit' $J/*.b | awk -F: '{s+=$2} END{print s}')
[ "$n" = 1 ] && grep -q 'load Jsjit' $J/jstier.b && ok "the tier is loaded in one place" || bad "the tier is loaded in $n places"
grep -rq '/env/jsjit"' $J appl/cmd/js.b && bad "/env/jsjit turns the tier on" || ok "no environment switch for the tier"
grep -q 'jitnever();' $J/jsdom.b && ok "an engine with a DOM locks the tier off" || bad "jsdom.b does not call jitnever()"
grep -q 'memfs\|"/tmp"' $J/jsdom.b && bad "a page's name space has a /tmp again" || ok "a page's name space has no /tmp"
if ls libinterp/jskern*.c libinterp/jskern*.m $J/jskern.m >/dev/null 2>&1 || grep -rqi 'jskern' libinterp/mkfile emu/*/emu emu/*/emu-g $J/mkfile $J/*.b 2>/dev/null; then
	bad "the emulator has a JavaScript kernel in C"
else
	ok "no JavaScript kernel in C"
fi

# the built engine
if [ -f dis/lib/js/js.dis ]; then
	if strings dis/lib/js/js.dis | grep -q 'writeobj\|/dis/lib/dis\.dis\|/tmp/\.jsjit'; then
		bad "js.dis has the code generator in it"
	else
		ok "js.dis has no code generator"
	fi
else
	echo "SKIP: js.dis is not built"
fi

EMU=${EMU:-}
if [ -z "$EMU" ]; then
	for e in emu/Linux/o.emu emu/MacOSX/o.emu; do [ -x "$e" ] && EMU=$e && break; done
fi
if [ -n "$EMU" ] && [ -f dis/tests/js/jsfuzz.dis ]; then
	out=$(timeout 300 "$EMU" -c1 -r"$ROOT" /tests/js/jsfuzz.dis -n 40 -s 1 2>&1 | tail -1)
	case "$out" in
	*" 0 different; "[1-9]*" functions compiled, 0 refused"*) ok "asked for, the tier compiles: $out" ;;
	*) bad "the tier, asked for: $out" ;;
	esac
else
	echo "SKIP: no emulator or jsfuzz.dis"
fi

[ $fail = 0 ] && echo "ALL PASS" || echo "SOME FAILED"
exit $fail
