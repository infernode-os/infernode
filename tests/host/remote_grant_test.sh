#!/bin/sh
#
# remote_grant_test.sh — a tree mounted from another machine, granted to
# an agent (#1773), and what is said of an agent's grants (#1774, #1775),
# through tests/grants/remote.sh: an export over an authenticated,
# encrypted connection on the loopback, mounted at /n/branch.
#
#  - not granted, a tool call has no /n/branch; after 'bindpath
#    /n/branch ro' it reads it, /n lists it and nothing else, and after
#    unbindpath it is gone (the grant was taken and never reached the
#    tools: /n was empty);
#  - granted to be read, it is not written: the export would take the
#    write, the mount's user being the owner; the far files are as they
#    were;
#  - a home's keyring in the far tree is empty, the rest of it there;
#  - a grant of a directory in it shows that directory alone;
#  - granted to be written, writes are staged and the far file is as it
#    was;
#  - nsaudit says which grants a tool call's name space does not have (it
#    listed them as had), and marks none that it has; /n/Local, which on
#    a host that folds case is the host's files, is not granted;
#  - veltrosrv -p a -p b grants both, and -t a -t b both tools (the last
#    replaced the rest);
#  - the nscaps record holds the tools and paths, and the sysprompt
#    record begins with the prompt (nscaps was "TOOLS:" alone and the
#    rest began the prompt's).
#
set -e
. "$(dirname "$0")/common.sh"
. "$(dirname "$0")/freeport.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/nsaudit.dis dis/ventisrv.dis dis/auditget.dis dis/llmsrv.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/remote_grant_test.$$
D="$ROOT/$T"
mkdir -p "$D"
LOG="$D/log"
MOCK=
cleanup() {
	[ -z "$MOCK" ] || kill "$MOCK" 2>/dev/null || true
	[ -n "${KEEP:-}" ] || rm -rf "$D"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

python3 -I "$ROOT/tests/host/agentloop/mock_openai.py" "$D/req.log" > "$D/llmport" 2> "$D/mock.log" &
MOCK=$!
i=0
while [ ! -s "$D/llmport" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$D/llmport" ] || { echo "FAIL: the scripted model did not start"; exit 1; }

cd "$ROOT"
OPENAI_API_KEY=test with_timeout 180 "$EMU" -r"$ROOT" /dis/sh.dis -c "bind -c /$T /tmp
port=$(freeport)
vport=$(freeport)
llm=http://127.0.0.1:$(cat "$D/llmport")/v1
run /tests/grants/remote.sh" </dev/null >"$LOG" 2>&1 || true

failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }
f() { cat "$D/$1" 2>/dev/null || true; }
one() { f "$1" | tr '\n' '|' | cut -c1-300; }
# has NAME PATTERN / hasnt NAME PATTERN: the result file (not) matching;
# hasnt wants the file to have something in it.
has() { f "$1" | grep -qE -- "$2"; }
hasnt() { [ -s "$D/$1" ] && ! has "$1" "$2"; }

grep -q '^R done' "$LOG" || { fail "the driver did not finish"; tail -30 "$LOG"; exit 1; }
has r.operator '^note$' || { fail "the operator's own mount does not work: $(one r.operator)"; tail -30 "$LOG"; exit 1; }

if hasnt r.before '^ *[0-9]*[: 	]*note$' && has r.ro 'note$'; then
	pass "a tree mounted at /n/branch is read by a tool once granted, not before"
else
	fail "before: $(one r.before); granted: $(one r.ro)"
fi
if has r.rolist branch && hasnt r.rolist 'ungranted|second|local' && hasnt r.ungranted private; then
	pass "/n has the granted tree and no other"
else
	fail "/n: $(one r.rolist); ungranted: $(one r.ungranted)"
fi
if has r.rowrite '[Ee]rror' && has r.rocreate '[Ee]rror' && [ ! -e "$D/branch/new.txt" ] && [ "$(f branch/note.txt)" = note ]; then
	pass "granted to be read, it takes no write and no new file"
else
	fail "write: $(one r.rowrite); create: $(one r.rocreate); far file: $(one branch/note.txt)"
fi
if hasnt r.rocred secret && has r.rodoc letter; then
	pass "a home's keyring in the far tree is hidden, the rest of it there"
else
	fail "keyring: $(one r.rocred); doc: $(one r.rodoc)"
fi
if hasnt r.after 'note$'; then
	pass "gone after unbindpath"
else
	fail "after unbindpath: $(one r.after)"
fi
if has r.deep 'deep$' && has r.deeptop sub && hasnt r.deeptop 'note|usr'; then
	pass "a grant of a directory in it shows that directory alone"
else
	fail "deep: $(one r.deep); /n/branch: $(one r.deeptop)"
fi
if has r.rwread staged && [ "$(f branch/note.txt)" = note ]; then
	pass "granted to be written, a write is staged and the far file is as it was"
else
	fail "write: $(one r.rwwrite); read: $(one r.rwread); far file: $(one branch/note.txt)"
fi

if has a.ro '^  /n/branch$' && hasnt a.ro 'NOT IN|GRANT_NOT_EFFECTIVE' && hasnt a.ro.m 'effective=no|GRANT_NOT_EFFECTIVE'; then
	pass "nsaudit lists a grant the tools have"
else
	fail "nsaudit: $(f a.ro | grep -E '/n/|NOT' | tr '\n' '|')"
fi
if has a.absent '/n/second/absent .*NOT IN THE TOOLS' && has a.absent '/n/Local .*NOT IN THE TOOLS' &&
   has a.absent.m '^reads_fs=/n/second/absent.effective=no$' &&
   has a.absent.m '^violation=GRANT_NOT_EFFECTIVE.severity=medium' && has a.reach.m '^effective=no$'; then
	pass "nsaudit says which grants the tools do not have"
else
	fail "nsaudit: $(f a.absent | grep -E '/n/|NOT' | tr '\n' '|'); reach: $(one a.reach.m)"
fi

if has r.paths '^/n/branch ro$' && has r.paths '^/n/second ro$' && has r.tools '^read$' && has r.tools '^list$' && hasnt r.tools '^write$'; then
	pass "each -p and each -t of veltrosrv adds to the ones before it"
else
	fail "paths: $(one r.paths); tools: $(one r.tools)"
fi
if has p.nscaps '^TOOLS:' && has p.nscaps '^read$' && has p.nscaps '^list$' && has p.nscaps '^/n/branch ro$' && has p.nscaps '^/n/second ro$'; then
	pass "the nscaps record holds the tools and paths"
else
	fail "nscaps: $(one p.nscaps)"
fi
if [ -s "$D/p.sysprompt" ] && ! head -n 1 "$D/p.sysprompt" | grep -qx read &&
   [ "$(head -c 60 "$D/p.sysprompt")" = "$(python3 -I -c 'import json,sys
b=json.loads(open(sys.argv[1]).readline())["body"]["messages"][0]["content"]
b=b if isinstance(b,str) else "".join(p.get("text","") for p in b)
sys.stdout.write(b[:60])' "$D/req.log")" ]; then
	pass "the sysprompt record begins with the prompt the model was sent"
else
	fail "sysprompt: $(one p.sysprompt)"
fi

if [ $failed != 0 ]; then
	echo "--- emulator output:"
	tail -40 "$LOG"
	exit 1
fi
echo "remote_grant_test: PASS"
