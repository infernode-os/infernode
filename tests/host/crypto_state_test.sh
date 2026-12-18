#!/bin/bash
#
# The machine's cryptographic state is the core the login profile builds
# (/lib/sh/core), and nothing decides it but the name space:
#
#   1. /lib/sh/core names CNSA 2.0's pieces and no others, and each is
#      built
#   2. the exceptions it lists are exactly the modules that call
#      legacy(2), and nothing else takes the core view off
#      (/dis/lib/crypt unmounted by no other source)
#   3. nothing reads a CNSA switch (cnsamode, CNSAMODE, cnsatls,
#      CNSATLS): there is none
#   4. every direct call of a Keyring primitive that is not CNSA's,
#      outside TLS's pieces, is listed with its reason in
#      tests/host/crypto_state/primitives, and every line there is a
#      call the code makes
#   5. a booted login shell, with webfs and mail9p started as the
#      session starts them: each process that has the core has exactly
#      its pieces bound, and each that took the core view off is an
#      exception the profile lists (a process with no /mnt/crypt at all
#      was started before the profile ran the core); a process in the
#      core has nothing else bound or mounted on /dis/lib/crypt/*; and
#      nothing can be made in the core view, nor opened to write through
#      it (the memfs is one server for every process, and a piece's bind
#      reached the piece in /dis); a process in the core has every one of
#      its directories bound (one taken off passed as the core); and
#      security-check (CRYPTO-PROCS, what an operator runs) passes on the
#      machine, then names each of three processes that change the core
#      in their own name spaces
#
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT"
fails=0
pass(){ echo "PASS: $1"; }
fail(){ echo "FAIL: $1"; fails=$((fails+1)); }

CORE=lib/sh/core
[ -f "$CORE" ] || { echo "FAIL: no $CORE"; exit 1; }
listof(){ sed -n "s/^$1=(\(.*\))\$/\1/p" "$CORE" | tr ' ' '\n' | sed '/^$/d' | sort; }

# 1. the core's pieces: CNSA 2.0's (CNSA 1.0's for certificates, RFC 9151 5)
want="group/secp384r1mlkem1024
sig/ecdsa-p384-sha384
sig/ecdsa-p384-sha512
sig/rsa-pkcs1-sha384-3072
sig/rsa-pkcs1-sha512-3072
sig/rsa-pss-sha384-3072
suite/aes-256-gcm-sha384"
got=$(listof corepieces)
if [ "$got" = "$(echo "$want" | sort)" ]; then
	pass "the core names CNSA's pieces and no others"
else
	fail "the core's pieces"; diff <(echo "$want" | sort) <(echo "$got") | sed 's/^/    /'
fi
for p in $got; do
	[ -f "appl/lib/crypt/$p.b" ] || fail "core piece $p has no source"
done

# 2. the exceptions are the callers of legacy(2), and only legacy.b
#    takes the core view off
callers=$(grep -rl --include=*.b 'load Legacy' appl | while read -r f; do
	sed -n 's/^implement \([A-Za-z0-9_]*\);.*/\1/p' "$f" | head -1 | tr 'A-Z' 'a-z'
done | sort -u)
listed=$(listof exceptions)
if [ "$callers" = "$listed" ]; then
	pass "the exceptions listed are the modules that call legacy(2): $(echo $listed)"
else
	fail "the exceptions listed and the callers of legacy(2) differ"
	diff <(echo "$listed") <(echo "$callers") | sed 's/^/    /'
fi
others=$(grep -rn --include=*.b -E 'unmount\(.*(crypt|Legacy->)' appl | grep -v '^appl/lib/legacy\.b:')
if [ -z "$others" ]; then
	pass "nothing but legacy(2) takes the core view off"
else
	fail "something else unmounts the core view"; echo "$others" | sed 's/^/    /'
fi

