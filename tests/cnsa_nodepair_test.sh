#!/bin/bash
#
# CNSA 2.0 two-node regression test (Gap G1 / INFR-329).
#
# Spins up two SEPARATE emu processes that authenticate over real TCP via the
# native PQ STS handshake (Keyring->auth), and asserts:
#   1. ML-DSA-87 signer                    -> ML-KEM-1024 + CNSA signer succeeds
#   2. ed25519 signer                      -> refused: Keyring's auth takes
#      ML-DSA-87 key files alone (it used to authenticate with whatever it was
#      given)
# There is no CNSA mode: what was its handshake is the only one, so the
# mixed-mode pairs (ML-KEM-1024 against ML-KEM-768) have nothing to mix.
#
# Requires a built emu and dis/tests/authnode.dis
#   (cd tests && mk install -- never hand-roll a limbo -o path).
#
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EMU="${EMU:-$ROOT/emu/MacOSX/o.emu}"
[ -x "$EMU" ] || EMU="$ROOT/emu/Linux/o.emu"

TMPHOST="${TMPDIR:-/tmp}/cnsa-nodepair.$$"
SIGNER_ED="/tmp/cnsa-signer-ed.$$"
SIGNER_ML="/tmp/cnsa-signer-mldsa87.$$"
PORT_BASE=19990
fails=0
pids=""

mkdir -p "$TMPHOST" || { echo "FAIL: cannot create $TMPHOST"; exit 1; }
mkdir -p "$ROOT/tmp" || { echo "FAIL: cannot create $ROOT/tmp"; exit 1; }

cleanup()
{
	for pid in $pids; do
		kill "$pid" 2>/dev/null
	done
	wait 2>/dev/null
	rm -rf "$TMPHOST"
	rm -f "$ROOT$SIGNER_ED" "$ROOT$SIGNER_ML" "$SIGNER_ED" "$SIGNER_ML" 2>/dev/null
}
trap cleanup EXIT INT TERM

start_node() {  # start_node <out> <args...> -> prints pid
	local out="$1"; shift
	( "$EMU" -r"$ROOT" /dis/tests/authnode.dis "$@" 2>&1 </dev/null ) > "$out" &
	local pid=$!
	pids="$pids $pid"
	echo "$pid"
}

wait_for_pattern() {  # wait_for_pattern <file> <regex> <seconds>
	local file="$1" pattern="$2" limit="$3"
	local i=0
	while [ "$i" -lt "$limit" ]; do
		if grep -Eq "$pattern" "$file" 2>/dev/null; then
			return 0
		fi
		sleep 1
		i=$((i+1))
	done
	return 1
}

wait_pid() {  # wait_pid <pid> <seconds>
	local pid="$1" limit="$2"
	local i=0
	while kill -0 "$pid" 2>/dev/null; do
		if [ "$i" -ge "$limit" ]; then
			return 1
		fi
		sleep 1
		i=$((i+1))
	done
	wait "$pid" 2>/dev/null
	return 0
}

make_signer() {  # make_signer <path> <alg>
	local path="$1" alg="$2"
	local out="$TMPHOST/gen-$alg.out"
	local pid
	pid="$(start_node "$out" gen "$path" "$alg")"
	if ! wait_pid "$pid" 20 || { [ ! -s "$ROOT$path" ] && [ ! -s "$path" ]; }; then
		echo "FAIL: signer generation failed for $alg"
		cat "$out" 2>/dev/null
		exit 1
	fi
}

pair() {  # pair <name> <signer> <expect: OK|FAIL> [reason-regex]
	local name="$1" signer="$2" expect="$3" reason="${4:-}"
	local port=$((PORT_BASE++))
	local lout="$TMPHOST/$name.listener" dout="$TMPHOST/$name.dialer"
	local lpid dpid lr dr want

	lpid="$(start_node "$lout" listen "tcp!*!$port" "$signer" alice)"
	if ! wait_for_pattern "$lout" 'listening|FAIL:' 15; then
		echo "FAIL: $name listener did not start"
		cat "$lout" 2>/dev/null
		fails=$((fails+1))
		kill "$lpid" 2>/dev/null
		return
	fi

	dpid="$(start_node "$dout" dial "tcp!127.0.0.1!$port" "$signer" bob)"
	wait_pid "$dpid" 30 >/dev/null 2>&1
	wait_pid "$lpid" 30 >/dev/null 2>&1

	lr="$(grep -Eo 'AUTH-OK|AUTH-FAIL' "$lout" | head -1)"
	dr="$(grep -Eo 'AUTH-OK|AUTH-FAIL' "$dout" | head -1)"
	want="AUTH-$expect"  # OK -> AUTH-OK, FAIL -> AUTH-FAIL
	if [ "$lr" = "$want" ] && [ "$dr" = "$want" ]; then
		if [ -n "$reason" ] && ! grep -Eq "$reason" "$lout" "$dout"; then
			echo "FAIL: $name (got $want but not for expected reason /$reason/)"
			echo "-- listener output --"; cat "$lout" 2>/dev/null
			echo "-- dialer output --"; cat "$dout" 2>/dev/null
			fails=$((fails+1))
			return
		fi
		echo "PASS: $name (listener=$lr dialer=$dr)"
	else
		echo "FAIL: $name (want $want; listener=$lr dialer=$dr)"
		echo "-- listener output --"
		cat "$lout" 2>/dev/null
		echo "-- dialer output --"
		cat "$dout" 2>/dev/null
		fails=$((fails+1))
	fi
}

make_signer "$SIGNER_ED" ed25519
make_signer "$SIGNER_ML" mldsa87

pair "mldsa87-1024"   "$SIGNER_ML" OK
pair "ed25519-refused" "$SIGNER_ED" FAIL "the key is not ML-DSA-87"

echo "----"
if [ "$fails" -eq 0 ]; then
	echo "CNSA two-node: ALL PASS"
	exit 0
else
	echo "CNSA two-node: $fails FAILED"
	exit 1
fi
