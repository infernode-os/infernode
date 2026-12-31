#!/bin/bash
#
# tests/host/ct_leak_arm64_test.sh
#
# ct_leak_test.sh's question asked of the code an AArch64 compiler makes
# of libsec, which no x86-64 run sees (aesarm64.c, ghasharm64.c,
# sha256arm64.c, and what gcc and clang make of ecc.c and the lattice
# code there), with the AArch64 leak tools of pdfinn/crypto-notes
# (tools/ct, not in this tree) and ct_leak_test.sh's three adapters:
#
#   - armtaint steps each call following the secrets: none reaches a
#     branch, an address or a variable-time instruction but for the
#     decisions tests/host/ctleak/accept lists (the same file and the
#     same decisions as on x86-64).  Built by gcc at -O (the emulator's
#     flags), at -O2, and at -O2 -mgeneral-regs-only (the native
#     kernels'), and by clang at -O and -O2.
#   - scan runs each call on many secrets and compares what is left:
#     nothing made from a secret on the stack, the heap or in data (the
#     -O builds; the first two adapters).  What is left in registers is
#     beyond C.
#
# Not run: SLH-DSA whole (adapter3.c has its parts, on small trees: a key is 3,300 million instructions, days under a
# stepper in an emulator) and RSA's private operation: armtaint also
# runs each call with its secrets all zero, and a key whose numbers are
# 0 is no key (libmp stops at the division).
#
# On AArch64 Linux the code runs on the processor.  Elsewhere it runs
# under qemu-aarch64 with a cross compiler (aarch64-linux-gnu-gcc, and
# clang if there is one): an emulated processor's instructions are the
# same instructions, but QEMU as Ubuntu 24.04 has it (8.2) stops on SVE
# stores, so SVE is off, which nothing in libsec uses.  A board is a
# second opinion and the only place for the timing test:
# docs/CT-LEAK-BOARDS.md.
#
# CT_TOOLS names crypto-notes' tools/ct (default: ../crypto-notes/tools/ct
# beside this tree).  Needs python3 and llvm-objdump.  Skips without
# them.  Half an hour under an emulator; not a test CI runs.
#
# Run from project root: ./tests/host/ct_leak_arm64_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
D="$ROOT/tests/host/ctleak"
TOOLS="${CT_TOOLS:-$ROOT/../crypto-notes/tools/ct}"

[ "$(uname -s)" = Linux ] || { echo "SKIP: armtaint runs on Linux"; exit 77; }
[ -f "$TOOLS/armtaint/armtaint.py" ] || { echo "SKIP: no tools at $TOOLS (set CT_TOOLS to crypto-notes' tools/ct)"; exit 77; }
for c in python3 llvm-objdump; do
	command -v $c >/dev/null 2>&1 || { echo "SKIP: no $c"; exit 77; }
done

if [ "$(uname -m)" = aarch64 ]; then
	GCC=gcc
	CLANG=clang
	unset RUN
else
	command -v qemu-aarch64 >/dev/null 2>&1 || { echo "SKIP: not AArch64 and no qemu-aarch64"; exit 77; }
	command -v aarch64-linux-gnu-gcc >/dev/null 2>&1 || { echo "SKIP: not AArch64 and no aarch64-linux-gnu-gcc"; exit 77; }
	GCC=aarch64-linux-gnu-gcc
	CLANG="clang --target=aarch64-linux-gnu"
	export RUN="qemu-aarch64 -cpu max,sve=off"
	export QEMU_LD_PREFIX="${QEMU_LD_PREFIX:-/usr/aarch64-linux-gnu}"
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM

# the tools build beside their sources: in a copy, not in their checkout
cp -r "$TOOLS" "$TMP/ct"
T="$TMP/ct"
B="$TMP/build"
if ! (cd "$T/armtaint" && make CC="$GCC" OUT="$B" && cd "$T/scan" && make CC="$GCC" OUT="$B") >"$TMP/make.log" 2>&1; then
	tail -20 "$TMP/make.log"
	echo "SKIP: armtaint and scan do not build here"
	exit 77
fi
echo 'int main(void){return 0;}' >"$TMP/t.c"
# LLVM 14's objcopy refuses a static program ("Link field value ... is not
# a symbol table"); binutils' takes the same options
if ! { $GCC -static -o "$TMP/t" "$TMP/t.c" && llvm-objcopy "$TMP/t" "$TMP/t2"; } >/dev/null 2>&1; then
	mkdir "$TMP/bin" && ln -s "$(command -v aarch64-linux-gnu-objcopy || command -v objcopy)" "$TMP/bin/llvm-objcopy"
	PATH="$TMP/bin:$PATH"
