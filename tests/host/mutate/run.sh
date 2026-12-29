#!/bin/bash
#
# tests/host/mutate/run.sh SET [PART/PARTS]
#
# Mutation testing of libsec with crypto-notes' tools/mutate
# (pdfinn/crypto-notes, not in this tree): each small change of the
# source (an operator, a number, a condition, a statement or a wipe
# taken out) is built and run against the set's test, and one the test
# does not notice has survived.  A survivor is a test that is missing
# or a change that makes no difference; survivors-SET.txt lists those
# read and left, under a line that says why, and this fails on one that
# is not listed (and says which listed ones are survivors no more).
#
# mutants.toml here has the sets: the files changed, what a build and
# the test read, and their commands.  A set takes an hour or so
# (ecc: 869 mutants, two hours on four cores; mlkem 2431, an hour and three
# quarters; mldsa 2953, two and a quarter; slhdsa
# 1628, two and a half, most of it the survivors' real signatures; sha3
# 537, a quarter of an hour); JOBS is how many at a time.
# Not a test CI runs.
#
# MUTATE names crypto-notes' tools/mutate (default:
# ../crypto-notes/tools/mutate beside this tree).  Needs Python 3.11.
#
# Run from project root: ./tests/host/mutate/run.sh ecc
#

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
D="$ROOT/tests/host/mutate"
MUTATE="${MUTATE:-$ROOT/../crypto-notes/tools/mutate}"
set="$1"

[ -n "$set" ] || { echo "usage: run.sh SET [PART/PARTS]"; exit 2; }
[ -f "$MUTATE/mutate.py" ] || { echo "SKIP: no mutate at $MUTATE (set MUTATE to crypto-notes' tools/mutate)"; exit 77; }
[ -e "$ROOT/mutants.toml" ] && { echo "$ROOT/mutants.toml is in the way"; exit 2; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP" "$ROOT/mutants.toml"' EXIT INT TERM

# the post-quantum sets' cases come of crypto-notes' generators and its
# stored vectors (CN_STANDARDS, its standards note), as cn_pq_test.sh's do
N="${CN_STANDARDS:-$ROOT/../crypto-notes/notes/000014-standards}"
G="$D/gen"
case "$set" in
mlkem)
	[ -f "$N/tools/random/Fips203.py" ] || { echo "SKIP: no standards note at $N (set CN_STANDARDS)"; exit 77; }
	rm -rf "$G/kem"; mkdir -p "$G/kem"
	(cd "$N" && python3 -I tools/random/Fips203.py 1 300) >"$G/kem/g203.vec" || { echo "FAIL: the generator did not run"; exit 1; }
	cp "$N"/vectors/Fips203/sample/*.vec "$N"/vectors/Fips203/checks.vec "$G/kem/"
	gzip -dc "$ROOT/tests/host/acvp/vectors.txt.gz" | grep '^mlkem' >"$G/acvp-kem.txt"	# NIST's, as acvp_pq_test.sh runs them
	;;
mldsa)
	[ -f "$N/tools/random/Fips204.py" ] || { echo "SKIP: no standards note at $N (set CN_STANDARDS)"; exit 77; }
	rm -rf "$G/dsa"; mkdir -p "$G/dsa"
	(cd "$N" && python3 -I tools/random/Fips204.py 1 300) >"$G/dsa/g204.vec" || { echo "FAIL: the generator did not run"; exit 1; }
	cp "$N"/vectors/Fips204/sample/*.vec "$N"/second/vectors/Fips204Second/*.vec "$G/dsa/"
	gzip -dc "$ROOT/tests/host/acvp/vectors.txt.gz" | grep '^mldsa' >"$G/acvp-dsa.txt"
	;;
slhdsa)
	[ -f "$N/tools/random/Fips205.py" ] || { echo "SKIP: no standards note at $N (set CN_STANDARDS)"; exit 77; }
	rm -rf "$G/slh"; mkdir -p "$G/slh"
	(cd "$N" && python3 -I tools/random/Fips205.py 1 900) >"$G/slh/g205.vec" || { echo "FAIL: the generator did not run"; exit 1; }
	cp "$N"/vectors/Fips205/sample/*.vec "$N"/vectors/Fips205/circl.txt "$G/slh/"
	# NIST's: keys and verifications, then one signature of each set by each interface
	gzip -dc "$ROOT/tests/host/acvp/vectors.txt.gz" | grep '^slh-keygen\|^slh-sigver' >"$G/acvp-slh-kv.txt"
	gzip -dc "$ROOT/tests/host/acvp/vectors.txt.gz" | grep '^slh-siggen' |
		awk '{ k = $4 " " $5; if(!(k in seen)){ seen[k] = 1; print } }' >"$G/acvp-slh-sg.txt"
	;;
esac

# the tool reads mutants.toml where it is run, and the paths are the tree's
cp "$D/mutants.toml" "$ROOT/mutants.toml"
(cd "$ROOT" && python3 "$MUTATE/mutate.py" run "$set" $2) | tee "$TMP/out"
grep -q '^survived' "$TMP/out" || grep -q 'mutants' "$TMP/out" || { echo "FAIL: mutate did not run"; exit 1; }

sed -n 's/^survived, line [0-9]*: //p' "$TMP/out" | sort >"$TMP/now"
grep -v '^#' "$D/survivors-$set.txt" 2>/dev/null | grep . | sort >"$TMP/listed"
new=$(comm -23 "$TMP/now" "$TMP/listed")
gone=$(comm -13 "$TMP/now" "$TMP/listed")
[ -n "$gone" ] && [ -z "$2" ] && { echo "listed in survivors-$set.txt and survivors no more:"; echo "$gone" | sed 's/^/  /'; }
if [ -n "$new" ]; then
	echo "survived and not listed in survivors-$set.txt:"
	echo "$new" | sed 's/^/  /'
	echo "FAIL: $(echo "$new" | wc -l) survivors with no reason"
	exit 1
fi
echo "PASS: $(wc -l <"$TMP/now") survivors, each listed with its reason"
exit 0
