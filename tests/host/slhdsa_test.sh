#!/bin/bash
#
# tests/host/slhdsa_test.sh
#
# libsec/slhdsa*.c, SLH-DSA-SHAKE-192s and -256s (FIPS 205) under
# Keyring's slhdsa192s and slhdsa256s signature algorithms, built on the
# host with tests/host/slhdsa/slhtest.c:
#
#   - known answers (tests/host/slhdsa/vectors.txt, made by gen.py there
#     from slh_ref.py, FIPS 205 written out in Python, and equal byte for
#     byte to OpenSSL's): key generation from the three seeds, the pure
#     deterministic signature with an empty context string (now
#     slh_sign_internal on M'), a signature made elsewhere verified
#   - signing is hedged (FIPS 205 Algorithm 22 line 5: opt_rand is n
#     random bytes; it was PK.seed, the deterministic variant): it takes
#     n bytes from the generator and makes the standard's signature for
#     them, with and without a context string, and two signatures of one
#     message differ; a context string of 256 bytes is refused
#   - what is not such a signature refused: the format this code made
#     before it was held to the standard (its WOTS+ checksum kept only
#     its low byte, the tree and leaf index were other bits of the
#     digest, the FORS key pair address was always 0, and the message was
#     signed without M's header), the internal interface, a context
#     string, signatures cut, lengthened or with a bit changed, in heap
#     buffers exactly their length under ASan and UBSan
#   - a WOTS+ signature chained forward to a message with digits raised
#     by 256 is not the key's signature (it was: only the checksum mod
#     256 was signed), alone and under an XMSS root
#   - an allocation that fails while signing is a failed signature with
#     nothing left in the buffer (slhfault.c; it was success, and a
#     signature that verified with its FORS part or an authentication
#     path zero: a one-time key had signed a second value), a failure
#     while verifying a refusal
#   - constant time (ctgrind): with valgrind, a signature of each set
#     made with SK.seed marked secret reaches no branch or address but
#     the two the source marks public: the length of a one-time key's
#     chain (a digit of the node it signs) and whether the signature
#     made verifies
#   - where OpenSSL's SLH-DSA can be reached from Python (ossl.py: the
#     OpenSSL inside the cryptography package), random keys and messages
#     against it both ways
#
# No emulator is needed.  The sanitizers' part is skipped where the
# compiler has none.
#
# Run from project root: ./tests/host/slhdsa_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

D="$ROOT/tests/host/slhdsa"
CC="${CC:-cc}"
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP: no C compiler"; exit 77; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM

INC="-I$ROOT/$EMUHOST/$OBJTYPE/include -I$ROOT/include -I$ROOT/libmp"
SRC=""
for f in slhdsa slhdsa_fors slhdsa_wots slhdsa_tree slhdsa_hash securezero; do
	SRC="$SRC $ROOT/libsec/$f.c"
done
# the flags emu's libsec is built with (mkfiles/mkfile-*): -O, not -O2
CFLAGS="-g -O -fno-strict-aliasing -fcommon -w"
SAN="-g -O1 -fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer -fno-strict-aliasing -fcommon -w"

fails=0

# SHAKE is not what is tested here and is nearly all of the time (a
# signature is three million hashes): it is built once, as fast as the
# compiler makes it and without the sanitizers, for both programs
if ! $CC -O3 -fno-strict-aliasing -fcommon -w $INC -c -o "$TMP/sha3.o" "$ROOT/libsec/sha3.c" 2>"$TMP/cc.log"; then
	cat "$TMP/cc.log"
	echo "FAIL: sha3.c does not compile"
	exit 1
fi
SRC="$SRC $TMP/sha3.o"

if ! $CC $CFLAGS $INC -o "$TMP/slhtest" "$D/slhtest.c" $SRC 2>"$TMP/cc.log"; then
	cat "$TMP/cc.log"
	echo "FAIL: slhtest does not compile"
	exit 1
fi

