#!/bin/sh
#
# piimage_test.sh -- tools/mkpiimage.sh, the Raspberry Pi card images a
# release ships, read back by a FAT32 reader of this test's own (not
# mkcard's, whose writer it checks):
#
#	each board's card (the 3B+'s, the 4's, the 5's) has its own
#	firmware, config.txt and tryboot files and none of the others',
#	and the files are the tree's;
#	the kernel is on it as infernode8.img, byte for byte;
#	dis/ is the built tree's; lib/, fonts/ and icons/ hold what git
#	tracks and nothing else (an untracked file in lib/ stays off);
#	tools/piromcheck.py, reading the card as the boot ROM and firmware
#	do, finds what they need: the boot files by their own short names
#	(BOOTCODE.BIN, not BOOTCO~1.BIN), the firmware's bytes, and
#	config.txt's load-bearing lines (the core clock pinned, a second
#	display, a kernel= that is on the card);
#	and piromcheck refuses a card with each fault a board has shown --
#	so the check that stands in for the board cannot quietly pass;
#	usr/inferno is the tree's home, less its test key; no file boot reads
#	as a setting (skiplogon, wifi, netconsole, rootpath, camera,
#	cpulisten, bt, btkeys, vms, usbquirks);
#	firmware/ holds the radio's firmware under the names the driver
#	asks for, its Bluetooth patch, and the licence they are
#	distributed under;
#	firmware that does not match its manifest is refused, and no image
#	is left behind;
#	a tracked file missing from the working tree refuses the card (the
#	copy was a pipeline whose reading side's status was lost: the card
#	was made without the file, and said to be a card);
#	a symbolic link in a tree that goes on the card refuses it (it was
#	followed, and a file from outside the tree went on the card);
#	fsck.fat, where there is one, finds nothing wrong.
#
# The firmware is stand-in bytes under manifests made here, and the
# kernel is random bytes: what is tested is the card, not the boot. The
# boot is tests/host/baremetal_test.sh's, and a board's.

ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT" || exit 1

command -v python3 >/dev/null 2>&1 || { echo "piimage_test: SKIP (no python3)"; exit 77; }
git rev-parse --git-dir >/dev/null 2>&1 || { echo "piimage_test: SKIP (not a git checkout)"; exit 77; }
[ -f dis/lucifer.dis ] && [ -f dis/wm/logon.dis ] || { echo "piimage_test: SKIP (dis not built)"; exit 77; }

