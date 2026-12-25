#!/bin/sh
#
# agent_tree_test.sh — agents that make agents (tools9p(4)'s agents/,
# the agent tool, docs/AGENT-TREE.md).
#
# Against the scripted model: an agent given the agent tool makes an
# agent holding only what it names (read, the fixture read-only), asks
# it, and is answered; the agent made hears the message framed as
# another agent's.  An agent asking for a tool it does not hold is
# refused in the call.  No other call's /tool has agents in it.  An agent
# given the agent tool hands work on with send and ends its turn, is told
# by a harness note when its own agent has answered, and waits for the
# answer.  Each agent's views are posted in #s (client fs, operator ctl).
#
# Through the trusted control plane: the limits are read from
# lib/veltro/limits, set live with "limit", and hold (children of one
# agent, agents in the tree); a bad limit is refused; four agents made at
# once are four; close ends an agent and every agent below it (their
# posts gone, no harness left running); an id is not used twice.  The
# maker's namespace manifest stays its own.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/veltro/tools/agent.dis dis/llmsrv.dis dis/lib/post9p.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

HERE="$ROOT/tests/host/agentloop"
WORK="$(mktemp -d)"
SERVER_PID=
EMU_PID=
SCRIPT=
cleanup() {
	[ -z "$EMU_PID" ] || kill -9 "$EMU_PID" 2>/dev/null || true
	[ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true
	[ -z "$SCRIPT" ] || rm -f "$SCRIPT"
	[ -z "${KEEP:-}" ] || cp "$WORK"/*.log "$KEEP"/ 2>/dev/null || true
	rm -rf "$ROOT/usr/agentloop" "$WORK"
}
trap cleanup EXIT HUP INT TERM

python3 -I "$HERE/mock_openai.py" "$WORK/req.log" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
while [ ! -s "$WORK/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: mock backend did not start"; exit 1; }
PORT=$(cat "$WORK/port")

rm -rf "$ROOT/usr/agentloop"
SCRIPT="$ROOT/tests/inferno/.agent-tree-test.$$.sh"
cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
mkdir -p /usr/agentloop
echo alpha > /usr/agentloop/a.txt
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
/dis/veltro/tools9p.dis -b read,list,find,search,grep,agent -p /usr/agentloop read list agent
/dis/veltro/veltrosrv.dis -p /usr/agentloop
fn turn {
	s=\`{cat /mnt/veltro/new}
	echo \$* > /mnt/veltro/\$s/input
	cat /mnt/veltro/\$s/text > /dev/null
	cat /mnt/veltro/\$s/log
}
fn spec { sed 's/^.* //' }
fn nagents { cat /mnt/toolctl/agents/ctl | wc -l }
fn nready { grep ' ready ' /mnt/toolctl/agents/ctl | wc -l }
fn newagent { echo 'tools=read' > /mnt/toolctl/agents/new }
fn procs { echo procs \`{ps | grep -i 'veltrosrv|tools9p' | wc -l} }

echo '@@ files'
p0=\`{ps | grep -i 'veltrosrv|tools9p' | wc -l}
procs
ls /mnt/toolctl/agents
ls /mnt/toolctl/tree
cat /mnt/toolctl/agents/limits

echo '@@ ask'
turn 'SCENARIO:agent_ask go'
cat /mnt/toolctl/agents/ctl
one=\`{grep '^1 ' /mnt/toolctl/agents/ctl | spec}
ls \$one
mkdir -p /n/c1 /n/o1
mount -A \$one/fs /n/c1
mount -A \$one/ctl /n/o1
echo '-- client'
ls /n/c1
echo '-- operator'
ls /n/o1
s1=\`{ls /n/o1 | grep '/[0-9]+\$' | sed 1q}
cat \$s1/text
grep 'tool read' \$s1/log
unmount /n/c1
unmount /n/o1

echo '@@ greedy'
turn 'SCENARIO:agent_greedy go'

echo '@@ probe'
turn 'SCENARIO:probe_tool go'

echo '@@ note'
turn 'SCENARIO:tree_note go'
cat /mnt/toolctl/agents/ctl
mid=\`{grep '^2 ' /mnt/toolctl/agents/ctl | spec}
mount -A \$mid/ctl /n/o1
m1=\`{ls /n/o1 | grep '/[0-9]+\$' | sed 1q}
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {
	if {! grep 'Grandchild said' \$m1/text > /dev/null} {sleep 1}
}
echo '-- middle text'
cat \$m1/text
echo '-- middle log'
cat \$m1/log
unmount /n/o1

echo '@@ limits'
echo limit children 1 > /mnt/toolctl/ctl
cat /mnt/toolctl/agents/limits
echo before \`{nagents}
newagent
echo after \`{nagents}
echo limit children 9 > /mnt/toolctl/ctl
echo limit agents 4 > /mnt/toolctl/ctl
newagent
echo raised \`{nagents}
newagent
echo tree \`{nagents}
echo close 2 > /mnt/toolctl/agents/ctl
sleep 1
newagent
newagent
echo freed \`{nagents}
newagent
echo limit agents 16 > /mnt/toolctl/ctl
sh -c 'echo limit bogus 3 > /mnt/toolctl/ctl'
sh -c 'echo limit agents many > /mnt/toolctl/ctl'
sh -c 'echo limit agents -1 > /mnt/toolctl/ctl'
cat /mnt/toolctl/agents/limits

echo '@@ type'
sh -c 'echo ''tools=read type=nonesuch'' > /mnt/toolctl/agents/new'
sh -c 'echo ''tools=read type=../system'' > /mnt/toolctl/agents/new'
echo 'tools=read type=explore' > /mnt/toolctl/agents/new
ty=\`{grep ' ready ' /mnt/toolctl/agents/ctl | sed 1q | spec}
tid=\`{grep ' ready ' /mnt/toolctl/agents/ctl | sed 1q | sed 's/ .*//'}
mount -A \$ty/ctl /n/o1
ts=\`{cat /n/o1/new}
cat /n/o1/\$ts/ctl
unmount /n/o1
echo close \$tid > /mnt/toolctl/agents/ctl

echo '@@ parallel'
newagent &
newagent &
newagent &
newagent &
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {
	if {! ~ \`{nready} 8} {sleep 1}
}
cat /mnt/toolctl/agents/ctl

echo '@@ manifest'
echo '-- its own'
cat /tmp/veltro/.ns/manifest
echo '-- of agents'
cat /tmp/veltro/.ns/manifest.agent.*

echo '@@ close'
procs
for i in \`{cat /mnt/toolctl/agents/ctl | sed 's/ .*//'} { echo close \$i > /mnt/toolctl/agents/ctl }
sleep 1
echo left \`{nagents}
echo posts \`{ls '#s' | grep agent | wc -l}
# a close is answered before the last of its processes has gone
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 {
	if {! ~ \`{ps | grep -i 'veltrosrv|tools9p' | wc -l} \$p0} {sleep 1}
}
procs
sh -c 'echo close 1 > /mnt/toolctl/agents/ctl'
newagent
cat /mnt/toolctl/agents/ctl

echo '@@ revoke'
echo close 1 > /mnt/toolctl/agents/ctl
for i in \`{cat /mnt/toolctl/agents/ctl | sed 's/ .*//'} { echo close \$i > /mnt/toolctl/agents/ctl }
sleep 1
turn 'SCENARIO:agent_ask go'
turn 'SCENARIO:tree_note go'
sleep 5
cat /mnt/toolctl/agents/ctl
# the two just made and the one the second made: ids follow one another
pre=\`{sed 1q /mnt/toolctl/agents/ctl | spec | sed 's/[0-9]+\$//'}
kids=()
for i in 13 14 15 16 17 { if {ftest -e \$pre^\$i/ctl} {kids=\$kids \$pre^\$i} }
fn asked {	# each agent, a grandchild among them, told to read the file
	echo '-- '\$1
	for k in \$kids {
		mount -A \$k/ctl /n/o1
		s=\`{cat /n/o1/new}
		echo 'SCENARIO:kid_read go' > /n/o1/\$s/input
		cat /n/o1/\$s/text > /dev/null
		echo read: \`{grep 'tool read: done' /n/o1/\$s/log}
		unmount /n/o1
	}
}
asked before
echo unbindpath /usr/agentloop > /mnt/toolctl/ctl
echo paths \`{grep agentloop /mnt/toolctl/paths}
asked after
echo DRIVER_DONE
EOF
chmod +x "$SCRIPT"

OPENAI_API_KEY=test "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$SCRIPT")" > "$WORK/emu.log" 2>&1 &
EMU_PID=$!
i=0
while kill -0 "$EMU_PID" 2>/dev/null && [ "$i" -lt 180 ]; do
	grep -q '^DRIVER_DONE$' "$WORK/emu.log" 2>/dev/null && break
	sleep 1
	i=$((i + 1))
done
kill -9 "$EMU_PID" 2>/dev/null || true
wait "$EMU_PID" 2>/dev/null || true
EMU_PID=

LOG="$WORK/emu.log"
FAILED=0
section() {	# name: the lines between @@ name and the next @@
	awk -v s="@@ $1" '$0 == s {p=1; next} /^@@ / {p=0} p' "$LOG"
}
expect() {	# description, section, pattern
	if section "$2" | grep -q -- "$3"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1 (section $2 lacks /$3/)"
		FAILED=$((FAILED + 1))
	fi
}
expectnot() {
	if section "$2" | grep -q -- "$3"; then
		echo "FAIL: $1 (section $2 has /$3/)"
		FAILED=$((FAILED + 1))
	else
		echo "PASS: $1"
	fi
}
pycheck() {	# description, python body over allu (every user and tool message)
	if python3 -I -c "import json,sys
reqs=[json.loads(l)['body']['messages'] for l in open(sys.argv[1])]
def users(m):
    out=[]
    for x in m:
        c=x.get('content','')
        if isinstance(c,list): c=' '.join(p.get('text','') for p in c if isinstance(p,dict))
        if x.get('role') in ('user','tool'): out.append(str(c))
    return out
allu=[u for m in reqs for u in users(m)]
$2" "$WORK/req.log"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1"
		FAILED=$((FAILED + 1))
	fi
}

grep -q '^DRIVER_DONE$' "$LOG" || { echo "FAIL: driver did not finish"; tail -40 "$LOG"; exit 1; }

for f in new ctl limits; do
	expect "the control plane has agents/$f" files "/agents/$f\$"
done
expect "and the tree file" files '^/mnt/toolctl/tree$'
expect "the limits are read from lib/veltro/limits" files '^agents 16$'
expect "both of them" files '^children 4$'

expect "an agent makes an agent" ask 'tool agent: done, agent 1 made'
expect "asks it, and is answered" ask 'agent 1 answered:\\nIt says alpha'
expect "and goes on" ask 'turn done stop=end_turn'
expect "the agent made is listed, ready, with its posted name" ask '^1 ready #sagent\.[0-9]*\.1$'
expect "its client view is posted" ask '/fs$'
expect "and its operator view" ask '/ctl$'
expect "the client view has its session" ask '^/n/c1/[0-9]'
expectnot "and no operator file" ask '^/n/c1/[0-9]*/\(approve\|note\|context\)$'
expect "the operator view has its words, headed agent" ask '^== agent$'
expect "the agent made used its own read" ask 'tool read: done'
pycheck "the agent made heard the message as its maker's, and not the user's" \
	'sys.exit(0 if any(u.startswith("[harness: what follows is from the agent that made you, not from the user") and "SCENARIO:kid_read go" in u for u in allu) else 1)'

expect "a tool it does not hold is refused in the call" greedy 'denied tool exec (not in delegation budget)'
expectnot "and nothing is made for it" greedy 'agent [0-9]* made'

expect "another call's /tool is listed" probe 'tool list: done'
expectnot "without agents" probe 'tool list: done.*agents'
expectnot "or the tree file" probe 'tool list: done.*tree'
expect "and agents/ctl cannot be read from it" probe 'tool read: done.*\(not exist\|does not\|not found\|cannot\)'

expect "a middle agent is made with the agent tool" note '^2 ready'
expect "it makes its own agent" note 'tool agent: done, agent 3 made'
expect "hands it the work with send" note 'tool agent: done, sent to agent 3'
expect "is told by a harness note when it has answered" note '^== note$'
expect "the note says which agent and how to read it" note "agent 3 has answered your last message to it: 'agent wait 3'"
expect "and waits for the answer" note 'agent 3 answered:\\nIt says alpha, slowly'
expect "and says so" note 'Grandchild said alpha'
pycheck "the note reached the model as the harness's" \
	'sys.exit(0 if any(u.startswith("[harness note]\nagent 3 has answered") for u in allu) else 1)'

expect "a limit is set live" limits '^children 1$'
expect "the children limit holds" limits 'limit reached: [0-9]* children of this agent alive (limit children 1)'
expect "raised, it allows one more" limits '^raised 3$'
expect "the agents limit holds across the tree, a grandchild counted" limits 'limit reached: 4 agents alive in this tree (limit agents 4)'
expect "and nothing was made past it" limits '^tree 3$'
expect "closing an agent gives back it and the agent it made" limits '^freed 4$'
expect "and the limit holds again" limits 'limit reached: 4 agents alive in this tree'
expect "an unknown limit is refused" limits 'usage: limit agents|children'
expect "a word is no number" limits 'limit: not a number: many'
expect "nor a negative one" limits 'limit: not a number: -1'

n=$(section parallel | grep -c ' ready #s' || true)
if [ "$n" -eq 8 ]; then echo "PASS: four made at once are four"; else echo "FAIL: four made at once are four ($n of 8 listed)"; FAILED=$((FAILED + 1)); fi
expectnot "none failed" parallel 'agent not made'

expect "an agent type that is none is refused" type 'no such agent type: nonesuch'
expect "and one that is a path" type 'no such agent type: \.\./system'
expect "an agent made with type= has that persona" type 'persona=explore'

# an agent's harness wrote its own over its maker's, which is what
# Lucifer's context zone shows the user of the agent they talk to
if section manifest | sed '/^-- of agents/q' | grep -q '^path=/usr/agentloop '; then
	echo "PASS: the manifest of an agent that made others is still its own"
else
	echo "FAIL: the manifest of an agent that made others is still its own"; FAILED=$((FAILED + 1))
fi
if [ "$(section manifest | sed '1,/^-- of agents/d' | grep -c '^path=/dev/time ')" -ge 8 ]; then
	echo "PASS: and each agent made has one"
else
	echo "FAIL: and each agent made has one"; FAILED=$((FAILED + 1))
fi

expect "every agent closed, none is left" close '^left 0$'
expect "nor any post" close '^posts 0$'
n=$(section revoke | sed -n '/^-- before/,/^paths/p' | grep -c 'done, .*alpha')
if [ "$n" -eq 3 ]; then
	echo "PASS: two agents and one of theirs read what the path given them has"
else
	echo "FAIL: two agents and one of theirs read what the path given them has ($n)"; FAILED=$((FAILED + 1))
fi
if section revoke | grep -q '^paths$' &&
   [ "$(section revoke | sed '1,/^-- after/d' | grep -c '^read: .*does not exist')" -eq 3 ]; then
	echo "PASS: the path taken from their maker is gone from all three"
else
	echo "FAIL: the path taken from their maker is gone from all three"; FAILED=$((FAILED + 1))
fi
expect "an id closed is not known" close 'no agent 1 of this agent'
expectnot "and is not used again" close '^1 ready'
expect "a new agent takes a new id" close '^12 ready'

# no tool server or harness left: the count after closing is the one
# before any agent was made
p0=$(section files | sed -n 's/^procs //p')
p1=$(section close | sed -n 's/^procs //p' | sed -n 1p)
p2=$(section close | sed -n 's/^procs //p' | sed -n 2p)
if [ -n "$p0" ] && [ "$p2" = "$p0" ] && [ "$p1" -gt "$p0" ]; then
	echo "PASS: closing ends their tool servers and harnesses ($p0 before, $p1 with agents, $p2 after)"
else
	echo "FAIL: closing ends their tool servers and harnesses ($p0 before, $p1 with agents, $p2 after)"
	FAILED=$((FAILED + 1))
fi

[ "$FAILED" -eq 0 ] || { tail -80 "$LOG"; echo "agent_tree_test: $FAILED failed"; exit 1; }
echo "agent_tree_test: PASS"
