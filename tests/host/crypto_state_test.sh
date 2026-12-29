#!/bin/bash
#
# The machine's cryptographic state is the core, /dis/lib/crypt as built
# (/lib/sh/core is its record), and nothing decides it but the name
# space:
#
#   1. dis/lib/crypt/{group,sig,suite,proto} as built holds exactly the
#      pieces /lib/sh/core names, CNSA 2.0's and no others; every other
#      piece's .dis is under dis/legacy/crypt; and each piece's source
#      is in the directory that says which (appl/lib/crypt/<kind> the
#      core, appl/lib/crypt/legacy/<kind> the rest)
#   2. the exceptions the record lists are exactly the modules under
#      appl and os that call legacy(2); nothing else in appl, os or lib
#      binds, mounts or unmounts on /dis/lib/crypt or names /dis/legacy
#      (but legacy.b, nsconstruct's grant to a tool given the network,
#      and the record with the check that reads it)
#   3. nothing reads a CNSA switch (cnsamode, CNSAMODE, cnsatls,
#      CNSATLS): there is none
#   4. every direct call of a Keyring primitive that is not CNSA's,
#      outside TLS's pieces, is listed with its reason in
#      tests/host/crypto_state/primitives, and every line there is a
#      call the code makes
#   5. every program that dials TLS is an exception, is reached through
#      one, or speaks the core on purpose
#   6. a booted login shell, with webfs and mail9p started as the
#      session starts them: the shell lists exactly the core in the
#      four directories; every process either has nothing bound on
#      /dis/lib/crypt (the core) or is an exception the record lists
#      with exactly the legacy tree's four directories bound after the
#      core's; security-check (CRYPTO-CNSA and CRYPTO-PROCS, what an
#      operator runs) passes on the machine, then names each of three
#      processes that changed their own name spaces: the legacy pieces
#      bound by a program not listed, a directory bound before group,
#      a bind over suite; then each of three that reached the
#      directories another way: /dis/lib/crypt bound under another name
#      with the legacy groups after it there (its /dis/lib/crypt/group
#      lists them, and nothing is bound on that name), something bound
#      before /dis/lib, something before /dis.  A process with a bind
#      of its own on / is counted apart ("not read"), not as the core;
#      one with an editor's commands before /dis is in the core; with
#      no awk (nothing classified) and with no process to read the
#      check fails.  Each of these passed, "N processes in the core",
#      before
#   7. (not probed) whether a piece can be written.  On a hosted machine
#      /dis is the host's directory and a session's program can write
#      it, as it can the rest of /dis: docs/compliance/CNSA-2.0.md 3.11
#      says so.  The cover that made the core's directories read-only
#      is gone with the cover; a confined program's view is read-only
#      and tests/legacy_test.b holds that.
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
KINDS="group sig suite proto"
pieces(){ # <tree> <suffix>: kind/name of every file of that suffix in its four directories
	for k in $KINDS; do
		for f in "$1/$k"/*."$2"; do
			[ -f "$f" ] && echo "$k/$(basename "$f" ."$2")"
		done
	done | sort
}
if [ ! -d dis/lib/crypt/group ] || [ ! -d dis/legacy/crypt/group ]; then
	fail "dis/lib/crypt and dis/legacy/crypt are not built"
else
	built=$(pieces dis/lib/crypt dis)
	if [ "$built" = "$got" ]; then
		pass "dis/lib/crypt as built holds exactly the core's pieces ($(echo "$built" | wc -l | tr -d ' '))"
	else
		fail "dis/lib/crypt as built is not the core"; diff <(echo "$got") <(echo "$built") | sed 's/^/    /'
	fi
	[ -d dis/lib/crypt/proto ] || fail "dis/lib/crypt/proto is not there for the legacy protocols to be bound on"
	legbuilt=$(pieces dis/legacy/crypt dis)
	coresrc=$(pieces appl/lib/crypt b)
	legsrc=$(pieces appl/lib/crypt/legacy b)
	if [ "$coresrc" = "$got" ]; then
		pass "the sources in appl/lib/crypt/{group,sig,suite} are the core's pieces and no others"
	else
		fail "a source in appl/lib/crypt/<kind> is not a core piece, or a core piece has none there"
		diff <(echo "$got") <(echo "$coresrc") | sed 's/^/    /'
	fi
	if [ -n "$legsrc" ] && [ "$legsrc" = "$legbuilt" ]; then
		pass "every other piece is built to dis/legacy/crypt from a source in appl/lib/crypt/legacy ($(echo "$legbuilt" | wc -l | tr -d ' '))"
	else
		fail "dis/legacy/crypt and the sources in appl/lib/crypt/legacy differ"
		diff <(echo "$legsrc") <(echo "$legbuilt") | sed 's/^/    /'
	fi
	both=$(comm -12 <(echo "$got") <(echo "$legbuilt"))
	[ -z "$both" ] || { fail "pieces in the core and in the legacy tree"; echo "$both" | sed 's/^/    /'; }
fi

# 2. the exceptions are the callers of legacy(2), and only legacy.b
#    binds the legacy pieces
callers=$(grep -rl --include=*.b 'load Legacy' appl os | while read -r f; do
	sed -n 's/^implement \([A-Za-z0-9_]*\);.*/\1/p' "$f" | head -1 | tr 'A-Z' 'a-z'
done | sort -u)
listed=$(listof exceptions)
if [ "$callers" = "$listed" ]; then
	pass "the exceptions listed are the modules that call legacy(2): $(echo $listed)"
