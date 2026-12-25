#!/bin/bash
#
# tests/host/ct_leak_test.sh
#
# libsec's core primitives under the leak tools of crypto-notes
# (pdfinn/crypto-notes, tools/ct), which are not in this tree: P-384
# ECDH, ECDSA signing and key generation, ML-KEM-768 and -1024 key
# generation, encapsulation and decapsulation (of a good, a changed and a
# random ciphertext), ML-DSA-65 and -87 key generation and signing (the
# two take their secret vectors by different samplers), AES-256-GCM both
# ways (a good and a bad tag), HMAC-SHA-384 and X25519, described for
# the tools by tests/host/ctleak/adapter.c and built by gcc and by clang
# at the emulator's -O, with its hardening flags, and at the native
# kernels' -O2.  adapter2.c has the rest of libsec, and adapter3.c the
# post-quantum pieces a whole call hides: an ML-DSA signature by its
# first attempt, ML-KEM's key generation under a public matrix, and what
# an SLH-DSA signature is made of (its randomizer, a FORS and an XMSS
# signature).
#
#   - steptaint steps each call on the processor and follows the secret
#     inputs through registers, flags and memory.  A branch, an address
#     or an instruction of variable time that a secret reaches fails,
#     but for the decisions tests/host/ctleak/accept lists with their
#     reasons.  Unlike the ctgrind checks of ecc_test.sh and its
#     fellows, it sees a conditional move from memory, a division and
#     vector code, and a clean run holds for every value of the secrets.
#   - with --cleared, nothing made from a secret may be left on the
#     stack or the heap when the call returns.  The top-level functions
#     cleared the buffers they name; the field arithmetic, Keccak's
#     permutation, the SHA-2 block function and X25519's multiplication
#     left sums, products and schedules made from the key in their own
#     frames (784 bytes after an ECDH), which libsec/securezero.c's
#     secureStackClear now clears.  Registers are beyond C, and
#     accepted.
#   - no conditional move from memory and no floating point anywhere in
#     the objects, on every path and not only those run.
#
# -t also runs the timing test on the gcc -O build: some twenty minutes,
# and on a shared machine its limits are coarse; not for CI.
#
# On AArch64 Linux armtaint does steptaint's work (branches, addresses,
# shift counts and variable-time instructions; not what is left behind)
# at -O and at the native kernels' -O2 -mgeneral-regs-only, by gcc and by
# clang.  Timing on a board: docs/CT-LEAK-BOARDS.md.
#
# Needs x86-64 Linux with AVX and cargo, or AArch64 Linux with llvm;
# python3 and the tools: CT_TOOLS names crypto-notes' tools/ct (default:
# ../crypto-notes/tools/ct beside this tree).  Skips without them.
#
# Run from project root: ./tests/host/ct_leak_test.sh [-t]
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

D="$ROOT/tests/host/ctleak"
TOOLS="${CT_TOOLS:-$ROOT/../crypto-notes/tools/ct}"
timing=0
slh=0
for a in "$@"; do
	[ "$a" = "-t" ] && timing=1
	[ "$a" = "-s" ] && slh=1
done

[ "$(uname -s)" = Linux ] || { echo "SKIP: the leak tools run on Linux"; exit 77; }
case "$(uname -m)" in
x86_64)
	need="cargo python3 gcc"
	grep -qw avx /proc/cpuinfo || { echo "SKIP: steptaint needs AVX"; exit 77; }
	;;
aarch64)
	need="llvm-objdump llvm-symbolizer python3 gcc"
	;;
*)
	echo "SKIP: the leak tools are for x86-64 and AArch64"
	exit 77
	;;
esac
[ -f "$TOOLS/ct.h" ] || { echo "SKIP: no leak tools at $TOOLS (set CT_TOOLS to crypto-notes' tools/ct)"; exit 77; }
for c in $need; do
	command -v $c >/dev/null 2>&1 || { echo "SKIP: no $c"; exit 77; }
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM

