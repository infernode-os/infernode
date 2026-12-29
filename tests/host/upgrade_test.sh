#!/bin/bash
#
# A user of the last release upgrades to this tree, and goes back.  The
# release is the real one, its published package (fetched once, by its
# SHA-256), and the user's home is made by it: at its login screen, with
# its factotum, commands and profile.  Nothing here writes an old format
# for itself, but for the account of a release older still.
#
#   1. 0.12.1: the password set, nine keys of every kind saved to
#      secstore, settings, prompts and lib/profile edited, a signer and
#      a certificate, an encrypted file, the audit log and snapshots on
#   2. this tree on that home: a wrong password refused and nothing
#      changed by it, the right one taken; every key there, secret and
#      all, by what the store holds when it is decrypted outside; a key
#      this factotum refuses kept in factotum.refused; no file of the
#      home lost or changed but as check.py's tree() says; the audit log
#      verified; the SHA-1 venti stores kept whole as *.sha1; the edited
#      lib/profile, which halts the emulator, kept and not run; a
#      snapshot finished; the certificate refused, saying what to make
#   3. this tree again: the same keys
#   4. 0.12.1 again, on what this tree wrote: unlocks, the same keys
#   5. an account of 0.10 (secstore version 3): refused, naming 0.12.1,
#      the store untouched; 0.12.1 opens and moves it; this tree then
#      has its key
#
# When a release is made, OLDVER and the sums become that release's, and
# 5 is what the release before it still made.
#
# NEWEMU and NEWROOT: a package's own emulator and tree in place of
# this one's (release.yml).  OLDPKG: a directory the package is unpacked
# in already.  UPGRADE_REQUIRED=1: no skip for want of the package.
# Needs the SDL emulator, Linux or macOS, Python's cryptography.  The
# ports of the login screen's services are fixed, so each boot has a
# network of its own where it can (unshare), and they run one at a time
# where not (macOS), each when nothing else holds the ports: an InferNode
# running beside it would answer in place of the one tested, with its
# user's own store.
#
. "$(dirname "$0")/common.sh"
set -u
OLDVER=0.12.1
PKGBIN=bin PKGROOT=resources	# in the package: the emulator's directory, the tree
case "$EMUHOST-$OBJTYPE" in
Linux-amd64)	OLDSUM=5ceca03de586fcc071bb1d028983f6ea61ae779afa27bbc3638fc5e5253766f8 ;;
Linux-arm64)	OLDSUM=3977c3d766d0391f8884239822929159e3211a855671d6b18fca218a8fe621e5 ;;
MacOSX-amd64)	OLDSUM=26372468412c35235acafa40f4d9a46952ffe5cce6c3f48603dbd48846da0eec ;;
MacOSX-arm64)	OLDSUM=f608067f360c8b0394f45d7cbb8f168486e1e12f9fda9309e3e4d2b64110fd00 ;;
*)	echo "SKIP: no $OLDVER package for $EMUHOST $OBJTYPE"; exit 77 ;;
esac
if [ "$EMUHOST" = MacOSX ]; then
	PKGBIN=InferNode.app/Contents/MacOS PKGROOT=InferNode.app/Contents/Resources
fi
# the host's own keys and settings are not the test's
unset ANTHROPIC_API_KEY BRAVE_API_KEY OPENAI_API_KEY SECSTORE_PASSWORD AUDITMODE CNSAMODE CNSATLS EMUHOME
NEWEMU=${NEWEMU:-$EMU}
NEWROOT=${NEWROOT:-$ROOT}
skip() { [ -z "${UPGRADE_REQUIRED:-}" ] || { echo "FAIL: $1"; exit 1; }; echo "SKIP: $1"; exit 77; }
[ -x "$NEWEMU" ] || skip "no emulator at $NEWEMU"
grep -aq SDL_Init "$NEWEMU" || skip "$NEWEMU is a headless build"
python3 -c 'import cryptography' 2>/dev/null || skip "no Python cryptography"

W="$ROOT/tmp/upgrade_test.$$"
mkdir -p "$W"
trap '[ -n "${KEEP:-}" ] || rm -rf "$W"' EXIT
fails=0
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fails=$((fails+1)); }
check() { if [ "$1" = 0 ]; then ok "$2"; else bad "$2"; fi; }

