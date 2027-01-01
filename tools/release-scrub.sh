#!/bin/sh
#
# release-scrub.sh -- take every private key out of a release package's
# staging directory, and refuse the package if one is still in it.
#
# Usage:
#     tools/release-scrub.sh STAGE
#
# Every release job copies the tree's usr/ into its package, and the tree
# carries usr/inferno/keyring/default: a test key (owner "testnode"),
# which listen, styxlisten, mount, dial, cpu and rcmd take as the user's
# key when none is named. Shipped, it is the same private key on every
# install, and the repository is public. A package's keyring/ goes out
# empty; a user makes their own key (auth/createsignerkey, getauthinfo).
#
# Two steps, the second the one that matters:
#   1. every file under a usr/*/keyring/ directory is removed (the
#      directories stay, so the path a user's key belongs at exists);
#   2. the whole stage is searched for a private key in either form the
#      system uses -- an Inferno key file (a length line, then an
#      algorithm name, one of those libkeyring registers: ed25519,
#      elgamal, rsa, dsa, mldsa65, mldsa87, slhdsa192s, slhdsa256s) or a
#      PEM private key --
#      and the package is refused if one is found, wherever it is. So a key
#      that arrives some other way than usr/*/keyring/ is caught too.
#
# A failure to look is a refusal: a directory or a file that cannot be
# read, a name with a newline in it (a list of names cannot hold one), a
# find that fails. Each was passed over in silence, and the answer was
# "holds no private key". Files are looked at whatever their size (those
# of a megabyte or more were not).
#
# Exit status: 0 the stage holds no private key; 1 it does (each named),
# or some of it could not be looked at; 2 usage.

STAGE=$1
[ $# -eq 1 ] && [ -d "$STAGE" ] || { echo "usage: release-scrub.sh STAGE" >&2; exit 2; }
# a name that begins with - would be an option of find's
case $STAGE in -*) STAGE=./$STAGE ;; esac

tmp=$(mktemp -d "${TMPDIR:-/tmp}/release-scrub.XXXXXX") || { echo "release-scrub: no scratch directory; refusing $STAGE" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

refuse() {
	echo "release-scrub: $1" >&2
	echo "release-scrub: refusing $STAGE" >&2
	exit 1
}

# -H: a stage given as a symbolic link is the directory it leads to (find
# looked at the link, found no file, and the stage passed unscrubbed).
# The names are kept a line each, so a name with a newline is refused.
nl='
'
find -H "$STAGE" -name "*$nl*" -print > "$tmp/odd" || refuse "cannot read all of $STAGE"
[ -s "$tmp/odd" ] && refuse "a file name with a newline in it: $(head -2 "$tmp/odd" | tr '\n' ' ')"

find -H "$STAGE" -type d -name keyring -path '*/usr/*/keyring' -print > "$tmp/dirs" || refuse "cannot read all of $STAGE"
while IFS= read -r d; do
	# links too: a link is not the key, but it is not the user's either
	find "$d" -mindepth 1 ! -type d -print > "$tmp/keys" || refuse "cannot read all of $d"
	while IFS= read -r k; do
		rm -f -- "$k" || refuse "cannot remove $k"
		echo "release-scrub: removed $k"
	done < "$tmp/keys"
done < "$tmp/dirs"

# an Inferno key file: "NNNN" then the algorithm, as keyring.c writes it.
# A function, not inline: bash 3.2 (macOS's /bin/sh) misreads a case
# pattern's ")" inside $( ).
isinfernokey() {
	head -c 64 "$1" | head -2 | tr -d '\r' | {
		read -r n && read -r alg && case $n in ''|*[!0-9]*) false ;; esac &&
		case $alg in ed25519|elgamal|rsa|dsa|mldsa65|mldsa87|slhdsa192s|slhdsa256s) true ;; *) false ;; esac; }
}

find -H "$STAGE" -type f -print > "$tmp/files" || refuse "cannot read all of $STAGE"
: > "$tmp/found"
: > "$tmp/unread"
while IFS= read -r f; do
	if [ ! -r "$f" ]; then
		echo "$f" >> "$tmp/unread"
	elif isinfernokey "$f"; then
		echo "$f" >> "$tmp/found"
	else
		LC_ALL=C grep -q -E -e '-----BEGIN ([A-Z]+ )?PRIVATE KEY-----' -- "$f"
		case $? in
		0)	echo "$f" >> "$tmp/found" ;;
		1)	;;
		*)	echo "$f" >> "$tmp/unread" ;;
		esac
	fi
done < "$tmp/files"

if [ -s "$tmp/found" ] || [ -s "$tmp/unread" ]; then
	sed 's/^/release-scrub: a private key is in the package: /' "$tmp/found" >&2
	sed 's/^/release-scrub: cannot be read, so cannot be passed: /' "$tmp/unread" >&2
	echo "release-scrub: refusing $STAGE" >&2
	exit 1
fi
echo "release-scrub: $STAGE holds no private key"
exit 0
