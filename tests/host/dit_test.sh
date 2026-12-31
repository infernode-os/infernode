#!/bin/bash
#
# tests/host/dit_test.sh
#
# Data-independent timing (include/dit.h): PSTATE.DIT, which an ARMv8.4
# core needs set for an instruction's time not to depend on its operands
# (Apple's cores have it).
#
#   - by the source, each function of libsec, libmp and Ed25519 that is
#     given a secret begins with DITON, a list kept here
#   - tests/host/dit/dittest.c, where the core has it: set inside, kept
#     by a call that sets it too, put back as it was by every return,
#     each thread's its own, set while SHA-2 and HMAC hash each block.
#     Elsewhere the same program must build and do nothing.
#   - with an AArch64 cross compiler and qemu-aarch64 (-cpu max has DIT),
#     the same there
#
# No emulator is needed.  Run from project root: ./tests/host/dit_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
CC="${CC:-cc}"
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP: no C compiler"; exit 77; }
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fails=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; fails=$((fails+1)); }

FNS="
libmp/mpexp.c:mpexp libmp/mpexp.c:mpexpstop libmp/mpexp.c:mpexpcrt libmp/mpexp.c:mpmuladdmod libmp/mpinvert.c:mpinvert
libsec/aes.c:setupAESstate libsec/aes.c:aesCBCencrypt libsec/aes.c:aesCBCdecrypt libsec/aes.c:aesEncryptBlock libsec/aes.c:aesCTR32
libsec/aesgcm.c:setupAESGCMstate libsec/aesgcm.c:aesgcm_encrypt libsec/aesgcm.c:aesgcm_decrypt
libsec/chacha.c:setupChaChastate libsec/chacha.c:chacha_encrypt libsec/ccpoly.c:ccpoly_encrypt libsec/ccpoly.c:ccpoly_decrypt
libsec/poly1305.c:setupPoly1305 libsec/poly1305.c:poly1305_update libsec/poly1305.c:poly1305_finish
libsec/x25519.c:x25519 libsec/x25519.c:x25519_base
libsec/ecc.c:p256_keygen libsec/ecc.c:p256_ecdh libsec/ecc.c:p256_ecdsa_sign
libsec/ecc.c:p384_keygen libsec/ecc.c:p384_ecdh libsec/ecc.c:p384_ecdsa_sign
libsec/secp256k1.c:secp256k1_keygen libsec/secp256k1.c:secp256k1_pubkey libsec/secp256k1.c:secp256k1_sign
libsec/sha2.c:sha256 libsec/sha2.c:sha384 libsec/sha2.c:sha512 libsec/sha3.c:sha3_256 libsec/sha3.c:sha3_512 libsec/sha3.c:shake256
libsec/hmac.c:hmac_sha256 libsec/hmac.c:hmac_sha384 libsec/hmac.c:hmac_sha512
libsec/hmacdrbg.c:hmacdrbginit libsec/hmacdrbg.c:hmacdrbgreseed libsec/hmacdrbg.c:hmacdrbggen
libsec/nonce.c:noncestart libsec/nonce.c:noncenext libsec/mpnonce.c:mpnoncestart libsec/mpnonce.c:mpnoncenext
libsec/mlkem.c:mlkem768_keygen libsec/mlkem.c:mlkem768_encaps libsec/mlkem.c:mlkem768_decaps
libsec/mlkem.c:mlkem1024_keygen libsec/mlkem.c:mlkem1024_encaps libsec/mlkem.c:mlkem1024_decaps
libsec/mldsa.c:mldsa_keygen_internal libsec/mldsa.c:mldsa_sign_internal libsec/mldsa.c:mldsa65_keygen libsec/mldsa.c:mldsa87_keygen
libsec/mldsa.c:mldsa65_sign_ctx libsec/mldsa.c:mldsa87_sign_ctx
libsec/slhdsa.c:slhdsa_keygen_internal libsec/slhdsa.c:slhdsa_sign_internal
libsec/slhdsa.c:slhdsa192s_keygen libsec/slhdsa.c:slhdsa256s_keygen libsec/slhdsa.c:slhdsa192s_sign_ctx libsec/slhdsa.c:slhdsa256s_sign_ctx
libsec/rsadecrypt.c:rsadecrypt libsec/rsagen.c:rsagen libsec/rsafill.c:rsafill
libsec/dsasign.c:dsasign libsec/dsagen.c:dsagen libsec/egsign.c:egsign libsec/eggen.c:eggen
libkeyring/ed25519alg.c:ed25519_create_keypair libkeyring/ed25519alg.c:ed25519_sign
"
n=0; miss=
for e in $FNS; do
	f="${e%%:*}"; name="${e#*:}"; n=$((n+1))
	awk -v name="$name" '
		index($0, name "(") == 1 { in1 = 1 }
		in1 && /;/ { exit }
		in1 && /^\{/ { getline; ok = ($0 ~ /^\tDITON;$/); exit }
		END { exit !ok }' "$ROOT/$f" || miss="$miss $e"
done
[ -z "$miss" ] && pass "$n functions given a secret begin with DITON" || fail "no DITON first in:$miss"

build() {	# out, compiler and flags
	local out="$1"; shift
	"$@" -O2 -Wall -Wno-unknown-pragmas -Wno-unused-variable -I"$INC" -I"$ROOT/include" -I"$ROOT/libmp" \
		-o "$out" "$ROOT/tests/host/dit/dittest.c" "$ROOT/libsec/sha2.c" "$ROOT/libsec/hmac.c" "$ROOT/libsec/securezero.c" \
		"$ROOT/libsec/md5.c" "$ROOT/libsec/md5block.c" "$ROOT/libsec/sha1.c" "$ROOT/libsec/sha1block.c" -lpthread 2>"$TMP/cc.log"
}
case "$(uname -s)/$(uname -m)" in
Darwin/arm64) INC="$ROOT/MacOSX/arm64/include";;
Darwin/*) INC="$ROOT/MacOSX/amd64/include";;
*/aarch64) INC="$ROOT/Linux/arm64/include";;
*/riscv64) INC="$ROOT/Linux/riscv64/include";;
*) INC="$ROOT/Linux/amd64/include";;
esac
if build "$TMP/t" $CC; then
	if out="$("$TMP/t")"; then
		pass "on this machine: $out"
		# every Apple core has it
		[ "$(uname -s)/$(uname -m)" = Darwin/arm64 ] && [ "$out" = NODIT ] && fail "an Apple core without DIT"
	else
		fail "on this machine: $out"
	fi
