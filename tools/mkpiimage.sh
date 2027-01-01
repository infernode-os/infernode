#!/bin/sh
#
# mkpiimage.sh -- the card image a Raspberry Pi owner flashes: the
# firmware, config.txt, the kernel and the whole userspace on one FAT32
# partition, laid out as docs/BAREMETAL.md, section 4, describes a card.
#
# Usage:
#     tools/mkpiimage.sh [--size MB] [--firmware DIR] [--manifest FILE] [--radio-manifest FILE]
#                        [--bt-manifest FILE] BOARD KERNEL OUT.img
#
#     BOARD      rpi3bplus or rpizero2w (bcm2837-kernel.img),
#                rpi4b (bcm2711-kernel.img) or
#                rpi5 (bcm2712-kernel.img). One board per image: the
#                kernels differ, and so do the firmware and config.txt.
#     KERNEL     the kernel, as tests/host/baremetal_test.sh leaves it in
#                BAREMETAL_BUILD_DIR; it goes on the card as infernode8.img.
#     OUT.img    the image, uncompressed.
#     --size MB  the card's size (default 1024). What the userspace does
#                not use is the machine's writable usr/: the partition is
#                not grown to fill a bigger card.
#     --firmware DIR
#                take the boot, radio and Bluetooth firmware from DIR (by their
#                upstream names) instead of downloading them; they are
#                checked against their manifests either way.
#     --manifest FILE
#                the boot firmware's manifest (default
#                tools/pi-bootfw-manifest.txt); for tests.
#     --radio-manifest FILE
#                the radio firmware's manifest (default
#                tools/pi-firmware-manifest.txt); for tests.
#     --bt-manifest FILE
#                the Bluetooth patch's manifest (default
#                tools/pi-btfw-manifest.txt; for rpizero2w the
#                -zero2w manifests, radio and Bluetooth both); for tests.
#
# What goes on the card, and from where:
#   - the boot firmware this board needs, and LICENCE.broadcom, fetched
#     and checked by tools/pi-firmware.sh against the manifest;
#   - in firmware/, the CYW43455 radio's firmware (every board but the
#     Zero 2 W has that radio; the Zero 2 W's CYW43436 or 43436s takes
#     the -zero2w manifests' files, SYN43430A1.hcd and SYN43430B0.hcd,
#     and os/bcm/card/LICENCE.synaptics-wifi and -bt in place of
#     LICENCE.cypress) and its Bluetooth patch, BCM4345C0.hcd, fetched and checked
#     the same way, and os/bcm/card/LICENCE.cypress, the licence they are
#     distributed under:
#     for use with Cypress parts, which is what this card is for. The
#     reason these files go on a Pi card and in no other release is in
#     tools/pi-firmware-manifest.txt;
#   - os/<soc>/card/: config.txt, tryboot.txt and tryboot.cmd;
#   - os/bcm/card/README.txt, LICENSE and NOTICE;
#   - the kernel as infernode8.img;
#   - dis/, acme/ and xenith/, which must already be built
#     (tools/verify-dis-build.sh); acme/ and xenith/ hold the commands
#     each binds before /dis (win, adiff, Mail, Agent, ...);
#   - lib/, fonts/ and icons/: the files git tracks and nothing else, so
#     that a developer's own untracked configuration (lib/ndb/llm, keys)
#     cannot reach an image built from their tree. The names are git's
#     and the content the working tree's: a tracked file changed and not
#     committed goes as it is, and one that is missing refuses the card;
#   - usr/inferno, the home a hosted tree carries, as git tracks it but
#     for keyring/default (a test key): it is the machine's writable
#     home, and the first boot makes its secstore account under it.
# A symbolic link in any of these refuses the card: a card has no links,
# and following one would put a file from outside the tree on it.
# No file boot reads as a setting (skiplogon, wifi, netconsole, rootpath,
# camera, cpulisten, bt, btkeys, vms, usbquirks): a new card
# starts the login screen and offers nothing on the network.
#
# Needs sh, git, python3, and curl unless --firmware is given.
#
# Exit status: 0 done; 1 the image could not be made; 2 usage.

set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIZE=1024
FWFROM=
MANIFEST="$ROOT/tools/pi-bootfw-manifest.txt"
RADIOMANIFEST=
BTMANIFEST=