# the release's package
OLDPKG=${OLDPKG:-$ROOT/tmp/release-$OLDVER-$EMUHOST-$OBJTYPE}
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | sed 's/ .*//'; }
if [ ! -x "$OLDPKG/$PKGBIN/emu" ]; then
	t=infernode-$OLDVER-linux-$OBJTYPE-gui.tar.gz
	[ "$EMUHOST" = Linux ] || t=infernode-$OLDVER-macos-$OBJTYPE.dmg
	curl -sSfL --retry 3 -o "$W/$t" "https://github.com/infernode-os/infernode/releases/download/v$OLDVER/$t" ||
		skip "cannot fetch $t"
	[ "$(sha256 "$W/$t")" = "$OLDSUM" ] || { echo "FAIL: $t is not the release's"; exit 1; }
	mkdir -p "$W/pkg"
	if [ "$EMUHOST" = MacOSX ]; then
		# as a user has it: the app copied out of the disk image
		mkdir "$W/dmg"
		hdiutil attach -quiet -nobrowse -readonly -mountpoint "$W/dmg" "$W/$t" || { echo "FAIL: cannot open $t"; exit 1; }
		cp -a "$W/dmg/InferNode.app" "$W/pkg/"; rc=$?
		hdiutil detach -quiet "$W/dmg" || hdiutil detach -quiet -force "$W/dmg"
		[ $rc = 0 ] || { echo "FAIL: cannot copy InferNode.app from $t"; exit 1; }
	else
		tar xzf "$W/$t" -C "$W/pkg" --no-same-owner
	fi
	mkdir -p "$(dirname "$OLDPKG")"
	rm -rf "$OLDPKG"
	mv "$W/pkg" "$OLDPKG"
	rm "$W/$t"
fi

# a network of its own, loopback up
cat > "$W/loup.py" <<'PY'
import fcntl, os, socket, struct, sys
s = socket.socket()
fcntl.ioctl(s, 0x8914, struct.pack('16sh14x', b'lo', 0x41))	# SIOCSIFFLAGS: up, running
s.close()
os.execvp(sys.argv[1], sys.argv[1:])
PY
NET=
for n in "unshare -n" "unshare -rn"; do
	if $n python3 "$W/loup.py" true 2>/dev/null; then NET="$n python3 $W/loup.py"; break; fi
done
# portsfree SECONDS: nothing answers on the ports of the login screen's
# services (secstored, the snapshots' and the audit log's venti), waited for
portsfree() {
	python3 - "$1" <<'PY'
import socket, sys, time
end = time.time() + int(sys.argv[1])
while True:
    used = []
    for p in 5356, 17034, 17040:
        s = socket.socket()
        s.settimeout(1)
        if s.connect_ex(("127.0.0.1", p)) == 0:
            used.append(p)
        s.close()
    if not used:
        sys.exit(0)
    if time.time() >= end:
        sys.exit("in use: %s" % used)
    time.sleep(1)
PY
}
[ -n "$NET" ] || portsfree 0 || skip "the ports are in use, and no network of its own to be had"
UPUSER=$($NET id -un)
export UPUSER
together() { [ -n "$NET" ] || wait; }	# boots beside each other, or in turn

# emu old|new HOME LOG shell-commands: a login shell of either
emu() {
	# (never beside another InferNode: it would be its store that is typed at)
	[ -n "$NET" ] || portsfree 60 || { echo "FAIL: another program took the ports"; kill $$; exit 1; }
	if [ "$1" = old ]; then e="$OLDPKG/$PKGBIN/emu" r="$OLDPKG/$PKGROOT" l="$OLDPKG/$PKGBIN"
	else e="$NEWEMU" r="$NEWROOT" l="$(dirname "$NEWEMU")"; fi
	SDL_VIDEODRIVER=dummy HOME="$2" LD_LIBRARY_PATH="$l${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
		with_timeout 150 $NET "$e" -c1 -pheap=512m -pmain=512m -pimage=512m -g1024x768 -r"$r" \
		/dis/sh.dis -l -c "$4" </dev/null >"$W/$3.log" 2>&1
}
# boot old|new HOME PHASE LOG: the desktop, driven
boot() {
	emu "$1" "$2" "$4" "interface=Desktop; phase=$3; run /lib/lucifer/boot.sh & run '/n/local$ROOT/tests/upgrade/drive.sh'"
}
said() { grep -aq "^R $2" "$W/$1.log"; }
finished() {
	said "$1" done && return 0
	bad "the $1 boot did not finish"
	grep -av '^fs:' "$W/$1.log" | tail -15 | cut -c1-300 | sed 's/^/    /'
	return 1
}
chk() { python3 "$ROOT/tests/upgrade/check.py" "$@"; }
store=.infernode/usr/inferno/secstore/$UPUSER

