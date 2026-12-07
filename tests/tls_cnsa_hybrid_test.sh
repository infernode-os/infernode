#!/bin/bash
#
# TLS hybrid key exchange interop regression, and what a machine's
# bridges make of it (bridge(6)).
#
# Drives the Inferno TLS client (tests/tlsclient.b) against an OpenSSL s_server
# and asserts, with everything the tree builds bound (the default):
#   1. default client vs SecP384r1MLKEM1024 server -> CNSA hybrid (11ed): the
#      default offers it first, with a share
#   2. default client vs X25519MLKEM768 server     -> hybrid (group 11ec)
#   3. default client vs X25519 server             -> classical fallback
#   4. default client vs TLS 1.2 RSA key exchange  -> FAILS (not offered)
#   5. the same with CNSAMODE=1                    -> as 3: the native
#      protocols' mode does not decide what TLS speaks
# with the core alone bound (tests/bridgens.b, as an image with no bridge):
#   6. vs SecP384r1MLKEM1024, P-384 key            -> CNSA hybrid (group 11ed)
#   7. vs the same, RSA-2048 key, its signature
#      checked (the key pinned)                    -> FAILS (no scheme takes the key)
#   8. vs the same, P-256 key                      -> FAILS (no scheme in common)
#   9. vs X25519-only server                       -> FAILS (no group in common)
#  10. vs TLS 1.2 server                           -> FAILS (no suite of TLS 1.2's)
# with the cnsa1 bridge bound as well (CNSA 1.0, RFC 9151):
#  11. vs P-384-only server                        -> P-384 (0018), by HelloRetryRequest
#  12. vs TLS 1.2, ECDHE-ECDSA-AES256-GCM-SHA384   -> TLS 1.2, c02c
#  13. vs X25519-only server                       -> FAILS
#  14. vs TLS 1.3 with AES-128 alone               -> FAILS
#  15. vs TLS 1.2 with AES-128 alone               -> FAILS
#
# Requires a built emu and OpenSSL >= 3.5 (ML-KEM + the hybrid groups).
#
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EMU="${EMU:-$ROOT/emu/MacOSX/o.emu}"
[ -x "$EMU" ] || EMU="$ROOT/emu/Linux/o.emu"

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
"$OSSL" req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -sha256 -keyout "$TMP/p256k.pem" -out "$TMP/p256.pem" -days 1 -nodes -subj "/CN=localhost" 2>/dev/null
# the SHA-256 of the RSA key's SubjectPublicKeyInfo, for tlsclient -k
RSAPIN=$("$OSSL" x509 -in "$CERT" -pubkey -noout | "$OSSL" pkey -pubin -outform der 2>/dev/null | "$OSSL" dgst -sha256 | sed 's/.*= *//')
for f in dis/tests/tlsclient.dis dis/tests/bridgens.dis; do
	[ -f "$ROOT/$f" ] || { echo "FAIL: $f not built (mk install in tests)"; exit 1; }
done
[ -d "$ROOT/bridge/cnsa1" ] && [ -d "$ROOT/bridge/web" ] || { echo "FAIL: bridge/ not built (mk install in appl)"; exit 1; }

