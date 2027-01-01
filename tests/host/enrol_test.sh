#!/bin/sh
#
# lib/sh/enrol: a code (an account of logind(8)'s) made a machine's
# certificate, its addresses and its release keys, over the loopback, one
# emulator the server and others the machines.
#	sh tests/host/enrol_test.sh [1 | 0]	# compiled, interpreted; both without
#
. "$(dirname "$0")/common.sh"
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
if nc -z 127.0.0.1 6673 2>/dev/null; then echo "SKIP: port 6673 (inflogin) is taken"; exit 77; fi
T=enrol.$$; D=$ROOT/tmp/$T; I=/tmp/$T; port=17360
rc=0; pids=; m=server
trap 'kill -9 $pids 2>/dev/null; rm -rf "$D"' EXIT
trap 'exit 1' INT TERM HUP
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; tail -n 4 "$D/$m.out" "$D/server.out" 2>/dev/null | cut -c1-200; rc=1; }
is() { what=$1; shift; if "$@"; then pass "$what"; else fail "$what"; fi; }
code=abcd2345efgh6789jkmn2345; other=zzzz2345efgh6789jkmn2345; third=yyyy2345efgh6789jkmn2345; near=near2345efgh6789jkmn2345

# what the server has: accounts, two keys, and an address each way
server() { cat > "$D/server.sh" <<M
load std file2chan
bind -a '#I' /net; ndb/cs
mkdir -p /keydb /mnt/keys /mnt/audit
bind -c $I/keydb /keydb; bind -c $I/codes /mnt/keys
if {! ftest -e /keydb/signerkey} {
	> /keydb/signerkey; auth/createsignerkey -f /keydb/signerkey updates
	auth/mkauthinfo -k 'key='^/keydb/signerkey server $I/server
	auth/mkauthinfo -k 'key='^/keydb/signerkey release $I/k1; auth/mkauthinfo -k 'key='^/keydb/signerkey spare $I/k2
	mkdir -p $I/pub/keys
	for k in k1 k2 {h=\`{sha1sum -2 384 < $I/\$k}; cp $I/\$k $I/pub/keys/\$h; chmod 644 $I/pub/keys/\$h; echo \$h > $I/\$k.h}
	echo tcp!127.0.0.1!$port tcp!127.0.0.1!17361 > $I/pub/from
	> $I/ctl; bind $I/ctl /dev/consctl
	for c in $code $other $third $near {
		n=\`{echo \$c | sed 's/^(........).*/\1/'}; s=\`{echo \$c | sed 's/^........//'}
		mkdir /mnt/keys/\$n; > /mnt/keys/\$n/secret; echo 0 > /mnt/keys/\$n/expire
		{echo \$s; echo \$s; echo 31122035} | auth/changelogin \$n > /dev/null
	}
}
memfs /mnt/audit
file2chan /mnt/audit/log {rread ''} {echo audit \`{fetchwdata}; rwrite}
listen -t -A tcp!127.0.0.1!inflogin {auth/logind&}
mkdir -p /n/remote; memfs /n/remote; bind -a $I/pub /n/remote
logfile -64 /n/remote/event
post -r pub$port /n/remote &
sleep 1; mkdir -p /n/pub; mount -A '#spub'^$port^/fs /n/pub
listen -k $I/server tcp!127.0.0.1!$port {export /n/pub}
echo ready
M
"$EMU" -c$c -r"$ROOT" /dis/sh.dis "$I/server.sh" > "$D/server.out" 2>&1 < /dev/null & pids="$pids $!"
n=100; until grep -q '^ready' "$D/server.out"; do kill -0 $! 2>/dev/null || n=0; n=$((n-1)); [ $n -gt 0 ] || { fail "the server starts"; exit 1; }; sleep .2; done; }
# machine dir args...: enrol run in an emulator of its own
machine() { m=$1; o=${m%%/*}; [ "$o" = file ] && o=n; shift; with_timeout 60 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "load std; bind -a '#I' /net; ndb/cs; bind $I/lib /lib/dist; distdir='#U*'^$D/$m; {sh /lib/sh/enrol $*} ; echo status '<'\$status'>'; echo halt > /dev/sysctl" > "$D/$o.out" 2>&1 < /dev/null; }
has() { grep -qE -- "$2" "$D/$1.out"; }
nothing() { [ ! -e "$D/$1/on" ] && [ ! -e "$D/$1/cert" ]; }

for c in ${1:-1 0}; do
	rm -rf "$D"; mkdir -p "$D/keydb" "$D/codes" "$D/lib"
	server
	echo "1 release=$(cat "$D/k1.h") recovery=$(cat "$D/k2.h")" > "$D/lib/keys"
	s=tcp!127.0.0.1!$port

	machine m1 $s "ABCD-2345-EFGH-6789-JKMN-2345"
	is "-c$c: a code, as a person types it: enrolled" has m1 '^enrolled as abcd2345\.'
	is "-c$c: certificate, addresses, keys, and releases asked for" sh -c "cd $D/m1 && grep -q '^abcd2345$' cert && cmp -s from ../pub/from && cmp -s keys.1/release ../k1 && cmp -s keys.1/recovery ../k2 && [ -s keys.1/set ] && [ -e on ] && [ ! -e cert.new ]"
	is "-c$c: the certificate its owner's alone" [ "$(ls -l "$D/m1/cert" | cut -c1-10)" = -rw------- ]
	is "-c$c: the code nowhere on the machine" sh -c "! grep -rqs 'efgh6789jkmn2345' $D/m1 $D/m1.out"

	machine m2 $s abcd2345efgh6789jkmn2346
	is "-c$c: a wrong code: refused, saying so" has m2 'enrol: .*name or secret incorrect'
	is "-c$c: and nothing done" nothing m2
	machine m3 $s abcd; is "-c$c: what is no code: refused" has m3 'that is not a code'
	machine m3 $s "'../../x2345efgh6789jkm'"; is "-c$c: a path: refused" has m3 'that is not a code'
	machine m3 127.0.0.1 $code; is "-c$c: what is no address: refused" has m3 'is not an address'

	echo > "$D/file"; machine file/m $s $third
	is "-c$c: nowhere to write: refused before the code is spent" sh -c "grep -q 'cannot be written' $D/n.out && ! grep -q yyyy2345 $D/server.out"

	# the file server away: the code is spent, the certificate is kept
	machine m4 tcp!127.0.0.1!17399 $other
	is "-c$c: certified, then no file server: refused" has m4 'enrol: no answer from'
	is "-c$c: nothing asked for yet" nothing m4
	rm -r "$D/codes/zzzz2345"
	machine m4 $s $other
	is "-c$c: again with the same code, which the server has forgotten: enrolled" has m4 '^enrolled as zzzz2345'

	# a server whose keys are not those InferNode came with
	h=$(cat "$D/k1.h"); cp "$D/pub/keys/$h" "$D/right"; cp "$D/k2" "$D/pub/keys/$h"; chmod 644 "$D/pub/keys/$h"
	machine m5 $s $third
	is "-c$c: another key in a release key's place: refused" has m5 'has not the key release'
	is "-c$c: and not kept" sh -c "[ ! -e $D/m5/on ] && [ ! -e $D/m5/keys.1/release ] && [ ! -e $D/m5/keys.1/set ]"
	cp "$D/right" "$D/pub/keys/$h"

	# a machine already going: its keys are its own, its old certificate good until the end
	cp "$D/m1/cert" "$D/was"; echo mine > "$D/m1/keys.1/release"
	machine m1 tcp!127.0.0.1!17399 $third
	is "-c$c: a new code that is not seen through: as it was" cmp -s "$D/was" "$D/m1/cert"
	machine m1 -c $s $third
	is "-c$c: a new certificate alone (-c): in place, the rest as it was" sh -c "grep -q '^yyyy2345$' $D/m1/cert && [ \"\$(cat $D/m1/keys.1/release)\" = mine ] && ! grep -q enrolled $D/m1.out"

	# a certificate with a month to go, and the watcher: replaced, once
	soon=$(($(date +%s) + 30*86400))
	printf %s $soon > "$D/codes/near2345/expire"
	machine m6 $s $near
	is "-c$c: a certificate of a month" [ "$(sed -n 9p "$D/m6/cert")" = $soon ]
	printf %s 2082758399 > "$D/codes/near2345/expire"; echo $near > "$D/pub/code"
	cp -r "$D/m1" "$D/m7"; cp "$D/k1" "$D/m7/keys.1/release"
	for w in m6 m7; do
		"$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "load std; bind -a '#I' /net; ndb/cs; sh /lib/sh/distwatch '#U*'^$D/$w 1" > "$D/$w.out" 2>&1 < /dev/null & pids="$pids $!"
	done
	# (the certificate is there a moment before the watcher says so)
	renewed() { [ "$(sed -n 9p "$D/m6/cert")" = 2082758399 ] && has m6 'certificate renewed'; }
	m=m6; n=100; until renewed || [ $n = 0 ]; do n=$((n-1)); sleep .2; done
	is "-c$c: renewed by the watcher, nobody doing anything" renewed
	kill -9 $! 2>/dev/null; sleep 4
	is "-c$c: once" [ "$(grep -c 'authok user=near2345' "$D/server.out")" = 2 ]
	is "-c$c: one with years to go: left" sh -c "! grep -q renewed $D/m7.out && [ -s $D/m7.out ]"
	kill -9 $pids 2>/dev/null; pids=; sleep 1
done
exit $rc