if "$TMP/slhtest" "$D/vectors.txt" >"$TMP/out" 2>&1; then
	sed 's/^/  /' "$TMP/out"
	echo "PASS: FIPS 205 known answers; other formats, lengths and changed signatures refused"
else
	sed 's/^/  /' "$TMP/out"
	echo "FAIL: known answers"
	fails=$((fails+1))
fi

if "$TMP/slhtest" forge >"$TMP/out" 2>&1; then
	sed 's/^/  /' "$TMP/out"
	echo "PASS: a WOTS+ signature chained forward is not a signature"
else
	sed 's/^/  /' "$TMP/out"
	echo "FAIL: a WOTS+ signature chained forward to another message is accepted"
	fails=$((fails+1))
fi

# allocation failures: the library with malloc renamed, so that slhfault.c
# can refuse the ones it chooses
ok=1
OBJ=""
for f in slhdsa slhdsa_fors slhdsa_wots slhdsa_tree slhdsa_hash securezero; do
	$CC $CFLAGS $INC -Dmalloc=slhfault_malloc -c -o "$TMP/f_$f.o" "$ROOT/libsec/$f.c" 2>>"$TMP/cc.log" || ok=0
	OBJ="$OBJ $TMP/f_$f.o"
done
if [ $ok = 1 ] && $CC $CFLAGS $INC -o "$TMP/slhfault" "$D/slhfault.c" $OBJ "$TMP/sha3.o" 2>>"$TMP/cc.log"; then
	if "$TMP/slhfault" >"$TMP/out" 2>&1; then
		sed 's/^/  /' "$TMP/out"
		echo "PASS: a failed allocation is a failed signature, a refused verification, no key"
	else
		sed 's/^/  /' "$TMP/out"
		echo "FAIL: allocation failure while signing or verifying"
		fails=$((fails+1))
	fi
else
	cat "$TMP/cc.log"
	echo "FAIL: slhfault does not compile"
	fails=$((fails+1))
fi

# the same under the sanitizers: one known answer a set, every signature
# from elsewhere at its lengths
# Apple's AddressSanitizer has no leak detector, and aborts if asked for one
leaks=1 checked="ASan, UBSan, leaks"
[ "$(uname -s)" = Darwin ] && leaks=0 checked="ASan, UBSan"

echo 'int main(void){return 0;}' >"$TMP/san.c"
if $CC $SAN -o "$TMP/san" "$TMP/san.c" >/dev/null 2>&1 && "$TMP/san"; then
	if ! $CC $SAN $INC -o "$TMP/slhtest-san" "$D/slhtest.c" $SRC 2>"$TMP/cc.log"; then
		cat "$TMP/cc.log"
		echo "FAIL: slhtest does not compile with the sanitizers"
		exit 1
	fi
	if ASAN_OPTIONS=detect_leaks=$leaks "$TMP/slhtest-san" "$D/vectors.txt" quick >"$TMP/out" 2>&1; then
		echo "PASS: no sanitizer report ($checked) in key generation, signing and verifying"
	else
		tail -30 "$TMP/out" | sed 's/^/  /'
		echo "FAIL: under ASan and UBSan"
		fails=$((fails+1))
	fi
else
	echo "SKIP: sanitizers (this compiler has none)"
fi

# Constant time (ctgrind): a signature is made under valgrind with
# SK.seed, which every one-time key and FORS secret is made of, undefined
# to memcheck (slhtest.c's ct says why SK.prf is not).  Every branch or
# address it reports must be on a line the source marks "public": how
# far a one-time key's chain is taken, which is a digit of the node it
# signs, and whether the finished signature verifies.  Some two minutes
# a signature there, so the runs are made side by side.
if ! command -v valgrind >/dev/null 2>&1 || [ ! -f /usr/include/valgrind/memcheck.h ]; then
	if [ -n "${CI:-}" ] && [ "$(uname -s)" = Linux ]; then
		echo "FAIL: CI has no valgrind (and valgrind's memcheck.h): the constant-time check did not run"
		exit 1
	fi
	echo "SKIP: constant-time check (needs valgrind and its headers)"
