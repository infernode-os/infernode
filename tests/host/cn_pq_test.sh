#!/bin/sh
#
# libsec's post-quantum code against crypto-notes' standards note
# (pdfinn/crypto-notes, notes/000014-standards): ML-KEM-768 and -1024,
# ML-DSA-65 and -87, SLH-DSA-SHAKE-192s and -256s.
#
# The note keeps cases from NIST's ACVP, Wycheproof and others, and for
# each standard a generator (tools/random/FipsNNN.py SEED COUNT) written
# from the standard's mathematics in another form than an implementation
# has, which gives answers for the inner functions no library exposes:
# Compress and Decompress, the encodings, the samplers, the NTTs,
# Decompose and the hints near every boundary, the hint's encoding with
# bad ones, WOTS+, FORS and hypertree signatures on parameter sets small
# enough to run thousands of.  tests/host/cnvectors/pq{kem,dsa,slh}.c
# read the note's lines directly and run libsec's functions, the static
# ones included, on each; what libsec has not is counted and passed
# over.  Built with gcc under ASan and UBSan and with clang.
#
#	CN_STANDARDS=/path/to/crypto-notes/notes/000014-standards
#	CN_SEED=n	the generators' seed (default 1: the same cases every run)
#	CN_COUNT=n	how many rounds of each generator (default 300)
#
# Exit 77 (skip) without the note or python3.  No emulator needed.
#
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}
N=${CN_STANDARDS:-$ROOT/../crypto-notes/notes/000014-standards}
SEED=${CN_SEED:-1}
COUNT=${CN_COUNT:-300}

if [ ! -f "$N/tools/random/Fips203.py" ]; then
	echo "SKIP: no crypto-notes standards note at $N (set CN_STANDARDS)"
	exit 77
fi
if ! command -v python3 >/dev/null 2>&1; then
	echo "SKIP: no python3"
	exit 77
fi
case "$(uname -s)-$(uname -m)" in
Linux-x86_64)	HOSTINC=$ROOT/Linux/amd64/include ;;
Linux-aarch64)	HOSTINC=$ROOT/Linux/arm64/include ;;
Darwin-arm64)	HOSTINC=$ROOT/MacOSX/arm64/include ;;
*)	echo "SKIP: no host include directory for $(uname -s)-$(uname -m)"; exit 77 ;;
esac

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
cd "$ROOT" || exit 1
INC="-I$HOSTINC -I$ROOT/include -I$ROOT/libmp"
V=tests/host/cnvectors
COMMON="libsec/securezero.c libsec/sha3.c lib9/u32.c lib9/u64.c"
KEM="$V/pqkem.c libsec/mlkem.c libsec/mlkem_ntt.c $COMMON"
DSA="$V/pqdsa.c libsec/mldsa_ntt.c libsec/mldsa_poly.c $COMMON"
SLH="$V/pqslh.c libsec/sha2.c libsec/sha256block.c libsec/sha512block.c libsec/sha256arm64.c
	libsec/slhdsa_hash.c libsec/slhdsa_wots.c libsec/slhdsa_tree.c libsec/slhdsa_fors.c $COMMON"

# the generators' cases; the whole schemes are in them where the python
# package cryptography has ML-KEM and ML-DSA
(cd "$N" && python3 -I tools/random/Fips203.py "$SEED" "$COUNT" >"$T/g203" &&
	python3 -I tools/random/Fips204.py "$SEED" "$COUNT" >"$T/g204" &&
	python3 -I tools/random/Fips205.py "$SEED" $((COUNT * 3)) >"$T/g205") || {
	echo "FAIL: the note's generators did not run"
	exit 1
}
grep -q '^ML-KEM-1024.Decaps-seed' "$T/g203" || echo "note: python's cryptography has no ML-KEM: whole ML-KEM from the stored cases only"
grep -q '^ML-DSA-87.Verify' "$T/g204" || echo "note: python has no cryptography with ML-DSA, or no pycryptodome: whole ML-DSA from the stored cases only"

K="$T/g203 $(ls "$N"/vectors/Fips203/sample/*.vec "$N"/vectors/Fips203/checks.vec 2>/dev/null)"
D="$T/g204 $(ls "$N"/vectors/Fips204/sample/*.vec "$N"/second/vectors/Fips204Second/*.vec 2>/dev/null)"
H="$T/g205 $(ls "$N"/vectors/Fips205/sample/*.vec "$N"/vectors/Fips205/circl.txt 2>/dev/null)"

fail=0
run() {	# name least-checks program files
	name=$1; least=$2; shift 2
	out=$(ASAN_OPTIONS=detect_leaks=0 "$@" 2>&1)
	st=$?
	checks=$(echo "$out" | sed -n 's/.* \([0-9]*\) checks, .*/\1/p' | tail -1)
	if [ $st -ne 0 ] || [ "${checks:-0}" -lt "$least" ]; then
		echo "$out" | tail -30
		echo "FAIL: $name (exit $st, ${checks:-0} checks, at least $least wanted)"
		fail=1
	else
		echo "PASS: $name: $(echo "$out" | tail -1)"
	fi
}

for cc in gcc clang; do
	command -v $cc >/dev/null 2>&1 || continue
	SAN="-fsanitize=address,undefined -fno-sanitize-recover=undefined"
	echo 'int main(void){return 0;}' >"$T/p.c"
	$cc $SAN -o "$T/p" "$T/p.c" 2>/dev/null || SAN=
	FL="-g -O -fno-strict-aliasing -fcommon -w $SAN $INC"
	$cc $FL -o "$T/pqkem" $KEM && $cc $FL -o "$T/pqdsa" $DSA && $cc $FL -o "$T/pqslh" $SLH || {
		echo "FAIL: $cc did not build the harnesses"
		fail=1
		continue
	}
	run "ML-KEM ($cc${SAN:+, ASan and UBSan})" 5000 "$T/pqkem" $K
	run "ML-DSA ($cc${SAN:+, ASan and UBSan})" 5000 "$T/pqdsa" $D
	# the real sets' signatures are seconds each: once, without the sanitizers
	run "SLH-DSA, small sets ($cc${SAN:+, ASan and UBSan})" 1000 "$T/pqslh" -s $H
done
cc -O2 -fno-strict-aliasing -fcommon -w $INC -o "$T/pqslh2" $SLH &&
	run "SLH-DSA-SHAKE-192s and -256s, keys and signatures" 20 "$T/pqslh2" $(ls "$N"/vectors/Fips205/sample/*.vec "$N"/vectors/Fips205/circl.txt)

[ $fail -eq 0 ] && echo "PASS: cn_pq_test"
exit $fail
