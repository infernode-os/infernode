#!/bin/bash
#
# TLS hybrid key exchange interop regression.
#
# Drives the Inferno TLS client (tests/tlsclient.b) against an OpenSSL s_server
# and asserts:
#   1. default client vs SecP384r1MLKEM1024 server -> CNSA hybrid (11ed): the
#      default offers it first, with a share
#   2. default client vs X25519MLKEM768 server     -> hybrid (group 11ec)
#   3. default client vs X25519 server             -> classical fallback
#   4. default client vs TLS 1.2 RSA key exchange  -> FAILS (not offered)
#   5. CNSATLS client vs SecP384r1MLKEM1024, P-384 -> CNSA hybrid (group 11ed)
#   6. CNSATLS client vs the same, RSA-2048 key    -> FAILS (not CNSA's key)
#   7. CNSATLS client vs X25519-only server        -> FAILS (no silent downgrade)
#   8. CNSATLS client vs TLS 1.2 server            -> FAILS
#   9. CNSAMODE alone, as 5 and 7                  -> the same: one mode governs
#      the native handshake and TLS
#  10. CNSAMODE with the server allowed (factotum's proto=cnsaexempt key)
#      vs X25519 -> succeeds
#
# Requires a built emu and OpenSSL >= 3.5 (ML-KEM + the hybrid groups).
#
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EMU="${EMU:-$ROOT/emu/MacOSX/o.emu}"
[ -x "$EMU" ] || EMU="$ROOT/emu/Linux/o.emu"
LIMBO="${LIMBO:-$ROOT/MacOSX/arm64/bin/limbo}"
[ -x "$LIMBO" ] || LIMBO="$ROOT/Linux/amd64/bin/limbo"

