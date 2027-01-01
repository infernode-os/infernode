#!/bin/sh
#
# release_scrub_test.sh -- tools/release-scrub.sh, which keeps private
# keys out of the release packages:
#
#	a stage made of the tree's shipped directories loses
#	usr/inferno/keyring/default (a test key, the same on every install
#	that shipped it) and keeps the empty keyring/, and nothing else in
#	those directories is taken for a key;
#	a private key left anywhere else -- an Inferno key file, a PEM
#	one -- gets the stage refused, and named;
#	what it cannot look at it refuses: the stage given as a symbolic
#	link (nothing was looked at, and it passed with the key still in
#	keyring/), a directory or a file it cannot read, a stage whose name
#	begins with -, a name with a newline; a key in a file of a megabyte
#	or more, or under a name that ends in a blank, is found (each
#	passed as "holds no private key");
#	every job in release.yml that copies the tree's usr/ into a package
#	runs the scrub after it (the Windows job, in PowerShell, its own
#	copy of the same two steps).

ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT" || exit 1

fail=0
pass() { echo "PASS: $1"; }
failed() { echo "FAIL: $1"; fail=1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/scrub.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

# the directories every release job copies, as far as this checkout has them
mkdir -p "$tmp/stage"
for d in dis acme xenith lib fonts man doc icons module services locale usr mnt n appl; do
	[ -d "$d" ] && cp -a "$d" "$tmp/stage/"
done
[ -f "$tmp/stage/usr/inferno/keyring/default" ] || { echo "release_scrub_test: SKIP (the tree has no usr/inferno/keyring/default to remove)"; exit 77; }

if sh tools/release-scrub.sh "$tmp/stage" > "$tmp/out" 2>&1; then
	pass "a stage of the tree's shipped directories passes, once scrubbed"
else
	failed "the tree's own directories were refused: $(grep 'private key is in' "$tmp/out" | head -3 | tr '\n' ' ')"
fi
[ -e "$tmp/stage/usr/inferno/keyring/default" ] && failed "usr/inferno/keyring/default is still in the stage" \
	|| pass "usr/inferno/keyring/default (the tree's test key) is removed"
[ -d "$tmp/stage/usr/inferno/keyring" ] && pass "the empty keyring/ stays, where a user's own key goes" \
	|| failed "keyring/ itself was removed"

# every signature algorithm libkeyring registers is one the scrub knows a
# key file of (it knew four, and the tree's own key became ML-DSA-87)
missing=
for a in $(sed -n 's/.*vec->name = "\([a-z0-9]*\)";.*/\1/p' libkeyring/*.c | sort -u); do
	grep -q "[|( ]$a[|)]" tools/release-scrub.sh || missing="$missing $a"
done
[ -z "$missing" ] && pass "the scrub knows a key file of every algorithm libkeyring registers" \
	|| failed "the scrub does not know key files of:$missing"

# a key that did not come in through usr/*/keyring/: refused, by name
mkdir -p "$tmp/stray/lib"
cp usr/inferno/keyring/default "$tmp/stray/lib/old-key"
if sh tools/release-scrub.sh "$tmp/stray" > "$tmp/out" 2>&1; then
	failed "an Inferno key file in lib/ was shipped"
elif grep -q 'private key is in the package: .*lib/old-key' "$tmp/out"; then
	pass "an Inferno key file anywhere else gets the package refused, by name"
else
	failed "the refusal does not name the key: $(tail -2 "$tmp/out" | tr '\n' ' ')"
fi
rm -rf "$tmp/stray"; mkdir -p "$tmp/stray/services"
printf -- '-----BEGIN EC PRIVATE KEY-----\nMHcCAQEE\n-----END EC PRIVATE KEY-----\n' > "$tmp/stray/services/tls.pem"
if sh tools/release-scrub.sh "$tmp/stray" > "$tmp/out" 2>&1; then
	failed "a PEM private key was shipped"
else
	pass "a PEM private key gets the package refused"
fi

# --- what it cannot look at, it refuses ---
KEY=usr/inferno/keyring/default
fresh() { chmod -R u+rwx "$tmp/st" 2>/dev/null; rm -rf "$tmp/st" "$tmp/link"; mkdir -p "$tmp/st/usr/inferno/keyring" "$tmp/st/lib"; }
scrub() { sh "$ROOT/tools/release-scrub.sh" "$@" > "$tmp/out" 2>&1; }
# as a user who is not root, if this one is: root reads everything
asother() {
	if [ "$(id -u)" != 0 ]; then
		scrub "$@"
	else
		setpriv --reuid 65534 --regid 65534 --clear-groups sh "$ROOT/tools/release-scrub.sh" "$@" > "$tmp/out" 2>&1
	fi
}
canother=1
if [ "$(id -u)" = 0 ]; then
	# the other user has to reach the script and the stage
	if ! command -v setpriv >/dev/null 2>&1 ||
	   ! setpriv --reuid 65534 --regid 65534 --clear-groups sh -c "test -r '$ROOT/tools/release-scrub.sh' && test -x '$tmp'" 2>/dev/null; then
		chmod a+rx "$tmp" 2>/dev/null
		command -v setpriv >/dev/null 2>&1 &&
		setpriv --reuid 65534 --regid 65534 --clear-groups sh -c "test -r '$ROOT/tools/release-scrub.sh' && test -x '$tmp'" 2>/dev/null || canother=0
	fi
fi

# the stage as a symbolic link: scrubbed and searched as the directory
fresh; cp $KEY "$tmp/st/usr/inferno/keyring/default"; ln -s st "$tmp/link"
if scrub "$tmp/link" && [ ! -e "$tmp/st/usr/inferno/keyring/default" ]; then
	pass "a stage given as a symbolic link is scrubbed"
else
	failed "a stage given as a symbolic link: status $?, keyring/ holds $(ls "$tmp/st/usr/inferno/keyring" | tr '\n' ' ')"
fi
fresh; cp $KEY "$tmp/st/lib/old-key"; ln -s st "$tmp/link"
if scrub "$tmp/link"; then
	failed "a key in a stage given as a symbolic link was passed: $(tail -1 "$tmp/out")"
else
	pass "a key in a stage given as a symbolic link is refused"
fi

# a stage whose name begins with -
( cd "$tmp" && rm -rf ./-x && mkdir -p ./-x/lib && cp "$ROOT/$KEY" ./-x/lib/k &&
  sh "$ROOT/tools/release-scrub.sh" -x > "$tmp/out" 2>&1 )
st=$?
if [ $st = 1 ] && grep -q 'private key is in the package: .*lib/k' "$tmp/out"; then
	pass "a stage whose name begins with - is searched, and its key refused"
else
	failed "a stage named -x: status $st: $(tail -1 "$tmp/out")"
fi
rm -rf "$tmp/-x"

# a directory, and a file, that cannot be read
if [ $canother = 1 ]; then
	fresh; mkdir "$tmp/st/lib/private"; cp $KEY "$tmp/st/lib/private/k"
	chmod -R a+rX "$tmp/st"; chmod 700 "$tmp/st/lib/private"
	[ "$(id -u)" = 0 ] || chmod 000 "$tmp/st/lib/private"
	if asother "$tmp/st"; then
		failed "a directory that could not be read was passed: $(tail -1 "$tmp/out")"
	elif grep -q 'cannot read all of' "$tmp/out"; then
		pass "a directory that cannot be read gets the package refused"
	else
		failed "refused, but not for the directory: $(tail -2 "$tmp/out" | tr '\n' ' ')"
	fi
	chmod 700 "$tmp/st/lib/private"
	fresh; cp $KEY "$tmp/st/lib/k"; chmod -R a+rX "$tmp/st"; chmod 600 "$tmp/st/lib/k"
	[ "$(id -u)" = 0 ] || chmod 000 "$tmp/st/lib/k"
	if asother "$tmp/st"; then
		failed "a file that could not be read was passed: $(tail -1 "$tmp/out")"
	elif grep -q 'cannot be read.*lib/k' "$tmp/out"; then
		pass "a file that cannot be read gets the package refused, by name"
	else
		failed "the refusal does not name the file: $(tail -2 "$tmp/out" | tr '\n' ' ')"
	fi
	chmod 600 "$tmp/st/lib/k"
else
	echo "SKIP: no way to run as a user who cannot read a file (root, and no setpriv)"
fi

# files of a megabyte and more
fresh; cp $KEY "$tmp/st/lib/k"; dd if=/dev/zero bs=1024 count=1024 2>/dev/null >> "$tmp/st/lib/k"
if scrub "$tmp/st"; then
	failed "the test key with a megabyte after it was passed"
else
	pass "an Inferno key file of more than a megabyte is refused"
fi
fresh; dd if=/dev/zero bs=1024 count=2048 2>/dev/null > "$tmp/st/lib/big"
printf -- '\n-----BEGIN RSA PRIVATE KEY-----\nMIIE\n' >> "$tmp/st/lib/big"
if scrub "$tmp/st"; then
	failed "a PEM private key at the end of a 2 MB file was passed"
else
	pass "a PEM private key at the end of a 2 MB file is refused"
fi
fresh; dd if=/dev/zero bs=1024 count=2048 2>/dev/null > "$tmp/st/lib/big"
if scrub "$tmp/st"; then
	pass "a 2 MB file with no key in it passes"
else
	failed "a 2 MB file of zeros was refused: $(tail -2 "$tmp/out" | tr '\n' ' ')"
fi

# names a list of names gets wrong
fresh; cp $KEY "$tmp/st/lib/key "
if scrub "$tmp/st"; then
	failed "a key under a name that ends in a blank was passed"
else
	pass "a key under a name that ends in a blank is refused"
fi
fresh; cp $KEY "$tmp/st/lib/$(printf 'a\nb')"
if scrub "$tmp/st"; then
	failed "a key under a name with a newline was passed"
else
	pass "a name with a newline gets the package refused"
fi
fresh; cp $KEY "$tmp/st/lib/ a  b "; rm "$tmp/st/lib/ a  b "; echo text > "$tmp/st/lib/ a  b "
if scrub "$tmp/st"; then
	pass "a harmless file with blanks round its name passes"
else
	failed "a harmless file with blanks round its name was refused: $(tail -2 "$tmp/out" | tr '\n' ' ')"
fi

# a link in keyring/ goes as a file does
fresh; cp $KEY "$tmp/outside-key"; ln -s "$tmp/outside-key" "$tmp/st/usr/inferno/keyring/default"
if scrub "$tmp/st" && [ ! -L "$tmp/st/usr/inferno/keyring/default" ] && [ -f "$tmp/outside-key" ]; then
	pass "a symbolic link in keyring/ is removed, what it leads to left"
else
	failed "a symbolic link in keyring/ was left, or followed"
fi
rm -rf "$tmp/st" "$tmp/link" "$tmp/outside-key"

# every package job: one scrub after each copy of usr/
W=.github/workflows/release.yml
copies=$(grep -c 'for d in dis acme xenith lib fonts man doc icons module services locale usr mnt n appl; do' "$W")
scrubs=$(grep -c 'sh tools/release-scrub.sh "' "$W")
if [ "$copies" -gt 0 ] && [ "$copies" = "$scrubs" ]; then
	pass "each of release.yml's $copies shell package jobs scrubs what it copied"
else
	failed "release.yml copies the tree into a package $copies times and scrubs $scrubs"
fi
if grep -q '"usr", "mnt"' "$W" && grep -q 'release-scrub: refusing \$Stage' "$W"; then
	pass "the Windows package is scrubbed and checked too"
else
	failed "the Windows package copies usr and is not scrubbed"
fi

# the PowerShell copy is the shell one's: the same algorithm names, in
# its one pattern (it knew four names: an ML-DSA or SLH-DSA key left
# outside a keyring\ was refused on every platform but Windows)
shalgs=$(sed -n 's/.*case \$alg in \([a-z0-9|]*\)) true.*/\1/p' tools/release-scrub.sh | tr '|' '\n' | sort -u)
psalgs=$(sed -n "s/.*\$head\[1\] -match '^(\([a-z0-9|]*\))\$'.*/\1/p" "$W" | tr '|' '\n' | sort -u)
if [ -z "$shalgs" ] || [ -z "$psalgs" ]; then
	failed "the algorithm names of release-scrub.sh or of release.yml's PowerShell copy were not found"
elif [ "$shalgs" = "$psalgs" ]; then
	pass "the PowerShell copy knows the key files release-scrub.sh knows ($(echo "$shalgs" | wc -l | tr -d ' '))"
else
	failed "the PowerShell copy and release-scrub.sh differ in:$(echo "$shalgs
$psalgs" | sort | uniq -u | tr '\n' ' ')"
fi
# neither leaves a file out for its size, or passes over one it cannot read
if grep -q -e '-size' tools/release-scrub.sh; then
	failed "release-scrub.sh leaves files out by their size"
elif sed -n '/release-scrub.sh, in PowerShell/,/release-scrub: refusing \$Stage/p' "$W" | grep -q -e '\.Length -le' -e 'SilentlyContinue'; then
	failed "the PowerShell copy leaves files out by their size, or passes over what it cannot read"
else
	pass "neither leaves a file out for its size, or passes over one it cannot read"
fi

[ $fail = 0 ] || exit 1
exit 0