# the tools build beside their sources: in a copy, not in their checkout
cp -r "$TOOLS" "$TMP/ct"
T="$TMP/ct"
taint=steptaint
[ "$(uname -m)" = aarch64 ] && taint=armtaint
if ! (cd "$T/$taint" && make) >"$TMP/make.log" 2>&1; then
	tail -20 "$TMP/make.log"
	echo "SKIP: $taint does not build here"
	exit 77
fi

INC="-I$ROOT/$EMUHOST/$OBJTYPE/include -I$ROOT/include -I$ROOT/libmp"
SRCS=""
for f in ecc securezero nonce hmac sha2 sha256block sha256arm64 sha512block sha1 sha1block md5 md5block \
	mlkem mlkem_poly mlkem_ntt mldsa mldsa_poly mldsa_ntt sha3 \
	aes aesamd64 aesarm64 aesgcm ghashamd64 ghasharm64 x25519; do
	SRCS="$SRCS $ROOT/libsec/$f.c"
done
# the second adapter: the rest of libsec, Keyring's Ed25519 and libmp's RSA
INC2="$INC -I$ROOT/libinterp -I$ROOT/libkeyring"
SRCS2=""
for f in ecc securezero nonce mpnonce hmac hmacdrbg sha2 sha256block sha256arm64 sha512block sha1 sha1block md5 md5block sha3 \
	aes aesamd64 aesarm64 aesgcm ghashamd64 ghasharm64 x25519 secp256k1 chacha poly1305 ccpoly \
	rsaencrypt rsadecrypt rsafill rsaalloc rsagen probably_prime smallprimetest genprime \
	slhdsa slhdsa_fors slhdsa_hash slhdsa_tree slhdsa_wots; do
	SRCS2="$SRCS2 $ROOT/libsec/$f.c"
done
for f in mpaux mpadd mpsub mpcmp mpmul mpleft mpright mpvecadd mpvecsub mpvecdigmuladd mpveccmp mpdigdiv mpdiv mpmod \
	mpexp mpextendedgcd mpinvert betomp letomp mptobe mprand mptoi mptoui; do
	SRCS2="$SRCS2 $ROOT/libmp/$f.c"
done
SRCS2="$SRCS2 $ROOT/lib9/u32.c $ROOT/lib9/u64.c"
# the third: SLH-DSA's sources; dsaone.c and kemone.c take ML-DSA's and ML-KEM's in
SRCS3="$D/dsaone.c $D/kemone.c"
for f in sha3 securezero mlkem mlkem_poly mlkem_ntt mldsa mldsa_poly mldsa_ntt \
	slhdsa slhdsa_fors slhdsa_hash slhdsa_tree slhdsa_wots; do
	SRCS3="$SRCS3 $ROOT/libsec/$f.c"
done
COMMON="-fno-strict-aliasing -fcommon -w"
HARD="-fstack-protector-strong -fstack-clash-protection"

fails=0
ccs=gcc
command -v clang >/dev/null 2>&1 && ccs="$ccs clang"

# armtaint NAME LIB ADAPTER ONLY WHAT SOURCES AND FLAGS...
arm() {
	name=$1 lib=$2 adapter=$3 only=$4 what=$5
	shift 5
	if ! CC=$cc bash "$T/armtaint/link.sh" "$TMP/$name" $lib "$D/$adapter" "$@" $COMMON >"$TMP/cc.log" 2>&1; then
		tail -20 "$TMP/cc.log"
		echo "FAIL: $name: $adapter does not build"
		fails=$((fails+1))
	elif python3 "$T/armtaint/armtaint.py" "$TMP/$name/$lib" --accept "$D/accept" --only "^$lib $only" >"$TMP/out" 2>&1 &&
	     grep -q '^ok' "$TMP/out"; then
		echo "PASS: $name: no secret reaches a branch, an address or a variable-time instruction: $what ($(grep -c '^ok' "$TMP/out") operations)"
	else
		grep -v '^ *accepted\|^not used' "$TMP/out" | cut -c1-400 | sed 's/^/  /'
		echo "FAIL: $name: armtaint, $what"
		fails=$((fails+1))
	fi
}