fi
if ! $CLANG -static -o "$TMP/t" "$TMP/t.c" >/dev/null 2>&1 || ! $RUN "$TMP/t"; then
	CLANG=""
fi

# as ct_leak_test.sh has them
INC="-I$ROOT/Linux/arm64/include -I$ROOT/include -I$ROOT/libmp"
SRCS=""
for f in ecc securezero nonce hmac sha2 sha256block sha256arm64 sha512block sha1 sha1block md5 md5block \
	mlkem mlkem_poly mlkem_ntt mldsa mldsa_poly mldsa_ntt sha3 \
	aes aesamd64 aesarm64 aesgcm ghashamd64 ghasharm64 x25519; do
	SRCS="$SRCS $ROOT/libsec/$f.c"
done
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

fails=0

# one name cc flags...: the adapters built by cc at the flags, through armtaint; the -O builds through scan
one() {
	name=$1; cc=$2; shift 2
	if ! CC="$cc" bash "$T/armtaint/link.sh" "$TMP/$name" libsec "$D/adapter.c" $SRCS $INC "$@" $COMMON >"$TMP/cc.log" 2>&1 ||
	   ! CC="$cc" bash "$T/armtaint/link.sh" "$TMP/$name-2" libsec2 "$D/adapter2.c" $SRCS2 $INC2 "$@" $COMMON >>"$TMP/cc.log" 2>&1 ||
	   ! CC="$cc" bash "$T/armtaint/link.sh" "$TMP/$name-3" libsec3 "$D/adapter3.c" $SRCS3 $INC "$@" $COMMON >>"$TMP/cc.log" 2>&1; then
		tail -5 "$TMP/cc.log"
		echo "FAIL: $name: the adapters do not build"
		fails=$((fails + 1))
		return
	fi
	rm -f "$TMP/out" "$TMP/out2" "$TMP/out3"
	if (cd "$T/armtaint" && CC="$cc" python3 armtaint.py --build "$B" "$TMP/$name/libsec" --accept "$D/accept" >"$TMP/out" 2>&1 &&
	    CC="$cc" python3 armtaint.py --build "$B" "$TMP/$name-2/libsec2" --only '^libsec2 (?!slhdsa|rsa)' --accept "$D/accept" >"$TMP/out2" 2>&1 &&
	    CC="$cc" python3 armtaint.py --build "$B" "$TMP/$name-3/libsec3" --accept "$D/accept" >"$TMP/out3" 2>&1); then
		echo "PASS: $name: armtaint: $(grep operations "$TMP/out"); $(grep operations "$TMP/out2"); $(grep operations "$TMP/out3")"
	else
		cat "$TMP/out" "$TMP/out2" "$TMP/out3" 2>/dev/null | grep -v '^ *accepted\|^not used\|^ok' | cut -c1-400 | sed 's/^/  /'
		echo "FAIL: $name: armtaint"
		fails=$((fails + 1))
	fi
	case "$*" in
	-O)
		(cd "$T/scan" && python3 scan.py --build "$B" "$TMP/$name/@/libsec.so" >"$TMP/out" 2>&1
		 python3 scan.py --build "$B" "$TMP/$name-2/@/libsec2.so" --only '^libsec2 (?!slhdsa|rsa)' >"$TMP/out2" 2>&1)
		if grep -q 'operations' "$TMP/out" && grep -q 'operations' "$TMP/out2" &&
		   ! cat "$TMP/out" "$TMP/out2" | grep -q '^ *\(stack\|heap\|data\|memory\|input\|changed\|allocation\|unsteady[-a-z]*\|empty\|few\):'; then
			echo "PASS: $name: scan: nothing of a secret left on the stack, the heap or in data ($(grep operations "$TMP/out" | sed 's/,.*//'), $(grep operations "$TMP/out2" | sed 's/,.*//'))"
		else
			cat "$TMP/out" "$TMP/out2" | grep -v '^ *\(registers\|vectors\):\|^not used' | cut -c1-400 | sed 's/^/  /'
			echo "FAIL: $name: scan"
			fails=$((fails + 1))
		fi
		;;
	esac
}

one gcc-O "$GCC" -O
one gcc-O2 "$GCC" -O2
one gcc-O2-kernel "$GCC" -O2 -mgeneral-regs-only
if [ -n "$CLANG" ]; then
	one clang-O "$CLANG" -O
	one clang-O2 "$CLANG" -O2
else
	echo "SKIP: no clang for AArch64"
fi

echo "----"
if [ $fails -eq 0 ]; then
	echo "ct_leak_arm64: ALL PASS"
	exit 0
fi
echo "ct_leak_arm64: $fails FAILED"
exit 1