else
	fail "dittest.c does not build: $(grep -v warning: "$TMP/cc.log" | grep -m5 "error\|undefined" || tail -5 "$TMP/cc.log")"
fi

X=aarch64-linux-gnu-gcc; Q=$(command -v qemu-aarch64 || command -v qemu-aarch64-static)
if command -v $X >/dev/null 2>&1 && [ -n "$Q" ]; then
	INC="$ROOT/Linux/arm64/include"
	if build "$TMP/x" $X -static; then
		out="$($Q -cpu max "$TMP/x")" && [ "$out" != NODIT ] && pass "qemu-aarch64 -cpu max: $out" || fail "qemu-aarch64 -cpu max: $out"
		out="$($Q -cpu cortex-a72 "$TMP/x")" && [ "$out" = NODIT ] && pass "qemu-aarch64 -cpu cortex-a72, which has none: does nothing" || fail "qemu-aarch64 -cpu cortex-a72: $out"
	else
		fail "dittest.c does not cross-build: $(grep -v warning: "$TMP/cc.log" | grep -m5 "error\|undefined" || tail -5 "$TMP/cc.log")"
	fi
else
	echo "note: no $X with qemu-aarch64: Linux on a core with DIT not checked"
fi
echo; [ $fails -eq 0 ] && { echo "dit_test: all passed"; exit 0; }
echo "dit_test: $fails failed"; exit 1