fail=0
pass() { echo "PASS: $1"; }
failed() { echo "FAIL: $1"; fail=1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/piimage.XXXXXX")
untracked=lib/ndb/piimage-test-untracked
# a tracked file taken away for one build, and a link made for another
gone=fonts/misc/README
link=dis/piimage-test-link
restore() {
	[ -f "$tmp/gone" ] && mv "$tmp/gone" "$ROOT/$gone"
	rm -f "$ROOT/$link"
}
trap 'restore; rm -rf "$tmp"; rm -f "$ROOT/$untracked"' EXIT INT TERM

# stand-in firmware and a manifest for it, in tools/pi-firmware.sh's format
commit=0123456789abcdef0123456789abcdef01234567
mkdir -p "$tmp/fw"
{
	echo "commit $commit"
	for f in bootcode.bin start.elf fixup.dat start4.elf fixup4.dat bcm2711-rpi-4-b.dtb bcm2712-rpi-5-b.dtb bcm2712d0-rpi-5-b.dtb LICENCE.broadcom; do
		echo "stand-in $f" > "$tmp/fw/$f"
		sha=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$tmp/fw/$f")
		echo "file $f $sha $(wc -c < "$tmp/fw/$f" | tr -d ' ') test https://example.invalid/$commit/boot/$f"
	done
} > "$tmp/manifest"
# the radio's, in tools/pi-firmware-manifest.txt's shape: upstream names
# that are not the names on the card
{
	echo "commit $commit"
	for f in brcmfmac43455-sdio.bin:cyfmac43455-sdio-standard.bin brcmfmac43455-sdio.clm_blob:cyfmac43455-sdio.clm_blob \
		brcmfmac43455-sdio.txt:brcmfmac43455-sdio.txt; do
		echo "stand-in radio ${f#*:}" > "$tmp/fw/${f#*:}"
		sha=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$tmp/fw/${f#*:}")
		echo "file ${f%%:*} $sha $(wc -c < "$tmp/fw/${f#*:}" | tr -d ' ') test https://example.invalid/$commit/${f#*:}"
	done
} > "$tmp/radiomanifest"
# the Bluetooth patch's, from its own repository
echo "stand-in hcd" > "$tmp/fw/BCM4345C0.hcd"
{
	echo "commit $commit"
	echo "file BCM4345C0.hcd $(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$tmp/fw/BCM4345C0.hcd") $(wc -c < "$tmp/fw/BCM4345C0.hcd" | tr -d ' ') test https://example.invalid/$commit/BCM4345C0.hcd"
} > "$tmp/btmanifest"
# the Zero 2 W's radio and Bluetooth patches, its own manifests
sha256() { python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
{
	echo "commit $commit"
	for f in brcmfmac43436-sdio.bin brcmfmac43436-sdio.clm_blob brcmfmac43436-sdio.txt brcmfmac43436s-sdio.bin brcmfmac43436s-sdio.txt; do
		echo "stand-in radio $f" > "$tmp/fw/$f"
		echo "file $f $(sha256 "$tmp/fw/$f") $(wc -c < "$tmp/fw/$f" | tr -d ' ') test https://example.invalid/$commit/$f"
	done
} > "$tmp/zradiomanifest"
{
	echo "commit $commit"
	for f in SYN43430A1.hcd SYN43430B0.hcd; do
		echo "stand-in hcd $f" > "$tmp/fw/$f"
		echo "file $f $(sha256 "$tmp/fw/$f") $(wc -c < "$tmp/fw/$f" | tr -d ' ') test https://example.invalid/$commit/$f"
	done
} > "$tmp/zbtmanifest"
head -c 300000 /dev/urandom > "$tmp/kernel.img"
echo "a developer's own file" > "$ROOT/$untracked"

# The reader: the partition from the MBR, then the BPB, the FAT and the
# directories. Prints one line per file, "path size sha256", and one
# per directory, "path/".
cat > "$tmp/fatls.py" <<'EOF'
import hashlib, struct, sys
img = open(sys.argv[1], "rb").read()
assert img[510:512] == b"\x55\xaa", "no MBR signature"
ptype = img[446 + 4]
assert ptype in (0x0B, 0x0C), "partition 1 is not FAT32 (type %#x)" % ptype
pstart = struct.unpack_from("<I", img, 446 + 8)[0] * 512
bs = img[pstart:pstart + 512]
sec, spc, resv, nfat = struct.unpack_from("<HBHB", bs, 11)
fatsz, rootclus = struct.unpack_from("<I", bs, 36)[0], struct.unpack_from("<I", bs, 44)[0]
fat = img[pstart + resv * sec: pstart + (resv + fatsz) * sec]
data = pstart + (resv + nfat * fatsz) * sec
csize = spc * sec
def chain(c):
    out = []
    while 2 <= c < 0x0FFFFFF8:
        out.append(c)
        c = struct.unpack_from("<I", fat, 4 * c)[0] & 0x0FFFFFFF
    return out
def read(c, size=None):
    b = b"".join(img[data + (x - 2) * csize: data + (x - 1) * csize] for x in chain(c))
    return b if size is None else b[:size]
def walk(c, path):
    d = read(c)
    lfn = {}
    for o in range(0, len(d), 32):
        e = d[o:o + 32]
        if e[0] == 0:
            break
        if e[0] == 0xE5:
            lfn = {}; continue
        if e[11] == 0x0F:
            n = e[1:11] + e[14:26] + e[28:32]
            lfn[e[0] & 0x1F] = n
            continue
        short = e[0:11]
        if short in (b".          ", b"..         "):
            lfn = {}; continue
        if lfn:
            u = b"".join(lfn[k] for k in sorted(lfn)).decode("utf-16-le")
            name = u.split("\x00")[0]
        else:
            b, x = short[:8].decode().rstrip(), short[8:].decode().rstrip()
            name = b + ("." + x if x else "")
        lfn = {}
        clus = struct.unpack_from("<H", e, 20)[0] << 16 | struct.unpack_from("<H", e, 26)[0]
        size = struct.unpack_from("<I", e, 28)[0]
        p = path + name
        if e[11] & 0x10:
            print(p + "/")
            walk(clus, p + "/")
        else:
            print("%s %d %s" % (p, size, hashlib.sha256(read(clus, size) if size else b"").hexdigest()))
walk(rootclus, "/")
EOF

sha() { python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }

# has <listing> <path> <host file>: the card has the file, with those bytes
has() {
	want=$(sha "$3")
	if grep -q "^$2 [0-9]* $want\$" "$1"; then return 0; fi
	echo "    $2: $(grep "^$2 " "$1" || echo absent) (want $want)"
	return 1
}

for board in rpi3bplus rpizero2w rpi4b rpi5; do
	radio=$tmp/radiomanifest bt=$tmp/btmanifest
	case $board in
	rpi3bplus) soc=bcm2837; own="bootcode.bin start.elf fixup.dat"; other="start4.elf fixup4.dat bcm2711-rpi-4-b.dtb bcm2712-rpi-5-b.dtb bcm2712d0-rpi-5-b.dtb" ;;
	# the 3B+'s boot files and card files, its own radio's firmware
	rpizero2w) soc=bcm2837; own="bootcode.bin start.elf fixup.dat"; other="start4.elf fixup4.dat bcm2711-rpi-4-b.dtb bcm2712-rpi-5-b.dtb bcm2712d0-rpi-5-b.dtb"
		radio=$tmp/zradiomanifest bt=$tmp/zbtmanifest ;;
	rpi4b)     soc=bcm2711; own="start4.elf fixup4.dat bcm2711-rpi-4-b.dtb"; other="bootcode.bin start.elf fixup.dat bcm2712-rpi-5-b.dtb bcm2712d0-rpi-5-b.dtb" ;;
	# the Pi 5 boots from its EEPROM's firmware: on the card only its
	# device trees (the C1 and D0 steppings), and none of the others' boot files
	rpi5)      soc=bcm2712; own="bcm2712-rpi-5-b.dtb bcm2712d0-rpi-5-b.dtb"; other="bootcode.bin start.elf fixup.dat start4.elf fixup4.dat bcm2711-rpi-4-b.dtb" ;;
	esac
	img=$tmp/$board.img
	if sh tools/mkpiimage.sh --size 256 --firmware "$tmp/fw" --manifest "$tmp/manifest" \
		--radio-manifest "$radio" --bt-manifest "$bt" \
		$board "$tmp/kernel.img" "$img" > "$tmp/$board.log" 2>&1; then
		pass "$board: mkpiimage builds a card"
	else
		failed "$board: mkpiimage failed: $(tail -3 "$tmp/$board.log" | tr '\n' ' ')"
		continue
	fi
	if ! python3 "$tmp/fatls.py" "$img" > "$tmp/$board.ls" 2> "$tmp/$board.err"; then
		failed "$board: the card does not read back: $(tail -1 "$tmp/$board.err")"
		continue
	fi
	L=$tmp/$board.ls

	ok=1
	for f in $own LICENCE.broadcom; do has "$L" "/$f" "$tmp/fw/$f" || ok=0; done
	[ $ok = 1 ] && pass "$board: its firmware and LICENCE.broadcom are on it" || failed "$board: its firmware"
	ok=1
	if [ $board = rpizero2w ]; then
		for f in brcmfmac43436-sdio.bin brcmfmac43436-sdio.clm_blob brcmfmac43436-sdio.txt \
			brcmfmac43436s-sdio.bin brcmfmac43436s-sdio.txt SYN43430A1.hcd SYN43430B0.hcd; do
			has "$L" /firmware/$f "$tmp/fw/$f" || ok=0
		done
		has "$L" /firmware/LICENCE.synaptics-wifi os/bcm/card/LICENCE.synaptics-wifi || ok=0
		has "$L" /firmware/LICENCE.synaptics-bt os/bcm/card/LICENCE.synaptics-bt || ok=0
		want=9 what="both radios' firmware (43436, 43436s), their Bluetooth patches, and Synaptics' licences"
	else
		has "$L" /firmware/brcmfmac43455-sdio.bin "$tmp/fw/cyfmac43455-sdio-standard.bin" || ok=0
		has "$L" /firmware/brcmfmac43455-sdio.clm_blob "$tmp/fw/cyfmac43455-sdio.clm_blob" || ok=0
		has "$L" /firmware/brcmfmac43455-sdio.txt "$tmp/fw/brcmfmac43455-sdio.txt" || ok=0
		has "$L" /firmware/BCM4345C0.hcd "$tmp/fw/BCM4345C0.hcd" || ok=0
		has "$L" /firmware/LICENCE.cypress os/bcm/card/LICENCE.cypress || ok=0
		want=5 what="the radio's firmware, by the driver's names, its Bluetooth patch, and LICENCE.cypress"
	fi
	[ "$(grep -c '^/firmware/.' "$L")" = $want ] || { echo "    firmware/ holds $(grep -c '^/firmware/.' "$L") files, not $want"; ok=0; }
	[ $ok = 1 ] && pass "$board: firmware/ is $what" \
		|| failed "$board: the radio's firmware"
	ok=1
	# every file on the card that boot reads as a setting (BAREMETAL.md
	# section 5; osinit, boot-baremetal.sh): a bench card's, never a
	# release's, which starts the login screen and offers nothing
	for f in $other skiplogon wifi netconsole rootpath cmdline.txt \
		camera cpulisten bt btkeys vms usbquirks; do
		grep -q "^/$f\( \|$\)" "$L" && { echo "    /$f is on the card"; ok=0; }
	done
	[ $ok = 1 ] && pass "$board: nothing of the other board's, and no control file" || failed "$board: the card has what it should not"
	ok=1
	for f in os/$soc/card/*; do has "$L" "/$(basename "$f")" "$f" || ok=0; done
	has "$L" /README.txt os/bcm/card/README.txt || ok=0
	has "$L" /LICENSE LICENSE || ok=0
	has "$L" /NOTICE NOTICE || ok=0
	[ $ok = 1 ] && pass "$board: config.txt, the tryboot files, README.txt, LICENSE and NOTICE are the tree's" || failed "$board: the card's own files"
	has "$L" /infernode8.img "$tmp/kernel.img" && pass "$board: the kernel is infernode8.img, byte for byte" || failed "$board: the kernel"

	# what the board's boot ROM and firmware find: short names only, the
	# firmware's bytes, and config.txt's load-bearing lines (tools/piromcheck.py
	# says why each one); release.yml runs the same on the real images
	if python3 tools/piromcheck.py --firmware "$tmp/fw" $board "$img" > "$tmp/$board.rom" 2>&1; then
		pass "$board: the boot ROM and firmware find what they need (piromcheck)"
	else
		sed 's/^/    /' "$tmp/$board.rom"
		failed "$board: piromcheck"
	fi

	ok=1
	for f in dis/sh.dis dis/lucifer.dis dis/wm/logon.dis dis/wm/wm.dis lib/lucifer/boot-baremetal.sh lib/lucifer/boot.sh lib/sh/session lib/lucifer/start.sh lib/sh/profile lib/wm/desktop.sh; do has "$L" "/$f" "$f" || ok=0; done
	[ $ok = 1 ] && pass "$board: dis/ and lib/ are the tree's" || failed "$board: dis/ or lib/"
	ndis=$(find dis -type f | wc -l | tr -d ' ')
	ncard=$(grep -c '^/dis/.* [0-9]* ' "$L")
	[ "$ndis" = "$ncard" ] && pass "$board: every file of dis/ ($ndis)" || failed "$board: dis/ has $ndis files and the card $ncard"
	ok=1
	for t in acme xenith; do
		has "$L" "/$t/dis/win.dis" "$t/dis/win.dis" || ok=0
		nt=$(find $t -type f | wc -l | tr -d ' ')
		nc=$(grep -c "^/$t/.* [0-9]* " "$L")
		[ "$nt" = "$nc" ] || { echo "    $t/ has $nt files and the card $nc"; ok=0; }
	done
	[ $ok = 1 ] && pass "$board: every file of acme/ and xenith/ (win, adiff, ...)" || failed "$board: acme/ or xenith/"
	ngit=$(git ls-files -- lib fonts icons | wc -l | tr -d ' ')
	ncard=$(grep -c '^/\(lib\|fonts\|icons\)/.* [0-9]* ' "$L")
	[ "$ngit" = "$ncard" ] && pass "$board: lib/, fonts/ and icons/ are git's $ngit files, no more" \
		|| failed "$board: git tracks $ngit files in lib/ fonts/ icons/ and the card has $ncard"
	grep -q "^/$untracked " "$L" && failed "$board: an untracked file in lib/ is on the card" \
		|| pass "$board: an untracked file in lib/ is not"
	# usr/inferno, the home the first boot makes its secstore account in:
	# a card without it could not make one ("'/usr/inferno' does not
	# exist", on a 4B) -- and no key in it, though git tracks one
	ok=1
	for f in usr/inferno/lib/profile usr/inferno/lib/plumbing usr/inferno/namespace usr/inferno/charon/config; do
		has "$L" "/$f" "$f" || ok=0
	done
	for d in keyring secstore tmp; do
		grep -q "^/usr/inferno/$d/\$" "$L" || { echo "    no /usr/inferno/$d/"; ok=0; }
		grep -q "^/usr/inferno/$d/." "$L" && { echo "    /usr/inferno/$d/ is not empty: $(grep "^/usr/inferno/$d/." "$L" | head -2 | tr '\n' ' ')"; ok=0; }
	done
	[ $ok = 1 ] && pass "$board: usr/inferno is the tree's home, with empty keyring/, secstore/ and tmp/" \
		|| failed "$board: usr/inferno"
	grep -q '^/usr/inferno/keyring/default ' "$L" && failed "$board: the tree's test key (usr/inferno/keyring/default) is on the card" \
		|| pass "$board: the tree's test key is not on the card"

	FSCK=$(command -v fsck.fat 2>/dev/null || ls /usr/sbin/fsck.fat /sbin/fsck.fat 2>/dev/null | head -1)
	if [ -n "$FSCK" ]; then
		dd if="$img" of="$tmp/part" bs=512 skip=2048 2>/dev/null
		if "$FSCK" -n "$tmp/part" > "$tmp/fsck.txt" 2>&1; then
			pass "$board: fsck.fat finds nothing wrong"
		else
			failed "$board: fsck.fat: $(tail -3 "$tmp/fsck.txt" | tr '\n' ' ')"
		fi
		rm -f "$tmp/part"
	else
		echo "SKIP: $board: no fsck.fat"
	fi
	rm -f "$img"
done

# a tracked file that is not in the working tree: refused, nothing left
if git ls-files --error-unmatch "$gone" >/dev/null 2>&1 && [ -f "$gone" ]; then
	mv "$gone" "$tmp/gone"
	if sh tools/mkpiimage.sh --size 256 --firmware "$tmp/fw" --manifest "$tmp/manifest" \
		--radio-manifest "$tmp/radiomanifest" --bt-manifest "$tmp/btmanifest" \
		rpi4b "$tmp/kernel.img" "$tmp/gone.img" > "$tmp/gone.log" 2>&1; then
		failed "a card was made without $gone, a tracked file missing from the working tree"
	elif [ -e "$tmp/gone.img" ]; then
		failed "a build refused for a missing file left an image behind"
	elif grep -q 'could not read the tracked lib/, fonts/ and icons/' "$tmp/gone.log"; then
		pass "a tracked file missing from the working tree refuses the card"
	else
		failed "the refusal does not say why: $(tail -2 "$tmp/gone.log" | tr '\n' ' ')"
	fi
	mv "$tmp/gone" "$gone"
	rm -f "$tmp/gone.img"
else
	echo "SKIP: $gone is not a tracked file here"
fi

# a symbolic link in dis/, to a file outside the tree: refused, and what
# it leads to is on no card
echo "PIIMAGE-TEST-A-FILE-OUTSIDE-THE-TREE" > "$tmp/outside"
ln -s "$tmp/outside" "$link"
if sh tools/mkpiimage.sh --size 256 --firmware "$tmp/fw" --manifest "$tmp/manifest" \
	--radio-manifest "$tmp/radiomanifest" --bt-manifest "$tmp/btmanifest" \
	rpi4b "$tmp/kernel.img" "$tmp/link.img" > "$tmp/link.log" 2>&1; then
	if grep -q 'PIIMAGE-TEST-A-FILE-OUTSIDE-THE-TREE' "$tmp/link.img"; then
		failed "a symbolic link in dis/ was followed: a file from outside the tree is on the card"
	else
		failed "a card was made of a tree with a symbolic link in it"
	fi
elif [ -e "$tmp/link.img" ]; then
	failed "a build refused for a symbolic link left an image behind"
elif grep -q 'piimage-test-link is a symbolic link' "$tmp/link.log"; then
	pass "a symbolic link in a tree that goes on the card refuses it"
else
	failed "the refusal does not say why: $(tail -2 "$tmp/link.log" | tr '\n' ' ')"
fi
rm -f "$link" "$tmp/link.img"
# mkcard.py without --nolinks is as it was for the boards' test cards: a
# link is followed, and one that leads nowhere left out
mkdir -p "$tmp/lt" && echo hello > "$tmp/lt/a.txt" && ln -s "$tmp/outside" "$tmp/lt/in" && ln -s /nonexistent/x "$tmp/lt/dangling"
if python3 tools/mkcard.py "$tmp/lt.img" 64 "/t=$tmp/lt" > "$tmp/lt.log" 2>&1 &&
   grep -q 'PIIMAGE-TEST-A-FILE-OUTSIDE-THE-TREE' "$tmp/lt.img"; then
	pass "mkcard.py without --nolinks follows a link, as the test cards' callers have it"
else
	failed "mkcard.py without --nolinks: $(tail -1 "$tmp/lt.log")"
fi
if python3 tools/mkcard.py --nolinks "$tmp/lt2.img" 64 "/t=$tmp/lt" > "$tmp/lt.log" 2>&1 || [ -e "$tmp/lt2.img" ]; then
	failed "mkcard.py --nolinks made a card of a tree with links"
else
	pass "mkcard.py --nolinks refuses a link, and one that leads nowhere"
fi
rm -f "$tmp/lt.img" "$tmp/lt2.img"

# firmware that is not what the manifest says: refused, nothing left
echo "not the firmware" > "$tmp/fw/start4.elf"
if sh tools/mkpiimage.sh --size 256 --firmware "$tmp/fw" --manifest "$tmp/manifest" \
	--radio-manifest "$tmp/radiomanifest" --bt-manifest "$tmp/btmanifest" \
	rpi4b "$tmp/kernel.img" "$tmp/bad.img" > "$tmp/bad.log" 2>&1; then
	failed "firmware that does not match its manifest was used"
elif [ -e "$tmp/bad.img" ]; then
	failed "a refused build left an image behind"
elif grep -q 'MISMATCH' "$tmp/bad.log"; then
	pass "firmware that does not match its manifest is refused, and no image is made"
else
	failed "the refusal does not say why: $(tail -2 "$tmp/bad.log" | tr '\n' ' ')"
fi

# piromcheck must refuse each fault a board has shown, for the reason the
# board showed it: it is what stands in for the board, here and in
# release.yml, so a checker that passes everything would be worse than
# none. Each card is a small one of mkcard's, the 3B+'s files and its
# config.txt, with one thing broken.
mkdir -p "$tmp/rom"
sed -e '/^core_freq/d' os/bcm2837/card/config.txt > "$tmp/rom/nopin.txt"
sed -e 's/^core_freq_min=.*/core_freq_min=200/' os/bcm2837/card/config.txt > "$tmp/rom/unequal.txt"
sed -e '/^max_framebuffers/d' os/bcm2837/card/config.txt > "$tmp/rom/onefb.txt"
sed -e 's/^kernel=.*/kernel=kernel8.img/' os/bcm2837/card/config.txt > "$tmp/rom/nokernel.txt"
romcard() {	# romcard <out> <config.txt>: the 3B+'s boot files and that config
	python3 tools/mkcard.py "$1" 48 /bootcode.bin="$tmp/fw/bootcode.bin" /start.elf="$tmp/fw/start.elf" \
		/fixup.dat="$tmp/fw/fixup.dat" /config.txt="$2" /tryboot.txt=os/bcm2837/card/tryboot.txt \
		/infernode8.img="$tmp/kernel.img" >/dev/null
}
# refused <name> <image> <pattern>: piromcheck fails it, saying <pattern>
refused() {
	if python3 tools/piromcheck.py --firmware "$tmp/fw" rpi3bplus "$2" > "$tmp/rom/out" 2>&1; then
		failed "piromcheck passes a card with $1"
	elif grep -q "$3" "$tmp/rom/out"; then
		pass "piromcheck refuses a card with $1"
	else
		failed "piromcheck refuses a card with $1, but not for that reason: $(head -2 "$tmp/rom/out" | tr '\n' ' ')"
	fi
}
romcard "$tmp/rom/good.img" os/bcm2837/card/config.txt
if python3 tools/piromcheck.py --firmware "$tmp/fw" rpi3bplus "$tmp/rom/good.img" > "$tmp/rom/out" 2>&1; then
	pass "piromcheck passes the 3B+'s files and config.txt on a card of mkcard's"