usage() {
	sed -n '/^# Usage:/,/^# What goes on the card/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d' >&2
	exit 2
}

die() {
	echo "mkpiimage: $*" >&2
	exit 1
}

while [ $# -gt 0 ]; do
	case $1 in
	--size)
		[ $# -ge 2 ] || usage
		SIZE=$2; shift 2 ;;
	--firmware)
		[ $# -ge 2 ] || usage
		FWFROM=$2; shift 2 ;;
	--manifest)
		[ $# -ge 2 ] || usage
		MANIFEST=$2; shift 2 ;;
	--radio-manifest)
		[ $# -ge 2 ] || usage
		RADIOMANIFEST=$2; shift 2 ;;
	--bt-manifest)
		[ $# -ge 2 ] || usage
		BTMANIFEST=$2; shift 2 ;;
	-h|--help)
		usage ;;
	-*)
		echo "mkpiimage: unknown option $1" >&2
		usage ;;
	*)
		break ;;
	esac
done
[ $# -eq 3 ] || usage
BOARD=$1 KERNEL=$2 OUT=$3

case $SIZE in
''|*[!0-9]*) die "--size is not a number of MB: $SIZE" ;;
esac

# What each board's card holds that the other's does not.
case $BOARD in
rpi3bplus)
	SOC=bcm2837
	FIRMWARE="bootcode.bin start.elf fixup.dat"
	CARDFILES="config.txt tryboot.txt tryboot.cmd" ;;
rpizero2w)
	# The 3B+'s SoC, kernel and card files; its own radio, which is a
	# CYW43436 or a CYW43436s by the board, under Synaptics' licences.
	SOC=bcm2837
	FIRMWARE="bootcode.bin start.elf fixup.dat"
	CARDFILES="config.txt tryboot.txt tryboot.cmd"
	RADIO=zero2w ;;
rpi4b)
	SOC=bcm2711
	FIRMWARE="start4.elf fixup4.dat bcm2711-rpi-4-b.dtb"
	CARDFILES="config.txt tryboot.txt tryboot.cmd" ;;
rpi5)
	SOC=bcm2712
	FIRMWARE="bcm2712-rpi-5-b.dtb bcm2712d0-rpi-5-b.dtb"
	CARDFILES="config.txt tryboot.txt tryboot.cmd" ;;
*)
	echo "mkpiimage: unknown board $BOARD (rpi3bplus, rpizero2w, rpi4b or rpi5)" >&2
	usage ;;
esac

# The radio: its Wi-Fi firmware and Bluetooth patches, by manifest, and
# the licences they are under. Every board but the Zero 2 W has the
# CYW43455.
case ${RADIO:-43455} in
43455)
	: "${RADIOMANIFEST:=$ROOT/tools/pi-firmware-manifest.txt}"
	: "${BTMANIFEST:=$ROOT/tools/pi-btfw-manifest.txt}"
	BTFILES="BCM4345C0.hcd"
	LICENCES="LICENCE.cypress" ;;
zero2w)
	: "${RADIOMANIFEST:=$ROOT/tools/pi-firmware-manifest-zero2w.txt}"
	: "${BTMANIFEST:=$ROOT/tools/pi-btfw-manifest-zero2w.txt}"
	BTFILES="SYN43430A1.hcd SYN43430B0.hcd"
	LICENCES="LICENCE.synaptics-wifi LICENCE.synaptics-bt" ;;
esac

[ -f "$KERNEL" ] || die "no kernel at $KERNEL"
for f in dis/sh.dis dis/lucifer.dis dis/wm/logon.dis acme/dis/win.dis xenith/dis/win.dis; do
	[ -f "$ROOT/$f" ] || die "$f is not built; build dis/ first (CLAUDE.md, 'Dis Files')"
done
git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 \
	|| die "$ROOT is not a git checkout: only files git tracks go on a card, and there is no telling which those are"

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/mkpiimage.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT INT TERM