# 2b. every program that dials TLS, itself or through a library, is an
#     exception or is reached through one, or is one of the programs
#     that speak the core on purpose (a server; a measurement)
tlsok=$(python3 - <<'PY'
import os, re
core_on_purpose = {"httpd": "a server: what it offers is the core",
                   "tlsperf": "a measurement of the TLS module itself"}
mods, loads, legacy = {}, {}, set()
for d, _, fs in os.walk('appl'):
	for f in fs:
		if not f.endswith('.b'):
			continue
		p = os.path.join(d, f)
		s = open(p, errors='replace').read()
		m = re.search(r'^implement\s+([A-Za-z0-9_]+)\s*;', s, re.M)
		if not m:
			continue
		name = m.group(1)
		mods[name] = p
		loads[name] = set(re.findall(r'\bload\s+([A-Za-z0-9_]+)\b', s)) | set(re.findall(r'\b([A-Za-z0-9_]+)->PATH\b', s))
		if re.search(r'\bload\s+Legacy\b|Legacy->PATH', s):
			legacy.add(name)
users = {n for n, l in loads.items() if 'TLS' in l and not mods[n].startswith('appl/lib/crypt/')}
bad = []
def covered(n, seen):
	if n in legacy or n.lower() in core_on_purpose:
		return True
	if n in seen:
		return True
	callers = [c for c, l in loads.items() if n in l and c != n]
	if not callers:
		return False
	return all(covered(c, seen | {n}) for c in callers)
def leaves(n, seen):
	if n in legacy or n.lower() in core_on_purpose or n in seen:
		return []
	callers = [c for c, l in loads.items() if n in l and c != n]
	if not callers:
		return [n]
	out = []
	for c in callers:
		out += leaves(c, seen | {n})
	return out
for n in sorted(users):
	if mods[n].startswith('tests/'):
		continue
	for leaf in sorted(set(leaves(n, set()))):
		bad.append('%s (%s) dials TLS through %s' % (leaf, mods[leaf], n))
print('\n'.join(sorted(set(bad))))
PY
)
if [ -z "$tlsok" ]; then
	pass "every program that dials TLS is an exception, is reached through one, or speaks the core on purpose"
else
	fail "programs dial TLS in the core with no exception (a public server refuses them)"; echo "$tlsok" | sed 's/^/    /'
fi

# 3. no switch
sw=$(grep -rn -E 'cnsamode|CNSAMODE|cnsatls|CNSATLS' \
	--include=*.b --include=*.m --include=*.c --include=*.h --include=*.sh --include=*.mm \
	appl module libinterp emu os lib 2>/dev/null | grep -v '^lib/sh/core:')
sw="$sw$(grep -rln -E 'cnsamode|CNSAMODE|cnsatls|CNSATLS' lib/sh 2>/dev/null | grep -v '^lib/sh/core$' | sed 's/$/: (a script)/')"
if [ -z "$sw" ]; then
	pass "nothing reads a CNSA switch"
else
	fail "a CNSA switch is still read, in $(echo "$sw" | cut -d: -f1 | sort -u | wc -l) files"
	echo "$sw" | cut -d: -f1 | sort -u | head -40 | sed 's/^/    /'
fi

# 4. the primitives the name space does not govern, each listed
fns='md5|sha1|hmac_sha1|hmac_md5|rc4setup|rc4|rc4skip|rc4back|ccpolyencrypt|ccpolydecrypt|x25519|x25519_base|p256_[a-z_]+|secp256k1_[a-z]+|ed25519_sign|ed25519_verify|mlkem768_[a-z]+|keccak256|aescbc|aessetup'
calls=$(python3 - "$fns" <<'PY'
import os, re, sys
fns = sys.argv[1]
out = set()
for d, _, fs in os.walk('appl'):
	for f in fs:
		if not f.endswith('.b'):
			continue
		p = os.path.join(d, f)
		if p.startswith('appl/lib/crypt/'):
			continue
		s = open(p, errors='replace').read()
		vs = set(re.findall(r'\b([a-zA-Z_]\w*)\s*:\s*Keyring\b', s)) | \
			set(re.findall(r'\b([a-zA-Z_]\w*)\s*:?=\s*load\s+Keyring\b', s))
		for v in vs:
			for m in re.findall(r'\b' + re.escape(v) + r'->(' + fns + r')\b', s):
				out.add(p + ' ' + m)
print('\n'.join(sorted(out)))
PY
)
allowed=$(grep -v '^#' tests/host/crypto_state/primitives | sed '/^$/d' | sort -u)
new=$(comm -23 <(echo "$calls") <(echo "$allowed"))
gone=$(comm -13 <(echo "$calls") <(echo "$allowed"))
if [ -z "$new" ] && [ -z "$gone" ]; then
	pass "every direct call of a primitive that is not CNSA's is listed with its reason ($(echo "$calls" | wc -l) calls, $(echo "$calls" | cut -d' ' -f1 | sort -u | wc -l) files)"
