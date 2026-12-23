#!/bin/sh
#
# agent_stress_test.sh — what broke when agents were pushed
# (tools/gate-bench/agentstress.py, with a model that answers at once and
# does as it is told), held here at sizes that take a minute: machines
# with roots of their own, the second lending the first its agent over an
# authenticated mount encrypted with AES-256-GCM.
#
#   fidelity  what one agent says is what the other is given, both ways,
#             to 130000 bytes, with blank lines, and characters of two to
#             four bytes; none of it in clear on the wire.  (A brief past
#             32K began a turn with its first 32K, the rest refused; an
#             answer lost its blank lines and a character at every 8K.)
#   pingpong  two agents each lent the other's, that answer a message
#             with a message, stop at the limit "hops" (they never did:
#             400 messages in 30 s, each request longer than the last)
#   deadlock  the same with "ask", which waits for the answer: neither is
#             left waiting for the other (both were, until cancelled)
#   mesh      three agents each lent the other two, that ask both at each
#             message, stop of themselves, with the limit at 9 in some
#             forty turns (a count of hops alone let them go on, 2^32
#             turns before the limit; so did one kept by each session)
#   tree      four agents that each make four, all alive, each answering
#             with the count of those below it; closed, the write is
#             answered at once (the tool server and the harness did
#             nothing else for a quarter of a second an agent)
#   sessions  sixteen sessions of one harness at once each finish, with
#             results of their own (the harness waited for itself once a
#             few turns were running, and every session stopped for good)
#   soak      half a minute of random work on a machine lent another's
#             agent, the link cut now and then: every answer right (two
#             sessions that asked the lent agent at once were each given
#             the other's), nothing left on either
#   churn     agents made, asked and closed leave no directories behind
#             (some seventy each), nor their model sessions (after 128 no
#             program on the machine was given one; here the most is 8)
#   badlink   a link that corrupts, is cut, or whose far machine dies is
#             told to the waiting agent in seconds, as an error, and the
#             agent's own machine goes on
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in veltro/veltrosrv veltro/tools9p veltro/tools/agent llmsrv listen mount auth/createsignerkey auth/mkauthinfo; do
	[ -f "$ROOT/dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done
case "$(uname -s)" in
Linux) ;;
*) echo "SKIP: the rig reads /proc of a Linux host"; exit 77 ;;
esac

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
run() {
	n=$1
	shift
	(with_timeout 240 python3 "$ROOT/tools/gate-bench/agentstress.py" -o "$W/$n" "$@" > "$W/$n.txt" 2>&1; echo $? > "$W/$n.rc") &
}
run fidelity fidelity sizes=8000,12000,60000,130000
run pingpong pingpong secs=60
run badlink badlink what=flip,cut,kill
wait
run deadlock pingpong secs=60 how=ask
run mesh mesh n=3 how=ask hops=9 secs=90
run tree tree shapes=2x4
run sessions sessions n=16 steps=2 secs=150
run churn churn rounds=2 per=8 llm=8
wait
run soak soak secs=30 seed=7 cut=0.1 every=10
wait
bad=0
for n in fidelity pingpong badlink deadlock mesh tree sessions churn soak; do
	if [ "$(cat "$W/$n.rc")" = 0 ]; then
		echo "PASS: $n"
	else
		echo "FAIL: $n"
		bad=1
		cut -c1-400 "$W/$n.txt"
		tail -n 15 "$W/$n"/*.err 2>/dev/null
	fi
done
[ $bad = 0 ] || { echo "agent_stress_test: FAIL"; exit 1; }
echo "agent_stress_test: PASS"