else
	failed "piromcheck refuses the good card: $(head -2 "$tmp/rom/out" | tr '\n' ' ')"
fi
# the fault that kept a release card's candidate kernel from ever
# running: no tryboot.txt, which is what the firmware reads after a
# tryboot reset (the [tryboot] section it ignores)
python3 tools/mkcard.py "$tmp/rom/notry.img" 48 /bootcode.bin="$tmp/fw/bootcode.bin" /start.elf="$tmp/fw/start.elf" \
	/fixup.dat="$tmp/fw/fixup.dat" /config.txt=os/bcm2837/card/config.txt /infernode8.img="$tmp/kernel.img" >/dev/null
refused "no tryboot.txt" "$tmp/rom/notry.img" "tryboot.txt"
# the fault that kept a 3B+ at a steady red LED: bootcode.bin with only
# a generated alias for a short name, as mkcard wrote it before
python3 - "$tmp/rom/good.img" "$tmp/rom/alias.img" <<'EOF'
import sys
b = open(sys.argv[1], "rb").read()
assert b.count(b"BOOTCODEBIN") == 1
open(sys.argv[2], "wb").write(b.replace(b"BOOTCODEBIN", b"BOOTCO~1BIN"))
EOF
refused "bootcode.bin's short name an alias (BOOTCO~1.BIN)" "$tmp/rom/alias.img" "no short name BOOTCODE.BIN"
# the fault that made the console unreadable: the core clock left free
romcard "$tmp/rom/nopin.img" "$tmp/rom/nopin.txt"
refused "no core_freq pin in config.txt" "$tmp/rom/nopin.img" "core clock is not pinned"
romcard "$tmp/rom/unequal.img" "$tmp/rom/unequal.txt"
refused "core_freq_min unequal to core_freq" "$tmp/rom/unequal.img" "core clock is not pinned"
romcard "$tmp/rom/onefb.img" "$tmp/rom/onefb.txt"
refused "no max_framebuffers=2" "$tmp/rom/onefb.img" "no second display"
romcard "$tmp/rom/nokernel.img" "$tmp/rom/nokernel.txt"
refused "a kernel= that is not on the card" "$tmp/rom/nokernel.img" "kernel=kernel8.img is not on the card"
echo "not the firmware" > "$tmp/rom/start.elf"
python3 tools/mkcard.py "$tmp/rom/wrongfw.img" 48 /bootcode.bin="$tmp/fw/bootcode.bin" /start.elf="$tmp/rom/start.elf" \
	/fixup.dat="$tmp/fw/fixup.dat" /config.txt=os/bcm2837/card/config.txt /infernode8.img="$tmp/kernel.img" >/dev/null