# case_run <name> <bound: all|mode|core|pin|cnsa1> <cert: rsa|ec384|p256> <expect: OK|FAIL> <want: a word of the verdict, or -> <s_server args...>
#   all: everything the tree builds; mode: the same with CNSAMODE=1;
#   core: no bridge; pin: no bridge, the RSA key pinned and its
#   signature checked; cnsa1: that bridge alone
case_run(){
	local name="$1" bound="$2" kind="$3" expect="$4" want="$5"; shift 5
	local c="$CERT" k="$KEY"
	[ "$kind" = ec384 ] && { c="$ECCERT"; k="$ECKEY"; }
	[ "$kind" = p256 ] && { c="$TMP/p256.pem"; k="$TMP/p256k.pem"; }
	PORT=$((PORT+1))
	"$OSSL" s_server -accept "$PORT" -naccept 1 -cert "$c" -key "$k" -www -quiet "$@" >"$TMP/ss" 2>&1 &
	sp=$!
	sleep 1
	local out="$TMP/tc" addr="tcp!127.0.0.1!$PORT" cl=/dis/tests/tlsclient.dis
	case $bound in
	mode)	env CNSAMODE=1 "$EMU" -r"$ROOT" $cl "$addr" </dev/null >"$out" 2>&1 & ;;
	core)	env -u CNSAMODE "$EMU" -r"$ROOT" sh -c "/dis/tests/bridgens.dis; $cl $addr" </dev/null >"$out" 2>&1 & ;;
	pin)	env -u CNSAMODE "$EMU" -r"$ROOT" sh -c "/dis/tests/bridgens.dis; $cl -k $RSAPIN $addr" </dev/null >"$out" 2>&1 & ;;
	cnsa1)	env -u CNSAMODE "$EMU" -r"$ROOT" sh -c "/dis/tests/bridgens.dis cnsa1; $cl $addr" </dev/null >"$out" 2>&1 & ;;
	*)	env -u CNSAMODE "$EMU" -r"$ROOT" $cl "$addr" </dev/null >"$out" 2>&1 & ;;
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
	local got=NONE
	grep -q HANDSHAKE-FAIL "$out" && got=FAIL
	grep -q HANDSHAKE-OK "$out" && got=OK
	if [ "$got" = "$expect" ] && [ "$want" != - ] && ! grep -q "HANDSHAKE.*$want" "$out"; then
		echo "FAIL: $name (want $want)"; cat "$out"; fails=$((fails+1))
	elif [ "$got" = "$expect" ]; then
		echo "PASS: $name ($(grep HANDSHAKE "$out" | cut -c1-150))"
	else
		echo "FAIL: $name (want $expect, got $got)"; cat "$out" 2>/dev/null; fails=$((fails+1))
	fi
	rm -f "$out" "$TMP/ss"
}

case_run "default-offers-cnsa-hybrid"       all   rsa   OK   group=11ed -tls1_3 -groups SecP384r1MLKEM1024
case_run "default-hybrid-x25519mlkem768"    all   rsa   OK   group=11ec -tls1_3 -groups X25519MLKEM768
case_run "default-x25519-fallback"          all   rsa   OK   group=001d -tls1_3 -groups X25519
case_run "default-no-rsa-key-exchange"      all   rsa   FAIL -          -tls1_2 -cipher AES128-GCM-SHA256
case_run "cnsamode-does-not-decide-tls"     mode  rsa   OK   group=001d -tls1_3 -groups X25519
case_run "core-secp384r1mlkem1024"          core  ec384 OK   "version=0304 suite=1302 group=11ed" -tls1_3 -groups SecP384r1MLKEM1024
case_run "core-rsa2048-key-refused"         pin   rsa   FAIL "under 3072 bits" -tls1_3 -groups SecP384r1MLKEM1024
case_run "core-p256-key-refused"            core  p256  FAIL -          -tls1_3 -groups SecP384r1MLKEM1024
case_run "core-vs-x25519-refused"           core  ec384 FAIL -          -tls1_3 -groups X25519
case_run "core-vs-tls12-refused"            core  ec384 FAIL -          -tls1_2 -cipher ECDHE-ECDSA-AES256-GCM-SHA384
case_run "cnsa1-p384-by-hrr"                cnsa1 ec384 OK   "version=0304 suite=1302 group=0018" -tls1_3 -groups P-384
case_run "cnsa1-tls12-ecdhe-p384-aes256"    cnsa1 ec384 OK   "version=0303 suite=c02c" -tls1_2 -cipher ECDHE-ECDSA-AES256-GCM-SHA384
case_run "cnsa1-vs-x25519-refused"          cnsa1 ec384 FAIL -          -tls1_3 -groups X25519
case_run "cnsa1-vs-aes128-refused"          cnsa1 ec384 FAIL -          -tls1_3 -groups P-384 -ciphersuites TLS_AES_128_GCM_SHA256
case_run "cnsa1-tls12-aes128-refused"       cnsa1 ec384 FAIL -          -tls1_2 -cipher ECDHE-ECDSA-AES128-GCM-SHA256

echo "----"
if [ "$fails" -eq 0 ]; then echo "TLS hybrid: ALL PASS"; exit 0; else echo "TLS hybrid: $fails FAILED"; exit 1; fi
