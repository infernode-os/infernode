#!/bin/sh
#
# devip_net1_test.sh - the emulator's second IP stack, #I1 (ip(3)): a
# network of the host's other than its default, as a phone's cellular
# data beside its Wi-Fi (emu/Android/netbridge.c binds #I1's sockets
# to it).
#
# On a host with no second network #I1 is refused, saying so, and #I0
# is as it was.  With INFERNODE_NET1_FAKE (#I1's sockets bound to
# nothing, the host's default), #I1 is a stack of its own: its own tcp
# and udp, a dial from it reaching a listener on #I0 over the loopback,
# the dialler's conversation in #I1's table and not #I0's, and #I0's
# not in #I1's.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }

W="$ROOT/tmp/devip_net1_test.$$"
rm -rf "$W"
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT
PORT=$(freeport)

fail=0
pass() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }

out=$(with_timeout 30 "$EMU" -r"$ROOT" /dis/sh.dis -c "
	ls '#I1' >[2=1]
	echo I0 \`{ls '#I0'}
" 2>&1 < /dev/null || true)
case "$out" in
*"no such network on this host"*) pass "no second network: #I1 refused, saying so" ;;
*) bad "no second network: #I1 not refused: $out" ;;
esac
case "$out" in
*"I0 #I0/tcp #I0/udp"*|*"I0 #I0/ndb #I0/tcp #I0/udp"*|*"I0 "*tcp*udp*) pass "#I0 as it was ($(echo "$out" | sed -n 's/^I0 //p'))" ;;
*) bad "#I0: $out" ;;
esac

cat > "$W/run.sh" <<RUN
load std expr
run /tests/inferno/serveon.rc
echo I1 \`{ls '#I1'}
# a listener on #I0, the loopback
fn sink { listen -A \$1 {cat > /dev/null} }
announce $PORT sink
echo PORT \$port
# a dial from #I1
<> '#I1/tcp/clone' {
	n=\`{read}
	echo connect 127.0.0.1!\$port > '#I1/tcp/'^\$n^'/ctl'
	sleep 1
	echo DIAL \$n \`{cat '#I1/tcp/'^\$n^'/status'}
	echo REMOTE \`{cat '#I1/tcp/'^\$n^'/remote'}
	echo I1CONV \`{for c in \`{ls '#I1/tcp'} {if {! ~ \$c *clone *stats} {cat \$c/remote}}}
	echo I0CONV \`{for c in \`{ls '#I0/tcp'} {if {! ~ \$c *clone *stats} {cat \$c/local \$c/remote}}}
}
RUN
out=$(INFERNODE_NET1_FAKE=1 with_timeout 40 "$EMU" -r"$ROOT" /dis/sh.dis -c "run /tmp/devip_net1_test.$$/run.sh" 2>&1 < /dev/null || true)
[ -n "${VERBOSE:-}" ] && echo "$out"
# where the listener announced (the port chosen, or one after it)
PORT=$(echo "$out" | sed -n 's/^PORT //p')
[ -n "$PORT" ] || { bad "the listener on #I0 announced on no port: $out"; exit 1; }
case "$(echo "$out" | sed -n 's/^I1 //p')" in
*"#I1/tcp"*"#I1/udp"*) pass "#I1 has its own tcp and udp" ;;
*) bad "#I1's files: $out" ;;
esac
case "$(echo "$out" | sed -n 's/^DIAL //p')" in
*Established*) pass "a dial from #I1 reaches a listener on #I0 ($(echo "$out" | sed -n 's/^REMOTE //p'))" ;;
*) bad "a dial from #I1: $out" ;;
esac
i1=$(echo "$out" | sed -n 's/^I1CONV //p')
i0=$(echo "$out" | sed -n 's/^I0CONV //p')
case "$i1" in
*"127.0.0.1!$PORT"*) pass "the dialler's conversation is #I1's ($i1)" ;;
*) bad "#I1's conversations: '$i1'" ;;
esac
# #I0 has the listener and the conversation it accepted (local port
# PORT); #I1's dialler (remote port PORT) is not among them: the
# listing is pairs of local and remote
case "$i0" in
*"!$PORT"*) ;;
*) bad "#I0 has no listener on $PORT: '$i0'" ;;
esac
dialers=$(echo "$i0" | awk -v p="!$PORT" '{for(i=2;i<=NF;i+=2) if($i ~ p"$") n++} END{print n+0}')
if [ "$dialers" -eq 0 ]; then
	pass "#I0 has the listener's side only, not #I1's dialler"
else
	bad "#I1's dialler is in #I0's table: '$i0'"
fi
exit $fail
