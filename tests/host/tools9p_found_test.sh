#!/bin/sh
#
# tools9p_found_test.sh — tools the name space offers tools9p, through
# tests/tools9p/found.sh: a module bound into /dis/veltro/tools that is
# not in tools9p's table is a tool when its authority manifest,
# /lib/veltro/nsaudit/authorities/NAME, names it:
#
#  - registered when named at start, its documentation read from
#    /lib/veltro/tools, and called;
#  - a call reads what its manifest's paths= names and nothing else
#    outside the agent's grants;
#  - one in the directory at start, and one bound in later, added by
#    the control file's add;
#  - not offered: a module with no manifest, one whose manifest names
#    another tool, one whose paths= names what no agent is granted
#    (/mnt/factotum), one that grants the model service without saying
#    it sends_llm, and the built modules the table withholds (http);
#  - one that says sends_llm granted /mnt/llm.
#
# Before, a name outside the table was "unknown tool" whatever the name
# space held, so a tool could only be added by changing tools9p.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/veltro/tools9p.dis dis/veltro/tools/read.dis dis/tests/foundtool.dis dis/tests/spawnfake.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/tools9p_found_test.$$
mkdir -p "$ROOT/$T"
LOG="$ROOT/$T/log"
trap '[ -n "${FOUND_KEEP:-}" ] || rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
with_timeout 90 "$EMU" -r"$ROOT" /dis/sh.dis -c "bind -c /$T /tmp; /tests/tools9p/found.sh" \
	</dev/null >"$LOG" 2>&1 || true

failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }
f() { cat "$ROOT/$T/$1" 2>/dev/null || true; }
has() { f "$1" | grep -qx "$2"; }

grep -q '^R done' "$LOG" || { fail "the driver did not finish"; tail -30 "$LOG"; exit 1; }

if has r.tools probe && has r.tools read && has r.tools asker; then
	pass "a tool bound in with its manifest is registered beside the table's"
else
	fail "tools: $(f r.tools | tr '\n' ' ')"
fi
if f r.doc | grep -q 'probe - a tool bound in'; then
	pass "its documentation is read from /lib/veltro/tools"
else
	fail "doc: $(f r.doc)"
fi
if f r.probe | grep -q '^args=hello' && f r.probe | grep -q 'granted=yes' &&
   f r.probe | grep -q 'secret=no' && f r.probe | grep -q 'llm=no'; then
	pass "a call reads what its manifest's paths= names, and nothing else"
else
	fail "probe: $(f r.probe)"
fi
if f r.asker | grep -q 'llm=yes'; then
	pass "a tool that says it sends_llm is granted /mnt/llm"
else
	fail "asker: $(f r.asker)"
fi
for t in nomanifest wrongname badpath llmquiet; do
	if has r.tools $t; then
		fail "$t registered"
	elif grep -q "unknown tool '$t'" "$ROOT/$T/r.err"; then
		pass "$t not offered: $(grep "'$t'" "$ROOT/$T/r.err" | sed 's/.*(\(.*\)).*/\1/' | head -1)"
	else
		fail "$t: no reason given: $(f r.err | tr '\n' '|')"
	fi
done
if has r.tools2 scanned && has r.tools2 late && f r.late | grep -q '^args=there'; then
	pass "tools in the directory at start, and bound in later, are added by name"
else
	fail "added: $(f r.tools2 | tr '\n' ' ') late: $(f r.late)"
fi
if ! has r.tools2 http && ! has r.tools2 nomanifest && f r.err.http | grep -q withheld &&
   f r.err.nomanifest | grep -q 'no authority manifest'; then
	pass "a withheld module and one with no manifest are not added"
else
	fail "add refused: http=$(f r.err.http) nomanifest=$(f r.err.nomanifest) tools=$(f r.tools2 | tr '\n' ' ')"
fi

[ $failed = 0 ] || { echo "--- log"; tail -20 "$LOG"; echo "--- tools9p"; f r.err; }
exit $failed