# The firmware, checked against its manifest, into DIR/firmware: the
# boot firmware's into $STAGE/boot, the radio's into $STAGE/radio, the
# Bluetooth patch into $STAGE/bt.
# pi-firmware.sh refuses a set in which any file does not match.
getfirmware() {	# getfirmware <manifest> <dir> <what>
	mkdir -p "$2"
	if [ -n "$FWFROM" ]; then
		sh "$ROOT/tools/pi-firmware.sh" --manifest "$1" --from "$FWFROM" "$2"
	else
		sh "$ROOT/tools/pi-firmware.sh" --manifest "$1" "$2"
	fi >"$2.log" 2>&1 || { cat "$2.log" >&2; die "the $3 firmware did not check out"; }
}
getfirmware "$MANIFEST" "$STAGE/boot" boot
getfirmware "$RADIOMANIFEST" "$STAGE/radio" radio
getfirmware "$BTMANIFEST" "$STAGE/bt" Bluetooth
for l in $LICENCES; do
	[ -f "$ROOT/os/bcm/card/$l" ] || die "no os/bcm/card/$l"
done

# The files of a list (names ended by NUL, relative to the tree) into
# $STAGE/tree. Each step's status is looked at: as one pipeline, git's
# and the reading tar's were lost, and a card was made without a tracked
# file that was missing from the working tree.
# (tar, not cp --parents: macOS's cp has no --parents.)
copylist() {	# copylist <list> <what>
	(cd "$ROOT" && tar --null -T "$1" -cf "$STAGE/tree.tar") \
		|| die "could not read $2 (is a tracked file missing from the working tree?)"
	tar -xf "$STAGE/tree.tar" -C "$STAGE/tree" || die "could not copy $2"
	rm -f "$STAGE/tree.tar"
}

# lib/, fonts/ and icons/ as git has them.
mkdir -p "$STAGE/tree"
git -C "$ROOT" ls-files -z -- lib fonts icons > "$STAGE/files" \
	|| die "git could not list the tracked lib/, fonts/ and icons/"
[ -s "$STAGE/files" ] || die "git tracks nothing in lib/, fonts/ and icons/"
copylist "$STAGE/files" "the tracked lib/, fonts/ and icons/"

# usr/inferno, the home a hosted tree has (profile, plumbing, namespace,
# charon's config; empty keyring/, secstore/ and tmp/), as git has it --
# less keyring/default, a test key: a key on every card would be the
# same key on every board. Without /usr/inferno the first boot could not
# make its secstore account at all.
git -C "$ROOT" ls-files -z -- usr/inferno > "$STAGE/files" \
	|| die "git could not list the tracked usr/inferno"
[ -s "$STAGE/files" ] || die "git tracks nothing in usr/inferno"
tr '\0' '\n' < "$STAGE/files" | grep -v -e '^usr/inferno/keyring/' -e '/\.gitkeep$' \
	| tr '\n' '\0' > "$STAGE/files.usr"
[ -s "$STAGE/files.usr" ] || die "nothing of usr/inferno is left to copy"
copylist "$STAGE/files.usr" "the tracked usr/inferno"
mkdir -p "$STAGE/tree/usr/inferno/keyring" "$STAGE/tree/usr/inferno/secstore" "$STAGE/tree/usr/inferno/tmp"

set -- "/infernode8.img=$KERNEL" \
	"/README.txt=$ROOT/os/bcm/card/README.txt" \
	"/LICENSE=$ROOT/LICENSE" "/NOTICE=$ROOT/NOTICE" \
	"/LICENCE.broadcom=$STAGE/boot/firmware/LICENCE.broadcom" \
	"/firmware=$STAGE/radio/firmware"
for f in $BTFILES; do
	set -- "$@" "/firmware/$f=$STAGE/bt/firmware/$f"
done
for l in $LICENCES; do
	set -- "$@" "/firmware/$l=$ROOT/os/bcm/card/$l"
done
for f in $FIRMWARE; do
	set -- "$@" "/$f=$STAGE/boot/firmware/$f"
done
for f in $CARDFILES; do
	[ -f "$ROOT/os/$SOC/card/$f" ] || die "no os/$SOC/card/$f"
	set -- "$@" "/$f=$ROOT/os/$SOC/card/$f"
done
set -- "$@" "/dis=$ROOT/dis" "/acme=$ROOT/acme" "/xenith=$ROOT/xenith" \
	"/lib=$STAGE/tree/lib" "/fonts=$STAGE/tree/fonts" \
	"/icons=$STAGE/tree/icons" "/usr=$STAGE/tree/usr"

python3 "$ROOT/tools/mkcard.py" --nolinks "$OUT" "$SIZE" "$@" || die "mkcard failed"
echo "mkpiimage: $OUT is a card for the $BOARD ($SOC)"
