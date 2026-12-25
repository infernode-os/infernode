#!/bin/bash
#
# tests/host/ecc_test.sh
#
# libsec/ecc.c, the P-256 and P-384 arithmetic under keyring's
# p256_*/p384_* (TLS key shares, ECDSA certificates), built on the host
# with tests/host/ecc/ecctest.c:
#
#   - known answers from OpenSSL (tests/host/ecc/vectors.txt, made by
#     tests/host/ecc/gen.py): d*G for small, large and random d, ECDH,
#     OpenSSL's ECDSA signatures verified and changed ones refused
#   - the signatures no library makes (tests/host/ecc/edges.py): a public
#     key with p added to a coordinate, r or s with n added, 0 or n, a
#     nonce point whose x is between n and p, u1*G + u2*Q at infinity, a
#     hash not below n; and key generation with the generator scripted.
#     Mutation testing (tests/host/mutate) found each of those checks
#     could be taken out of ecc.c with the test still passing
#   - the complete addition formulas' edge cases, keygen and ECDH round
#     trips, sign then verify, invalid peer points refused
#   - constant time (ctgrind): with valgrind, each operation is run with its
#     secret scalar (or the random numbers it makes: nonce, new key) marked
#     undefined; memcheck reports any branch or address depending on it.
#     Scalar multiplication must give no report; the rest only in the
#     decisions that are public by design: a random candidate out of range
#     rejected (randscalar), a result that is the identity (ptaffine), a
#     public key checked on the curve (ptload), r or s zero (ecdsasign,
#     both published in the signature).  With clang, the identity check
#     inlined into ecdh is reported there too (ecdh, ten lines, has no
#     other test of a secret)
#
# CC=clang checks clang's code: it turned masked selects back into
# branches until the masks went through a barrier (libsec/ecc.c bitmask).
#
# The constant-time check needs valgrind (Linux); CI installs it, and
# there its absence is a failure.  No emulator is needed.
#
# Run from project root: ./tests/host/ecc_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

D="$ROOT/tests/host/ecc"
CC="${CC:-cc}"
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP: no C compiler"; exit 77; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM

INC="-I$ROOT/$EMUHOST/$OBJTYPE/include -I$ROOT/include -I$ROOT/libmp"
# the flags emu's libsec is built with (mkfiles/mkfile-*): -O, not -O2
CFLAGS="-g -O -fno-strict-aliasing -w"
# what ecc.c needs of libsec: the nonce's generator and its HMACs
S="$ROOT/libsec"
SRCS="$S/securezero.c $S/nonce.c $S/hmac.c $S/sha2.c $S/sha256block.c $S/sha256arm64.c $S/sha512block.c $S/sha1.c $S/sha1block.c $S/md5.c $S/md5block.c"

fails=0

if ! $CC $CFLAGS $INC -o "$TMP/ecctest" "$D/ecctest.c" $SRCS 2>"$TMP/cc.log"; then
	cat "$TMP/cc.log"
	echo "FAIL: ecctest does not compile"
	exit 1
fi
# the base point's table is the constants its generator makes
if command -v python3 >/dev/null 2>&1; then
	if python3 "$ROOT/libsec/mkeccbase.py" | cmp -s - "$ROOT/libsec/eccbase.h"; then
		echo "PASS: libsec/eccbase.h is what libsec/mkeccbase.py makes"
	else
		echo "FAIL: libsec/eccbase.h is not what libsec/mkeccbase.py makes"
		fails=$((fails+1))
	fi
fi
if "$TMP/ecctest" "$D/vectors.txt" >"$TMP/out" 2>&1; then
	cat "$TMP/out"
	echo "PASS: known answers, edge cases, round trips, invalid points"
else
	cat "$TMP/out"
	echo "FAIL: ecctest"
	fails=$((fails+1))
fi
# the multiplier is given as many small numbers whatever the scalar (ecc/smallops.h)
if $CC $CFLAGS -DSMALLOPS $INC -o "$TMP/ecctest-ops" "$D/ecctest.c" $SRCS 2>"$TMP/cc.log" && "$TMP/ecctest-ops" operands >"$TMP/out" 2>&1; then
	cat "$TMP/out"
	echo "PASS: no digit of a scalar is 0, and the operands do not tell the scalar"
else
	cat "$TMP/cc.log" "$TMP/out"
	echo "FAIL: ecctest operands"
	fails=$((fails+1))
fi

# ctgrind
if ! command -v valgrind >/dev/null 2>&1 || [ ! -f /usr/include/valgrind/memcheck.h ]; then
	if [ -n "${CI:-}" ]; then
		echo "FAIL: CI has no valgrind (and valgrind's memcheck.h): the constant-time check did not run"
		exit 1
	fi
	echo "SKIP: constant-time check (needs valgrind and its headers)"
else
	# each compiler here: macOS builds with clang, Linux with gcc, and
	# they differ in what they make of a masked select
	ccs="$CC"
	command -v clang >/dev/null 2>&1 && [ "$CC" != clang ] && ccs="$ccs clang"
	for cc in $ccs; do
		$cc $CFLAGS -DCTGRIND $INC -o "$TMP/ecctest-ct" "$D/ecctest.c" $SRCS || { echo "FAIL: ecctest -DCTGRIND does not compile with $cc"; exit 1; }
		for what in ptmul256 ptmul384 basemul256 basemul384 ecdh256 ecdh384 keygen256 keygen384 sign256 sign384; do
			valgrind --error-limit=no --read-inline-info=yes --log-file="$TMP/vg.$what" "$TMP/ecctest-ct" ct "$what" >/dev/null 2>&1
			# the function each report is in
			awk '/depends on uninitialised|Use of uninitialised/ { getline; sub(/.*: /, ""); sub(/ \(.*/, ""); print }' "$TMP/vg.$what" | sort | uniq -c >"$TMP/fns.$what"
			bad=$(awk '{print $2}' "$TMP/fns.$what" | grep -v -x 'randscalar\|ptaffine\|ptload\|ecdsasign\|ecdsasignrnd\|ecdh\|barrier')
			# (barrier: clang on arm64 names it, inlined, for fiszero in
			# those functions; the products alone may have none at all)
			case $what in ptmul*|basemul*) bad=$(awk '{print $2}' "$TMP/fns.$what") ;; esac
			if [ -n "$bad" ]; then
				echo "FAIL: $cc: $what: branches or addresses depend on the secret in:"
				sed 's/^/    /' "$TMP/fns.$what"
				fails=$((fails+1))
			else
				echo "PASS: $cc: $what constant time ($(awk '{n+=$1} END {print n+0}' "$TMP/fns.$what") public decisions)"
			fi
		done
	done
fi

echo "----"
if [ "$fails" -eq 0 ]; then
	echo "ecc: ALL PASS"
	exit 0
fi
echo "ecc: $fails FAILED"
exit 1