if [ $taint = armtaint ]; then
	# LLVM 14's objcopy refuses a static program ("Link field value ... is
	# not a symbol table"); binutils' takes the same options
	if ! { gcc -static -x c -o "$TMP/st" - <<<'int main(void){return 0;}' && llvm-objcopy "$TMP/st" "$TMP/st2"; } >/dev/null 2>&1; then
		mkdir "$TMP/bin" && ln -s "$(command -v objcopy)" "$TMP/bin/llvm-objcopy"
		PATH="$TMP/bin:$PATH"
	fi
	most="(?!rsa|slhdsa)"
	for cc in $ccs; do
		for v in "O:-O" "Okernel:-O2 -mgeneral-regs-only"; do
			flags="${v#*:}"
			n="$cc-${v%%:*}"
			arm $n libsec adapter.c "" "P-384, ML-KEM, ML-DSA, AES-GCM, HMAC, X25519" $SRCS $INC $flags
			arm $n-2 libsec2 adapter2.c "$most" "P-256, secp256k1, Ed25519, ChaCha20-Poly1305, AES, the DRBG, the digests" $SRCS2 $INC2 $flags
			arm $n-3 libsec3 adapter3.c "" "ML-DSA's attempt, ML-KEM's vectors, SLH-DSA's signature" $SRCS3 $INC $flags
		done
	done
	[ $fails -eq 0 ] || exit 1
	exit 0