else
	runs="$CC:-O:192 $CC:-O2:192 $CC:-O:256"
	command -v clang >/dev/null 2>&1 && [ "$CC" != clang ] && runs="$runs clang:-O:192"
	LIB="$ROOT/libsec/slhdsa.c $ROOT/libsec/slhdsa_fors.c $ROOT/libsec/slhdsa_wots.c $ROOT/libsec/slhdsa_tree.c $ROOT/libsec/slhdsa_hash.c $ROOT/libsec/securezero.c"
	i=0
	for r in $runs; do
		i=$((i+1))
		cc=${r%%:*}; opt=${r#*:}; opt=${opt%:*}; set=${r##*:}
		# the library at the flags asked for; SHAKE as above (sha3_test.sh has its own check)
		$cc -g $opt -fno-strict-aliasing -fcommon -w -DCTGRIND $INC -o "$TMP/slhtest-ct$i" "$D/slhtest.c" $LIB "$TMP/sha3.o" || { echo "FAIL: slhtest -DCTGRIND does not compile with $cc $opt"; exit 1; }
		(valgrind --error-limit=no --read-inline-info=yes --log-file="$TMP/vg$i" "$TMP/slhtest-ct$i" ct $set >/dev/null 2>&1; echo $? >"$TMP/vgrc$i") &
	done
	wait
	i=0
	for r in $runs; do
		i=$((i+1))
		cc=${r%%:*}; opt=${r#*:}; opt=${opt%:*}; set=${r##*:}
		if [ "$(cat "$TMP/vgrc$i")" != 0 ]; then
			echo "FAIL: $cc $opt: SLH-DSA-${set}s: signing with the seed marked secret failed"
			fails=$((fails+1))
			continue
		fi
		# the place each report is at: "function (file:line)"
		awk '/depends on uninitialised|Use of uninitialised/ { getline; sub(/.*: /, ""); print }' "$TMP/vg$i" | sort -u >"$TMP/places"
		bad=""
		n=0
		while read -r fn where; do
			n=$((n+1))
			file=$(echo "$where" | sed -n 's/^(\(.*\):\([0-9]*\))$/\1/p')
			line=$(echo "$where" | sed -n 's/^(\(.*\):\([0-9]*\))$/\2/p')
			if [ -f "$ROOT/libsec/$file" ] && [ -n "$line" ] && sed -n "${line}p" "$ROOT/libsec/$file" | grep -q 'public'; then
				continue
			fi
			bad="$bad
$fn $where"
		done <"$TMP/places"
		if [ -n "$bad" ]; then
			echo "FAIL: $cc $opt: SLH-DSA-${set}s: signing has branches or addresses that depend on SK.seed outside its public decisions:$bad" | sed '2,$s/^/    /'
			fails=$((fails+1))
		elif [ $n -eq 0 ]; then
			echo "FAIL: $cc $opt: SLH-DSA-${set}s: valgrind reported nothing: the seed was not marked secret"
			fails=$((fails+1))
		else
			echo "PASS: $cc $opt: SLH-DSA-${set}s: signing is constant time in SK.seed but for its public decisions ($n places: a chain's length, the signature's own check)"
		fi
	done
fi

# OpenSSL, live
if command -v python3 >/dev/null 2>&1; then
	python3 "$D/cross.py" "$TMP/slhtest" 1 >"$TMP/out" 2>&1
	rc=$?
	if [ $rc -eq 0 ]; then
		echo "PASS: $(tail -1 "$TMP/out")"
	elif [ $rc -eq 77 ]; then
		cat "$TMP/out"
	else
		sed 's/^/  /' "$TMP/out"
		echo "FAIL: libsec and OpenSSL disagree"
		fails=$((fails+1))
	fi
else
	echo "SKIP: OpenSSL cross-check (no python3)"
fi

echo "----"
if [ "$fails" -eq 0 ]; then
	echo "slhdsa: ALL PASS"
	exit 0
fi
echo "slhdsa: $fails FAILED"
exit 1