# find an OpenSSL that knows the hybrid groups (macOS default is LibreSSL)
OSSL="${OPENSSL:-}"
if [ -z "$OSSL" ]; then
	for c in /opt/homebrew/Cellar/openssl@3/*/bin/openssl /opt/homebrew/bin/openssl openssl; do
		if [ -x "$(command -v "$c" 2>/dev/null)" ] && "$c" list -tls-groups 2>/dev/null | grep -qi SecP384r1MLKEM1024; then
			OSSL="$c"; break
		fi
	done
fi
[ -n "$OSSL" ] || { echo "SKIP: no OpenSSL with SecP384r1MLKEM1024 found"; exit 0; }
[ -x "$LIMBO" ] || { echo "FAIL: no Limbo compiler found"; exit 1; }

PORT=14433
TMP="$(mktemp -d)"
CERT="$TMP/c.pem"; KEY="$TMP/k.pem"
ECCERT="$TMP/ec.pem"; ECKEY="$TMP/eck.pem"
fails=0
# Only the processes this test started are killed: never every o.emu, which
# would take a developer's running session with it.
sp=; cp=
cleanup(){ [ -n "$sp" ] && kill -9 "$sp" 2>/dev/null; [ -n "$cp" ] && kill -9 "$cp" 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

"$OSSL" req -x509 -newkey rsa:2048 -keyout "$KEY" -out "$CERT" -days 1 -nodes -subj "/CN=localhost" 2>/dev/null
"$OSSL" req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -sha384 -keyout "$ECKEY" -out "$ECCERT" -days 1 -nodes -subj "/CN=localhost" 2>/dev/null
"$LIMBO" -gw -I"$ROOT/module" -o "$ROOT/dis/tests/tlsclient.dis" "$ROOT/tests/tlsclient.b" 2>&1 | head -3

# case_run <name> <env: none|CNSATLS|CNSAMODE|ALLOWED> <cert: rsa|ec384> <expect: OK|FAIL> <want group or -> <s_server args...>
case_run(){
	local name="$1" env="$2" kind="$3" expect="$4" group="$5"; shift 5
	local c="$CERT" k="$KEY"
	[ "$kind" = ec384 ] && { c="$ECCERT"; k="$ECKEY"; }
	PORT=$((PORT+1))
	"$OSSL" s_server -accept "$PORT" -naccept 1 -cert "$c" -key "$k" -www -quiet "$@" >"$TMP/ss" 2>&1 &
	sp=$!
	sleep 1
	local out="$TMP/tc"
	case $env in
	CNSATLS)	CNSATLS=1 "$EMU" -r"$ROOT" /dis/tests/tlsclient.dis "tcp!127.0.0.1!$PORT" </dev/null >"$out" 2>&1 & ;;
	CNSAMODE)	CNSAMODE=1 "$EMU" -r"$ROOT" /dis/tests/tlsclient.dis "tcp!127.0.0.1!$PORT" </dev/null >"$out" 2>&1 & ;;
	ALLOWED)	CNSAMODE=1 "$EMU" -r"$ROOT" /dis/sh.dis -c "auth/factotum; echo 'key proto=cnsaexempt server=localhost' > /mnt/factotum/ctl; /dis/tests/tlsclient.dis tcp!127.0.0.1!$PORT" </dev/null >"$out" 2>&1 & ;;
	*)		env -u CNSATLS -u CNSAMODE "$EMU" -r"$ROOT" /dis/tests/tlsclient.dis "tcp!127.0.0.1!$PORT" </dev/null >"$out" 2>&1 & ;;
	esac
	cp=$!
	# the client prints its verdict and the reply, then exits
	for _ in $(seq 1 60); do
		kill -0 "$cp" 2>/dev/null || break
		grep -q 'DATA-\|HANDSHAKE-FAIL\|FAIL:' "$out" 2>/dev/null && break
		sleep 0.5
	done
	kill -9 "$cp" 2>/dev/null; kill -9 "$sp" 2>/dev/null
	wait "$cp" "$sp" 2>/dev/null; cp=; sp=
	local got=FAIL
	grep -q HANDSHAKE-OK "$out" && got=OK
	if [ "$got" = OK ] && [ "$group" != - ] && ! grep -q "group=$group" "$out"; then
		echo "FAIL: $name (want group $group)"; cat "$out"; fails=$((fails+1))
	elif [ "$got" = "$expect" ]; then
		echo "PASS: $name ($got)"
	else
		echo "FAIL: $name (want $expect, got $got)"; cat "$out" 2>/dev/null; fails=$((fails+1))
	fi
	rm -f "$out" "$TMP/ss"
}

case_run "default-offers-cnsa-hybrid"       none     rsa   OK   11ed -tls1_3 -groups SecP384r1MLKEM1024
case_run "default-hybrid-x25519mlkem768"    none     rsa   OK   11ec -tls1_3 -groups X25519MLKEM768
case_run "default-x25519-fallback"          none     rsa   OK   001d -tls1_3 -groups X25519
case_run "default-no-rsa-key-exchange"      none     rsa   FAIL -    -tls1_2 -cipher AES128-GCM-SHA256
case_run "cnsatls-secp384r1mlkem1024"       CNSATLS  ec384 OK   11ed -tls1_3 -groups SecP384r1MLKEM1024
case_run "cnsatls-rsa2048-key-rejected"     CNSATLS  rsa   FAIL -    -tls1_3 -groups SecP384r1MLKEM1024
case_run "cnsatls-vs-x25519-rejected"       CNSATLS  ec384 FAIL -    -tls1_3 -groups X25519
case_run "cnsatls-vs-tls12-rejected"        CNSATLS  ec384 FAIL -    -tls1_2 -cipher ECDHE-ECDSA-AES256-GCM-SHA384
case_run "cnsamode-governs-tls"             CNSAMODE ec384 OK   11ed -tls1_3 -groups SecP384r1MLKEM1024
case_run "cnsamode-vs-x25519-rejected"      CNSAMODE ec384 FAIL -    -tls1_3 -groups X25519
case_run "cnsamode-allowed-server-x25519"   ALLOWED  rsa   OK   001d -tls1_3 -groups X25519

echo "----"
if [ "$fails" -eq 0 ]; then echo "TLS hybrid: ALL PASS"; exit 0; else echo "TLS hybrid: $fails FAILED"; exit 1; fi