refused "a start.elf that is not the pinned firmware" "$tmp/rom/wrongfw.img" "start.elf on the card is not"
rm -rf "$tmp/rom"

# docs/BAREMETAL.md shows these files whole, so a reader making a card by
# hand makes this one: the copies must not drift apart
cat > "$tmp/docblock.py" <<'EOF'
import re, sys
body = "\n".join(l for l in open(sys.argv[1]).read().strip().split("\n") if not l.startswith("#")).strip()
doc = open(sys.argv[2]).read()
blocks = ["\n".join(l[4:] for l in b.strip("\n").split("\n")) for b in re.findall(r"\n((?:    \S.*\n|\n)+)", doc)]
sys.exit(0 if any(b.strip() == body for b in blocks) else 1)
EOF
for f in os/bcm2837/card/config.txt os/bcm2837/card/tryboot.txt os/bcm2711/card/config.txt os/bcm2711/card/tryboot.txt; do
	# the console's baud is divided from the core clock once, at boot:
	# a firmware left to scale it garbles the console (and the shell on it)
	fq=$(sed -n 's/^core_freq=//p' "$f" | head -1)
	if [ -n "$fq" ] && grep -qx "core_freq_min=$fq" "$f"; then
		pass "$f pins the core clock ($fq MHz)"
	else
		failed "$f does not pin the core clock (core_freq and core_freq_min, equal)"
	fi
	if python3 "$tmp/docblock.py" "$f" docs/BAREMETAL.md; then
		pass "docs/BAREMETAL.md shows $f as it is"
	else
		failed "docs/BAREMETAL.md has no block that is $f (without its comments)"
	fi
done

[ $fail = 0 ] || exit 1
exit 0