# 5, beside the rest: an account of 0.10
old010() {
	mkdir -p "$W/h010"
	emu old "$W/h010" 010make "auth/secstore-setup -V secstore3 -k upgradeTest-1 -u $UPUSER; echo halt > /dev/sysctl"
	chk sgcm2 "$W/h010/$store/factotum" || return
	cp -a "$W/h010" "$W/h010.was"
	# (the login profile has started secstored, and a factotum: another)
	f="mkdir -p /tmp/f2; auth/factotum -s f2 -m /tmp/f2 -S tcp!127.0.0.1!5356 -P upgradeTest-1 -u $UPUSER; sleep 3; echo R keys \`{cat /tmp/f2/ctl}; echo R done; echo halt > /dev/sysctl"
	emu new "$W/h010" 010new "$f"
	cp -a "$W/h010" "$W/h010.refused"
	emu old "$W/h010" 010old "$f"
	emu new "$W/h010" 010moved "$f"
}
old010 & p010=$!
together

mkdir -p "$W/home"
boot old "$W/home" first first
finished first || exit 1
said first 'keys *9$' && ok "$OLDVER: a password set, nine keys saved" || bad "$OLDVER: $(grep -a '^R keys' "$W/first.log")"
boot old "$W/home" used used
finished used || exit 1
cp -a "$W/home" "$W/was"

boot new "$W/home" new new
if finished new; then
	said new 'wrongpassword refused'; check $? "a wrong password is refused"
	out=$(chk had "$W/was" "$W/home"); check $? "every key is kept, secret and all ($(echo "$out" | tr '\n' ' '))"
	out=$(chk keys "$W/home/$store/factotum.refused" 2>&1)
	[ "$out" = "proto=pass service=esckey user=win" ]; check $? "a key this factotum refuses is kept in factotum.refused ($out)"
	chk keys "$W/home/$store/factotum" | grep -q service=added; check $? "a key added is saved"
	cmp -s "$W/was/$store/PAK" "$W/home/$store/PAK"; check $? "the account's verifier is as it was"
	out=$(chk tree "$W/was" "$W/home" "$OLDPKG/$PKGROOT" "$NEWROOT"); check $? "no file of the home lost or changed: $out"
	said new 'crypt hello crypt'; check $? "a file crypt encrypted opens"
	said new 'theme glenda' && said new 'prompt my own prompt' && said new 'llm .*model=mymodel'; check $? "theme, prompt and model settings kept"
	said new 'auditverify .*ok: '; check $? "the audit log verifies: $(grep -a '^R auditverify' "$W/new.log")"
	said new 'snapshot ok'; check $? "a snapshot is finished"
	said new 'keyfile .*make it again'; check $? "a key file of $OLDVER refused, saying to make it again"
	grep -aq "^profile: your lib/profile ends by halting" "$W/new.log"; check $? "the edited lib/profile set aside, and said"
fi

cp -a "$W/home" "$W/again"
boot new "$W/again" back again &
together
boot old "$W/home" back back &
wait
finished again && { out=$(chk had "$W/was" "$W/again"); check $? "the next login has the same keys ($out)"; }
finished back && { out=$(chk had "$W/was" "$W/home"); check $? "$OLDVER opens what this version wrote ($out)"; }

wait $p010 2>/dev/null
grep -aq 'start InferNode 0.12.1 once' "$W/010new.log"; check $? "an account of 0.10 is refused, saying to use 0.12.1 once"
diff -r "$W/h010.was/$store" "$W/h010.refused/$store" >/dev/null; check $? "and its store is untouched"
said 010old 'keys .*service=from010'; check $? "$OLDVER opens it"
said 010moved 'keys .*service=from010'; check $? "and then this version does"

[ $fails = 0 ] && echo "upgrade_test: PASS" || { echo "upgrade_test: $fails FAILED"; exit 1; }