else
	[ -n "$new" ] && { fail "calls not listed in tests/host/crypto_state/primitives"; echo "$new" | sed 's/^/    /'; }
	[ -n "$gone" ] && { fail "lines in tests/host/crypto_state/primitives the code no longer has"; echo "$gone" | sed 's/^/    /'; }
fi

# 5. a booted login shell
EMU="${EMU:-$ROOT/emu/MacOSX/o.emu}"
[ -x "$EMU" ] || EMU="$ROOT/emu/Linux/o.emu"
if [ ! -x "$EMU" ]; then
	echo "SKIP: no emulator for the booted check"
else
	T=tmp/cryptostate.$$
	mkdir -p "$ROOT/$T/home"
	cleanup(){ [ -n "${KEEP:-}" ] || rm -rf "${ROOT:?}/${T:?}"; }
	trap cleanup EXIT
	cat > "$ROOT/$T/look.sh" <<'EOF'
webfs
mail9p -r /mnt/mailro >[2] /dev/null
# opened to write, nothing written: a failure here must not change /dis
for f in /mnt/crypt/group/probe.dis /dis/lib/crypt/group/probe.dis /mnt/crypt/suite/aes-256-gcm-sha384.dis /dis/lib/crypt/suite/aes-256-gcm-sha384.dis {
	if {sh -c 'echo -n >> $f' >[2] /dev/null} {echo WRITABLE $f}
}
sleep 1
for d in /prog/* {
	if {ftest -f $d/ns} {
		echo PROC `{cat $d/status}
		grep 'crypt' $d/ns | sed 's/^/NS /'
		echo END
	}
}
# what an operator runs: clean, then with three processes that changed
# their own name spaces (a part of the core taken off, a piece added,
# all of it taken off by a program not listed)
sh /lib/sh/security-check server | grep CRYPTO-PROCS | sed 's/^/SC0 /'
mkdir -p /tmp/extra
cp /dis/lib/crypt/group/secp384r1mlkem1024.dis /tmp/extra/x.dis
sh -c 'unmount /mnt/crypt/group /dis/lib/crypt/group; sleep 60' &
sh -c 'bind -b /tmp/extra /dis/lib/crypt/group; sleep 60' &
sh -c 'unmount /mnt/crypt/group /dis/lib/crypt/group; unmount /mnt/crypt/sig /dis/lib/crypt/sig; unmount /mnt/crypt/suite /dis/lib/crypt/suite; unmount /mnt/crypt/proto /dis/lib/crypt/proto; sleep 60' &
sleep 2
sh /lib/sh/security-check server | grep CRYPTO-PROCS | sed 's/^/SC1 /'
EOF
	out="$ROOT/$T/out"
	env HOME="$ROOT/$T/home" "$EMU" -c1 -r"$ROOT" /dis/sh.dis -l -c "run /$T/look.sh; echo '=== DONE'" </dev/null >"$out" 2>&1 &
	epid=$!
	for _ in $(seq 1 90); do grep -q "=== DONE" "$out" && break; sleep 1; done
	kill $epid 2>/dev/null; wait $epid 2>/dev/null
	if ! grep -q '=== DONE' "$out"; then
		fail "the booted shell did not answer"; tail -5 "$out" | sed 's/^/    /'
	else
		python3 - "$out" "$(listof corepieces | tr '\n' ' ')" "$(echo $listed)" <<'PY'
import sys
out, core, exc = sys.argv[1], set(sys.argv[2].split()), set(sys.argv[3].split())
procs = []
cur = None
for l in open(out, errors='replace'):
	l = l.rstrip('\n')
	if l.startswith('PROC '):
		cur = [l[5:], []]
	elif l.startswith('NS ') and cur is not None:
		cur[1].append(l[3:])
	elif l == 'END' and cur is not None:
		procs.append(cur)
		cur = None
bad = 0
for l in open(out, errors='replace'):
	if l.startswith('WRITABLE '):
		print('FAIL: the core view can be written: %s' % l.split()[1])
		bad += 1
ncore = nexc = npre = 0
for status, ns in procs:
	mod = status.split()[-1].split('[')[0].lower()
	mounted = any('/mnt/crypt' in x and x.startswith('mount') for x in ns)
	view = [x for x in ns if x.startswith('bind') and x.split()[-1].startswith('/dis/lib/crypt/')]
	pieces = set()
	for x in ns:
		w = x.split()
		if len(w) >= 3 and w[0] == 'bind' and w[-2].startswith('/dis/lib/crypt/') and w[-2].endswith('.dis'):
			pieces.add(w[-2][len('/dis/lib/crypt/'):-4])
	dirs = {x.split()[-1][len('/dis/lib/crypt/'):] for x in view if x.split()[0] == 'bind' and x.split()[-2] == '/mnt/crypt/' + x.split()[-1][len('/dis/lib/crypt/'):]}
	if view and dirs != {'group', 'sig', 'suite', 'proto'}:
		print('FAIL: %s has the core on only part of /dis/lib/crypt: %s' % (status, sorted(dirs)))
		bad += 1
	if view:
		ncore += 1
		extra = [x for x in view if not (len(x.split()) >= 3 and x.split()[-2] == '/mnt/crypt/' + x.split()[-1][len('/dis/lib/crypt/'):])]
		extra += [x for x in ns if x.startswith('mount') and x.split()[-1].startswith('/dis/lib/crypt')]
		if extra:
			print('FAIL: %s has more than the core on /dis/lib/crypt: %s' % (status, extra))
			bad += 1
		if pieces != core:
			print('FAIL: %s has the core with pieces %s' % (status, sorted(pieces ^ core)))
			bad += 1
	elif mounted:
		nexc += 1
		if mod not in exc:
			print('FAIL: %s took the core view off and is not an exception' % status)
			bad += 1
	else:
		npre += 1
if ncore == 0:
	print('FAIL: no process has the core')
	bad += 1
sc0 = [l[4:].strip() for l in open(out, errors='replace') if l.startswith('SC0 ')]
sc1 = [l[4:].strip() for l in open(out, errors='replace') if l.startswith('SC1 ')]
if len(sc0) == 1 and sc0[0].startswith('PASS CRYPTO-PROCS'):
	print('PASS: security-check on the booted machine: ' + sc0[0][len('PASS CRYPTO-PROCS '):])
else:
	print('FAIL: security-check on the booted machine: %s' % sc0)
	bad += 1
want = ['the core taken off part of /dis/lib/crypt (group)', 'more than the core on /dis/lib/crypt', 'took the core view off and is not an exception']
if all(any(w in l and l.startswith('FAIL CRYPTO-PROCS') for l in sc1) for w in want) and len(sc1) == 3:
	print('PASS: security-check names each process that changed the core in its own name space (3)')
else:
	print('FAIL: security-check with three processes that changed the core: %s' % sc1)
	bad += 1
if bad == 0:
	print('PASS: a booted shell: %d processes in the core with its pieces alone, %d exceptions all listed, %d started before it' % (ncore, nexc, npre))
sys.exit(1 if bad else 0)
PY
		[ $? -eq 0 ] || fails=$((fails+1))
	fi
fi

echo "----"
if [ "$fails" -eq 0 ]; then echo "crypto state: ALL PASS"; exit 0; fi
echo "crypto state: $fails FAILED"; exit 1