else
	fail "the exceptions listed and the callers of legacy(2) differ"
	diff <(echo "$listed") <(echo "$callers") | sed 's/^/    /'
fi
# a bind, mount or unmount whose line names the core's directories or
# legacy(2)'s constants, in Limbo; the same commands on /dis/lib/crypt
# in lib's scripts; and any naming of the legacy tree
others=$(grep -rn --include=*.b -E '(bind|mount|unmount)\(.*(lib/crypt|legacy/crypt|Legacy->|TLSgroup->DIR|TLSsig->DIR|TLSsuite->DIR)' appl os |
	grep -v '^appl/lib/legacy\.b:')
others="$others$(grep -rn -E '(bind|mount|unmount) .*dis/lib/crypt' lib 2>/dev/null | grep -v -e '^lib/sh/core:' -e '^lib/sh/cryptoclass:' -e '^lib/sh/security-check:')"
if [ -z "$others" ]; then
	pass "nothing but legacy(2) binds, mounts or unmounts on /dis/lib/crypt"
else
	fail "something else binds, mounts or unmounts on /dis/lib/crypt"; echo "$others" | sed 's/^/    /'
fi
named=$( { grep -rn --include=*.b -E 'dis/legacy|Legacy->TREE' appl os; grep -rn 'dis/legacy' lib 2>/dev/null; } |
	grep -v -e '^appl/lib/legacy\.b:' -e '^appl/veltro/nsconstruct\.b:' \
		-e '^lib/sh/core:' -e '^lib/sh/cryptoclass:' -e '^lib/sh/security-check:')
if [ -z "$named" ]; then
	pass "nothing names /dis/legacy but legacy(2), nsconstruct's grant, the record and its check"
else
	fail "something else names /dis/legacy"; echo "$named" | sed 's/^/    /'
fi
# nsconstruct gives it with the network, by the predicate that gives /net
# (the one place "legacy" is put among /dis's entries, under that predicate;
# a path grant of it is left out)
if grep -q 'legacypieces := needsnet(caps.tools)' appl/veltro/nsconstruct.b &&
   [ "$(grep -c '"legacy" :: ' appl/veltro/nsconstruct.b)" = 1 ] &&
   grep -B1 '"legacy" :: disallow' appl/veltro/nsconstruct.b | grep -q 'if(legacypieces)' &&
   grep -q 'asciilower(first) != "legacy"' appl/veltro/nsconstruct.b; then
	pass "nsconstruct gives /dis/legacy to a tool given the network (needsnet), and nowhere else"