fi
for cc in $ccs; do
	for v in "O:-O" "Ohard:-O $HARD" "O2:-O2"; do
		name="$cc-${v%%:*}"
		flags="${v#*:}"
		if ! CC=$cc bash "$T/link.sh" "$TMP/$name" libsec "$D/adapter.c" $SRCS $INC $flags $COMMON >"$TMP/cc.log" 2>&1; then
			tail -20 "$TMP/cc.log"
			echo "FAIL: $name: the adapter does not build"
			fails=$((fails+1))
			continue
		fi
		so="$TMP/$name/@/libsec.so"
		# MXCSR as Intel's guidance has it: with another, steptaint reports every vector multiplication
		if STEPTAINT_PLACE=0,0,0,1fbf python3 "$T/steptaint/steptaint.py" "$so" --accept "$D/accept" --cleared >"$TMP/out" 2>&1; then
			echo "PASS: $name: no secret reaches a branch, an address or a variable-time instruction, none is left on stack or heap ($(grep -c '^ok' "$TMP/out") operations)"
		else
			grep -v '^ *accepted\|^not used' "$TMP/out" | cut -c1-400 | sed 's/^/  /'
			echo "FAIL: $name: steptaint"
			fails=$((fails+1))
		fi
		for tool in cmov float; do
			if python3 "$T/$tool/$tool.py" "$TMP/$name/0/libsec.so" >"$TMP/out" 2>&1; then
				:
			else
				sed 's/^/  /' "$TMP/out" | tail -20
				echo "FAIL: $name: $tool"
				fails=$((fails+1))
			fi
		done

		if ! CC=$cc bash "$T/link.sh" "$TMP/$name-2" libsec2 "$D/adapter2.c" $SRCS2 $INC2 $flags $COMMON >"$TMP/cc.log" 2>&1; then
			tail -20 "$TMP/cc.log"
			echo "FAIL: $name: the second adapter does not build"
			fails=$((fails+1))
			continue
		fi
		so="$TMP/$name-2/@/libsec2.so"
		# RSA is 45 million instructions a call: once.  SLH-DSA is thousands of millions: with -s
		if STEPTAINT_PLACE=0,0,0,1fbf python3 "$T/steptaint/steptaint.py" "$so" --accept "$D/accept" --cleared --only '^libsec2 (?!rsa|slhdsa)' >"$TMP/out" 2>&1 &&
		   STEPTAINT_PLACE=0,0,0,1fbf python3 "$T/steptaint/steptaint.py" "$so" --accept "$D/accept" --cleared --once --only '^libsec2 rsa' >"$TMP/out2" 2>&1; then
			echo "PASS: $name: the same of P-256, secp256k1, Ed25519, ChaCha20-Poly1305, AES in C, the DRBG, the digests and RSA ($(cat "$TMP/out" "$TMP/out2" | grep -c '^ok') operations)"
		else
			cat "$TMP/out" "$TMP/out2" 2>/dev/null | grep -v '^ *accepted\|^not used' | cut -c1-400 | sed 's/^/  /'
			echo "FAIL: $name: steptaint, the second adapter"
			fails=$((fails+1))
		fi
		rm -f "$TMP/out2"
		if ! CC=$cc bash "$T/link.sh" "$TMP/$name-3" libsec3 "$D/adapter3.c" $SRCS3 $INC $flags $COMMON >"$TMP/cc.log" 2>&1; then
			tail -20 "$TMP/cc.log"
			echo "FAIL: $name: the third adapter does not build"
			fails=$((fails+1))
		elif STEPTAINT_PLACE=0,0,0,1fbf python3 "$T/steptaint/steptaint.py" "$TMP/$name-3/@/libsec3.so" --accept "$D/accept" --cleared --once >"$TMP/out" 2>&1; then
			echo "PASS: $name: the same of ML-DSA's attempt, ML-KEM's vectors and SLH-DSA's signature ($(grep -c '^ok' "$TMP/out") operations)"
		else
			grep -v '^ *accepted\|^not used' "$TMP/out" | cut -c1-400 | sed 's/^/  /'
			echo "FAIL: $name: steptaint, the third adapter"
			fails=$((fails+1))
		fi
		if [ $slh = 1 ] && [ "$name" = gcc-O ]; then
			if STEPTAINT_PLACE=0,0,0,1fbf python3 "$T/steptaint/steptaint.py" "$so" --accept "$D/accept" --cleared --once --only '^libsec2 slhdsa192s keygen' >"$TMP/out" 2>&1; then
				echo "PASS: $name: SLH-DSA-192s key generation"
			else
				grep -v '^ *accepted\|^not used' "$TMP/out" | cut -c1-400 | sed 's/^/  /'
				echo "FAIL: $name: steptaint, SLH-DSA"
				fails=$((fails+1))
			fi
		fi
		for tool in cmov float; do
			acc=""
			[ $tool = cmov ] && acc="--accept $D/accept-cmov"
			if python3 "$T/$tool/$tool.py" "$TMP/$name-2/0/libsec2.so" $acc >"$TMP/out" 2>&1; then
				:
			else
				sed 's/^/  /' "$TMP/out" | tail -20
				echo "FAIL: $name: $tool, the second adapter"
				fails=$((fails+1))
			fi
		done
	done
done
[ $fails -eq 0 ] && echo "PASS: no conditional move from memory, no floating point"

if [ $timing = 1 ]; then
	if ! python3 -c 'import numpy, scipy' 2>/dev/null; then
		echo "SKIP: the timing test needs numpy and scipy ($TOOLS/requirements.txt)"
	elif ! (cd "$T" && make) >"$TMP/make.log" 2>&1; then
		tail -20 "$TMP/make.log"
		echo "SKIP: the sampler does not build"
	elif (cd "$T" && python3 run.py "$TMP/time" "$TMP/gcc-O/@/libsec.so:fixedkey" --accept "$D/accept-time" \
		--only 'ecdh|decaps|encaps|hmac|x25519|aes256gcm' --rounds 2 --seconds 20 --finer 5) >"$TMP/out" 2>&1; then
		grep '^libsec\.' "$TMP/out" | sed 's/^/  /'
		echo "PASS: timing does not follow the secrets, to the limits shown"
	else
		tail -20 "$TMP/out" | sed 's/^/  /'
		echo "FAIL: timing"
		fails=$((fails+1))
	fi
fi

[ $fails -eq 0 ] || exit 1
exit 0
