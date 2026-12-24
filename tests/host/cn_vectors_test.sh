#!/bin/bash
#
# tests/host/cn_vectors_test.sh
#
# libsec against the test vectors of crypto-notes' standards note
# (pdfinn/crypto-notes, notes/000014-standards), which is not in this
# tree: Wycheproof's, NIST's ACVP and CAVP cases, the RFCs' own, and
# OpenSSL's, BoringSSL's and PyCryptodome's, as the note keeps them
# for its own texts.  tests/host/cnvectors/convert.py takes those for
# what libsec has and says what it leaves out; vectest.c runs them:
#
#   - AES-128 and AES-256-GCM both ways, bad tags and texts refused,
#     through the C and through the processor's instructions;
#   - ChaCha20-Poly1305 both ways; the AES block both ways, both paths;
#   - Ed25519 keys, signatures and verification with the edges of RFC
#     8032's decoding (erratum 7031);
#   - X25519 with RFC 7748's thousand iterations;
#   - P-256 ECDH with points not of the curve, P-256 and P-384 ECDSA
#     verification and point validation;
#   - SHA-256, -384, -512, SHA3-256, -512, SHAKE128 and SHAKE256;
#   - ML-KEM-768 and -1024 from their seeds, and a ciphertext that is
#     not the key's.
#
# Built by gcc and by clang where there is one, with ASan and UBSan
# where the compiler has them.
# The first run found Ed25519's verification taking a public key that
# is no point's encoding: x = 0 with the sign bit set (and a y not
# below p, which had the same decoder): RFC 8032 5.1.3 refuses both.
#
# CN_STANDARDS names the note's directory (default:
# ../crypto-notes/notes/000014-standards beside this tree).  Skips
# without it.  No emulator needed.
#
# Run from project root: ./tests/host/cn_vectors_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

D="$ROOT/tests/host/cnvectors"
STD="${CN_STANDARDS:-$ROOT/../crypto-notes/notes/000014-standards}"

[ -d "$STD/vectors" ] || { echo "SKIP: no standards note at $STD (set CN_STANDARDS to crypto-notes' notes/000014-standards)"; exit 77; }
for c in python3 gcc; do
	command -v $c >/dev/null 2>&1 || { echo "SKIP: no $c"; exit 77; }
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM

if ! python3 "$D/convert.py" "$STD" >"$TMP/cases" 2>"$TMP/left"; then
	cat "$TMP/left"
	echo "FAIL: the vectors do not convert"
	exit 1
fi
sed 's/^/  /' "$TMP/left"
n=$(wc -l <"$TMP/cases")
if [ "$n" -lt 600 ]; then
	echo "FAIL: $n cases where the note has some 740: the note's files have moved, or the converter no longer reads them"
	exit 1
fi

INC="-I$ROOT/$EMUHOST/$OBJTYPE/include -I$ROOT/include -I$ROOT/libinterp -I$ROOT/libkeyring -I$ROOT/libmp"
SRCS=""
for f in ecc securezero nonce hmac sha2 sha256block sha256arm64 sha512block sha1 sha1block md5 md5block sha3 \
	aes aesamd64 aesarm64 aesgcm ghashamd64 ghasharm64 x25519 chacha poly1305 ccpoly mlkem mlkem_poly mlkem_ntt; do
	SRCS="$SRCS $ROOT/libsec/$f.c"
done
for f in mpaux mpadd mpsub mpcmp mpmul mpleft mpright mpvecadd mpvecsub mpvecdigmuladd mpveccmp mpdigdiv mpdiv mpmod betomp mptobe; do
	SRCS="$SRCS $ROOT/libmp/$f.c"
done
SRCS="$SRCS $ROOT/lib9/u32.c $ROOT/lib9/u64.c"

fails=0
ccs=gcc
command -v clang >/dev/null 2>&1 && ccs="$ccs clang"
for cc in $ccs; do
	# with the sanitizers where the compiler has their libraries
	san="-fsanitize=address,undefined -fno-sanitize-recover=undefined"
	echo 'int main(void){return 0;}' >"$TMP/san.c"
	$cc $san -o "$TMP/san" "$TMP/san.c" >/dev/null 2>&1 || san=""
	if ! $cc -g -O -fno-strict-aliasing -fcommon -w $san $INC \
		-o "$TMP/vectest-$cc" "$D/vectest.c" $SRCS >"$TMP/cc.log" 2>&1; then
		tail -20 "$TMP/cc.log"
		echo "FAIL: $cc: vectest does not build"
		fails=$((fails+1))
		continue
	fi
	if ASAN_OPTIONS=detect_leaks=0 "$TMP/vectest-$cc" "$TMP/cases" >"$TMP/out" 2>&1; then
		echo "PASS: $cc${san:+, ASan and UBSan}: $(tail -1 "$TMP/out")"
	else
		grep -v '^note' "$TMP/out" | tail -30 | sed 's/^/  /'
		echo "FAIL: $cc: libsec against the note's vectors"
		fails=$((fails+1))
	fi
done

[ $fails -eq 0 ] || exit 1
exit 0