else
	fail "nsconstruct's grant of /dis/legacy is not needsnet's alone"; grep -n '"legacy"\|legacypieces' appl/veltro/nsconstruct.b | sed 's/^/    /'
fi

# 5. every program that dials TLS, itself or through a library, is an
#    exception or is reached through one, or is one of the programs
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
	appl module libinterp emu os lib 2>/dev/null)
sw="$sw$(grep -rln -E 'cnsamode|CNSAMODE|cnsatls|CNSATLS' lib/sh 2>/dev/null | sed 's/$/: (a script)/')"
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

# 6. a booted login shell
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
sleep 1
ls /dis/lib/crypt/group /dis/lib/crypt/sig /dis/lib/crypt/suite /dis/lib/crypt/proto | sed 's/^/LS /'
for d in /prog/* {
	if {ftest -f $d/ns} {
		echo PROC `{cat $d/status}
		grep 'crypt' $d/ns | sed 's/^/NS /'
		echo END
	}
}
# what an operator runs: clean, then with three processes that changed
# their own name spaces (the legacy pieces bound by a program not
# listed, a directory bound before group, a bind over suite)
sh /lib/sh/security-check server | grep CRYPTO | sed 's/^/SC0 /'
mkdir -p /tmp/extra /tmp/extra/a /tmp/extra/l /tmp/extra/d /tmp/extra/r /tmp/extra/none
# a process with something of its own on the root is not said to be in
# the core: its /dis is not the one this shell reads
sh -c 'bind -b /tmp/extra/r /; sleep 60' &
# an editor's own commands before /dis, as Xenith and Acme bind them at
# start: in the core still
sh -c 'bind -b /xenith/dis /dis; sleep 60' &
sleep 1
sh /lib/sh/security-check server | grep CRYPTO-PROCS | sed 's/^/SC3 /'
# the check when it cannot look: no awk, and no processes to read
sh -c 'load std; pctl forkns; bind /dev/null /dis/awk.dis; sh /lib/sh/security-check server' | grep CRYPTO-PROCS | sed 1q | sed 's/^/SC4 /'
sh -c 'load std; pctl forkns; bind /tmp/extra/none /prog; sh /lib/sh/security-check server' | grep CRYPTO-PROCS | sed 's/^/SC5 /'
cp /dis/lib/crypt/group/secp384r1mlkem1024.dis /tmp/extra/x.dis
sh -c 'load std; for d in group sig suite proto {bind -a /dis/legacy/crypt/$d /dis/lib/crypt/$d}; sleep 60' &
sh -c 'bind -b /tmp/extra /dis/lib/crypt/group; sleep 60' &
sh -c 'bind /tmp/extra /dis/lib/crypt/suite; sleep 60' &
sleep 2
sh /lib/sh/security-check server | grep CRYPTO-PROCS | sed 's/^/SC1 /'
# the legacy pieces reached without a bind on /dis/lib/crypt's own name:
# the tree bound under another name with the legacy groups after it
# there (the mount is on the directory, so /dis/lib/crypt/group lists
# them), and something bound before /dis/lib and before /dis
sh -c 'bind /dis/lib/crypt /tmp/extra/a; bind -a /dis/legacy/crypt/group /tmp/extra/a/group; ls /dis/lib/crypt/group | sed ''s/^/ALIAS /''; sleep 60' &
sh -c 'bind -b /tmp/extra/l /dis/lib; sleep 60' &
sh -c 'bind -b /tmp/extra/d /dis; sleep 60' &
sleep 2
sh /lib/sh/security-check server | grep CRYPTO-PROCS | sed 's/^/SC2 /'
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
ls = set()
for l in open(out, errors='replace'):
	l = l.rstrip('\n')
	if l.startswith('PROC '):
		cur = [l[5:], []]
	elif l.startswith('NS ') and cur is not None:
		cur[1].append(l[3:])
	elif l == 'END' and cur is not None:
		procs.append(cur)
		cur = None
	elif l.startswith('LS /dis/lib/crypt/') and l.endswith('.dis'):
		ls.add(l[len('LS /dis/lib/crypt/'):-4])
bad = 0
if ls == core:
	print('PASS: the login shell lists exactly the core in /dis/lib/crypt (%d pieces)' % len(ls))
else:
	print('FAIL: the login shell lists other than the core in /dis/lib/crypt: %s' % sorted(ls ^ core))
	bad += 1
D = '/dis/lib/crypt/'
kinds = ['group', 'sig', 'suite', 'proto']
legacy = sorted('bind -a /dis/legacy/crypt/%s %s%s' % (k, D, k) for k in kinds)
own = ['bind %s%s %s%s' % (D, k, D, k) for k in kinds]
ncore = nexc = 0
for status, ns in procs:
	mod = status.split()[-1].split('[')[0].lower()
	# on or beneath /dis/lib/crypt, less a directory's own line (the one
	# the kernel prints for the directory a union was made on)
	on = [' '.join(x.split()) for x in ns if '/dis/lib/crypt' in x or '/dis/legacy' in x]
	on = sorted(x for x in on if x not in own)
	if not on:
		ncore += 1
	elif on == legacy:
		nexc += 1
		if mod not in exc:
			print('FAIL: %s has the legacy pieces and is not an exception' % status)
			bad += 1
	else:
		print('FAIL: %s has on /dis/lib/crypt: %s' % (status, on))
		bad += 1
if ncore == 0:
	print('FAIL: no process is in the core')
	bad += 1
if nexc == 0:
	print('FAIL: no process is an exception: webfs was started, and has the legacy pieces')
	bad += 1
sc0 = [l[4:].strip() for l in open(out, errors='replace') if l.startswith('SC0 ')]
sc1 = [l[4:].strip() for l in open(out, errors='replace') if l.startswith('SC1 ')]
if len(sc0) == 2 and sc0[0].startswith('PASS CRYPTO-CNSA') and sc0[1].startswith('PASS CRYPTO-PROCS'):
	print('PASS: security-check on the booted machine: ' + sc0[0][len('PASS CRYPTO-CNSA '):] + '; ' + sc0[1][len('PASS CRYPTO-PROCS '):])
else:
	print('FAIL: security-check on the booted machine: %s' % sc0)
	bad += 1
want = ['has the legacy pieces and is not an exception', 'bind -b /tmp/extra /dis/lib/crypt/group', 'bind /tmp/extra /dis/lib/crypt/suite']
if all(any(w in ' '.join(l.split()) and l.startswith('FAIL CRYPTO-PROCS') for l in sc1) for w in want) and len(sc1) == 3:
	print('PASS: security-check names each process that changed its own name space (3)')
else:
	print('FAIL: security-check with three processes that changed their name spaces: %s' % sc1)
	bad += 1
def sc(tag):
	return [' '.join(l[4:].split()) for l in open(out, errors='replace') if l.startswith(tag + ' ')]
import re
def roots(lines):
	m = re.search(r'; (\d+) with a name space of their own', ' '.join(lines))
	return int(m.group(1)) if m else 0
sc3 = sc('SC3')
if len(sc3) == 1 and sc3[0].startswith('PASS CRYPTO-PROCS') and roots(sc3) == roots(sc0) + 1:
	print('PASS: a process with a bind of its own on / is counted apart, not in the core: ' + sc3[0][len('PASS CRYPTO-PROCS '):])
else:
	print('FAIL: a process with a bind of its own on / is said to be in the core: %s (before: %s)' % (sc3, sc0[1:]))
	bad += 1
sc4 = sc('SC4')
if len(sc4) == 1 and sc4[0].startswith('FAIL CRYPTO-PROCS') and 'could not be classified' in sc4[0]:
	print('PASS: security-check with no awk fails: ' + sc4[0][len('FAIL CRYPTO-PROCS '):])
else:
	print('FAIL: security-check with no awk, which classifies nothing: %s' % sc4)
	bad += 1
sc5 = sc('SC5')
if len(sc5) == 1 and sc5[0].startswith('FAIL CRYPTO-PROCS') and 'no process' in sc5[0]:
	print('PASS: security-check with no process to read fails: ' + sc5[0][len('FAIL CRYPTO-PROCS '):])
else:
	print('FAIL: security-check with no process to read: %s' % sc5)
	bad += 1
alias = [l for l in open(out, errors='replace') if l.startswith('ALIAS ')]
sc2 = [l for l in sc('SC2') if l.startswith('FAIL CRYPTO-PROCS')]
want2 = ['bind /dis/lib/crypt /tmp/extra/a', 'bind -b /tmp/extra/l /dis/lib', 'bind -b /tmp/extra/d /dis']
if len(alias) <= 1:
	print('FAIL: the alias did not put the legacy groups in /dis/lib/crypt/group (the case is not the one meant): %s' % alias)
	bad += 1
elif all(any(w in l for l in sc2) for w in want2):
	print('PASS: security-check names a process with the tree bound under another name (its /dis/lib/crypt/group lists %d groups), and ones with a bind before /dis/lib and /dis' % len(alias))
else:
	print('FAIL: security-check says "core" of a process with the legacy pieces through another name, or with a bind on a directory above: %s' % [w for w in want2 if not any(w in l for l in sc2)])
	bad += 1
if bad == 0:
	print('PASS: a booted shell: %d processes in the core with nothing bound, %d exceptions all listed with the legacy binds alone' % (ncore, nexc))
sys.exit(1 if bad else 0)
PY
		[ $? -eq 0 ] || fails=$((fails+1))
	fi
fi

# A login says so when /dis/lib/crypt holds a piece the core does not
# name, as a tree written over an older one does (every program would
# speak it with nothing said).  The legacy groups are bound after the
# core's before the login shell starts, so nothing of the tree changes.
if [ -x "$EMU" ]; then
	lo=$(mktemp)
	for c in clean stale; do
		pre=''
		[ $c = stale ] && pre='bind -a /dis/legacy/crypt/group /dis/lib/crypt/group; '
		env HOME="$(mktemp -d)" "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "${pre}sh -l -c 'echo LOGIN-DONE'" </dev/null >"$lo.$c" 2>&1 &
		ep=$!
		for i in $(seq 1 90); do grep -q '^LOGIN-DONE' "$lo.$c" 2>/dev/null && break; sleep 1; done
		kill $ep 2>/dev/null; wait $ep 2>/dev/null
	done
	if ! grep -q '^LOGIN-DONE' "$lo.clean" || ! grep -q '^LOGIN-DONE' "$lo.stale"; then
		fail "the login shells did not come up: $(tail -3 "$lo.clean" "$lo.stale" | tr '\n' ' ')"
	else
		if grep -q 'pieces that are not the core' "$lo.clean"; then fail "a login in the core says it holds other pieces: $(grep 'not the core' "$lo.clean")"; else pass "a login in the core says nothing of its pieces"; fi
		if grep 'pieces that are not the core' "$lo.stale" | grep -q 'group/x25519'; then pass "a login with other pieces in /dis/lib/crypt names them"; else fail "a login with the legacy groups in /dis/lib/crypt/group says nothing"; fi
	fi
	rm -f "$lo" "$lo.clean" "$lo.stale"
fi

echo "----"
if [ "$fails" -eq 0 ]; then echo "crypto state: ALL PASS"; exit 0; fi
echo "crypto state: $fails FAILED"; exit 1
