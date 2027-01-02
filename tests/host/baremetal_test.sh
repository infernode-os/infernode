#!/bin/bash
#
# tests/host/baremetal_test.sh
#
# Build the bare-metal AArch64 kernel (os/arm64 + os/bcm2837), boot it
# under QEMU's raspi3b machine, and assert on what it reports over the
# serial console -- and, where the console cannot tell, on what QMP shows
# (framebuffer pixels, USB hotplug) and on what comes back through the
# emulated network (TCP echo, DHCP) and SD card (the install image).
#
# This is also the only supported way to BUILD the kernel; see
# os/bcm2837/README.md "Building" for why. BAREMETAL_BUILD_DIR keeps the
# artefacts (bcm2837-kernel.img is the kernel8.img for a card).
#
# What it covers, in boot order: EL2->EL1 and the exception round trip
# (with an injected fault to prove the panic path reports), the MMU,
# clocks and interrupts, allocators, the scheduler, the namespace and
# devices, the Dis VM and the JIT (bit-identical against the interpreter,
# and faster), the shell, os/ip over the USB Ethernet driver, USB
# keyboard and mouse including hot-plug and unplug, the SD card and
# dossrv, GPIO, #B/bootimage against the file it booted, and this side
# of the tryboot A/B path: the command line reaching the kernel and
# osinit, the boot watchdog's arming write and its "booted" release,
# and "tryboot" on /dev/sysctl resetting the machine.
#
# What it cannot cover, and only the board does: split I/D caches (the
# JIT's icache maintenance), bus vs physical DMA addresses, the LAN78xx
# family (QEMU's usb-net speaks RNDIS), SMP timing, the firmware's side
# of tryboot and the watchdog's countdown (QEMU acknowledges every
# property tag and resets on the arming write; see the tryboot section
# below), the DSI panel, and anything the userspace on a card does
# after osinit (logon, secstored, the desktop). See the README's "Next".
#
# A second machine, QEMU's virt (os/virt), runs after the board: the
# same kernel with virtio devices under it, a shorter list of checks
# (run_virt, at the end), and the one boot here that reaches the
# desktop. BAREMETAL_PLATFORMS=bcm2837 or =virt runs one of them.
#
# Does NOT source common.sh: that resolves $EMU, and nothing here runs
# inside emu. The native limbo IS needed, for runt.h/sysmod.h and the
# Dis modules compiled into the image.
#
# Skips cleanly when the cross toolchain or QEMU is absent, so it is safe
# to run anywhere.
#
# Run from project root: ./tests/host/baremetal_test.sh [-v]
#

ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
VERBOSE=0

while getopts "v" opt; do
    case $opt in
        v) VERBOSE=1 ;;
        *) echo "Usage: $0 [-v]"; exit 1 ;;
    esac
done

if [[ -t 1 ]]; then
    RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'
    BOLD='\033[1m'; NC='\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; BOLD=''; NC=''
fi

PASSED=0; FAILED=0; SKIPPED=0

pass()  { echo -e "${GREEN}PASS${NC}: $1"; PASSED=$((PASSED+1)); return 0; }
fail()  { echo -e "${RED}FAIL${NC}: $1"; FAILED=$((FAILED+1)); return 0; }
skip()  { echo -e "${YELLOW}SKIP${NC}: $1"; SKIPPED=$((SKIPPED+1)); return 0; }
info()  { [[ "$VERBOSE" -eq 1 ]] && echo "  $1" || true; return 0; }

echo -e "${BOLD}Bare-metal AArch64 boot tests${NC}"
echo ""

#
# Toolchain discovery.
#
# There is no committed mkfile for this tree yet, on purpose: the only
# ELF-capable linker on a typical macOS dev box is the ld.lld bundled
# inside the rustup toolchain, and hardcoding that path into build rules
# would be wrong. So search the plausible locations instead of assuming.
#
find_lld() {
    local c
    for c in \
        "$(command -v ld.lld 2>/dev/null)" \
        "$HOME"/.rustup/toolchains/*/lib/rustlib/*/bin/gcc-ld/ld.lld \
        /opt/homebrew/opt/lld/bin/ld.lld \
        /usr/local/opt/lld/bin/ld.lld
    do
        [[ -n "$c" && -x "$c" ]] && { echo "$c"; return 0; }
    done
    return 1
}

find_objcopy() {
    local c
    for c in \
        "$(command -v llvm-objcopy 2>/dev/null)" \
        "$(command -v aarch64-elf-objcopy 2>/dev/null)" \
        /opt/homebrew/opt/llvm/bin/llvm-objcopy \
        /usr/local/opt/llvm/bin/llvm-objcopy
    do
        [[ -n "$c" && -x "$c" ]] && { echo "$c"; return 0; }
    done
    return 1
}

QEMU="$(command -v qemu-system-aarch64 2>/dev/null)"
# Every QEMU this harness talks to through QMP (or a socket chardev)
# listens on a Unix socket in a directory of this run's own, so neither
# another harness run on the host (a verifier beside a build, say) nor
# anything else can bind it first, or be connected to in its place and
# have its answer taken for this kernel's.  (TCP ports from a per-run
# base were chosen free and could be taken before QEMU bound them.)  A
# short path under /tmp: a Unix socket's path is held to ~104 bytes.
export QMPDIR="$(mktemp -d /tmp/qmp.XXXXXX)"

CC="$(command -v clang 2>/dev/null)"
LLD="$(find_lld)"
OBJCOPY="$(find_objcopy)"
AR="$(command -v llvm-ar 2>/dev/null || echo /opt/homebrew/opt/llvm/bin/llvm-ar)"

# The Limbo compiler, for generating runt.h/sysmod.h. Not fatal if
# absent: the files that need them simply will not be in the build.
LIMBO="$(command -v limbo 2>/dev/null)"
[[ -z "$LIMBO" && -x "$ROOT/MacOSX/arm64/bin/limbo" ]] && LIMBO="$ROOT/MacOSX/arm64/bin/limbo"
[[ -z "$LIMBO" && -x /Users/pdfinn/github.com/infernode-os/infernode/MacOSX/arm64/bin/limbo ]] \
    && LIMBO=/Users/pdfinn/github.com/infernode-os/infernode/MacOSX/arm64/bin/limbo

if [[ -z "$CC" || -z "$LLD" || -z "$OBJCOPY" ]]; then
    skip "AArch64 cross toolchain not available (need clang, ld.lld, llvm-objcopy)"
    echo ""
    echo "Passed: $PASSED  Failed: $FAILED  Skipped: $SKIPPED"
    exit 0
fi
# BAREMETAL_BUILD_ONLY builds the kernels and boots nothing, so it needs
# no QEMU: it is how the release job (.github/workflows/release.yml,
# raspberry-pi) makes the kernels for the card images on a runner that
# has none.
BUILDONLY="${BAREMETAL_BUILD_ONLY:-}"
if [[ -z "$QEMU" && -z "$BUILDONLY" ]]; then
    skip "qemu-system-aarch64 not installed"
    echo ""
    echo "Passed: $PASSED  Failed: $FAILED  Skipped: $SKIPPED"
    exit 0
fi
for mach in raspi3b; do
    [[ -n "$BUILDONLY" ]] && break
    if ! "$QEMU" -machine help 2>/dev/null | grep -q "^$mach"; then
        skip "this QEMU build has no $mach machine model"
        echo ""
        echo "Passed: $PASSED  Failed: $FAILED  Skipped: $SKIPPED"
        exit 0
    fi
done

info "cc:      $CC"
info "ld:      $LLD"
info "objcopy: $OBJCOPY"
info "qemu:    $QEMU"

# The build directory is normally a temporary that is removed on exit.
# That is right for a test run and wrong for a debugging session: when the
# kernel faults, the only way to turn the reported PCs back into symbols is
# the ELF that produced them, and it has just been deleted.
#
# BAREMETAL_BUILD_DIR keeps it. Setting it also suppresses the cleanup, so
# the per-image .elf files, the objects and cc.log survive for nm/objdump.
if [ -n "${BAREMETAL_BUILD_DIR:-}" ]; then
	BUILD="$BAREMETAL_BUILD_DIR"
	mkdir -p "$BUILD"
	info "build:   $BUILD (kept: BAREMETAL_BUILD_DIR)"
	trap 'rm -rf "$QMPDIR"' EXIT
else
	BUILD="$(mktemp -d)"
	trap 'rm -rf "$BUILD" "$QMPDIR"' EXIT
fi

# Inferno/arm64/include supplies u.h -- the same per-objtype type header
# upstream's native ports use, and the one os/port will expect.
# Inferno/arm64/include supplies u.h and lib9.h -- the per-objtype type
# headers upstream's native ports use, and the ones os/port will expect.
# include/ supplies kern.h, the kernel libc declarations libkern implements.
# libinterp needs FP; the kernel core must not have it.

# Build every source in the port, so a new file is picked up automatically
# rather than silently going untested.
build_kernel() {
    local outimg="$1" mainsrc="$2" extra="$3"
    local objs=() libobjs=() f o

    # Remove the previous image FIRST.
    #
    # Every failure path below is "return 1", and the caller reports it
    # as a failed build and carries on with the rest of the checks --
    # which boot $outimg. If a stale image is still sitting there, they
    # boot the LAST kernel that compiled, and every measurement after a
    # compile error describes code that was never built. That has now
    # produced confident wrong answers three times in this port, and it
    # is indistinguishable from the real thing while it is happening.
    #
    # Deleting it up front makes a failed build fail loudly instead.
    rm -f "$outimg" "${outimg%.img}.elf"

    # Extra defines for this image only. Used to build a JIT-off twin
    # of the same kernel: benchmarking a JIT against a DIFFERENT binary
    # proves nothing, so the ONLY difference must be -DCFLAG=0.
    # EXTRACFLAGS lets an experiment be built without editing this file.
    #
    # Measuring where the network's time goes means building variants --
    # collector off, a different buffer size -- loading each and timing
    # it. Editing the source for every one of those makes it easy to
    # leave a probe behind; a flag from the environment cannot be
    # committed by accident.
    # x28 is the per-core Mach pointer (see os/arm64/dat.h); nothing
    # linked into the kernel may allocate it, including libinterp and
    # the FP conversion helpers.
    local CFLAGS=("${CFLAGS[@]}" -ffixed-x28 $extra ${EXTRACFLAGS:-})
    local IFLAGS=("${IFLAGS[@]}" -ffixed-x28 $extra ${EXTRACFLAGS:-})


    # runt.h and sysmod.h are GENERATED by the Limbo compiler from
    # module/runt.m, exactly as libinterp's mkfile does it. They are the
    # C view of the Dis module interfaces -- the seam os/port/dis.c,
    # inferno.c and exception.c are written against. Generated rather
    # than committed so the C declarations cannot drift from the Limbo
    # definitions they describe.
    if [[ -n "$LIMBO" && -f "$ROOT/module/runt.m" ]]; then
        "$LIMBO" -a -I"$ROOT/module" "$ROOT/module/runt.m" > "$BUILD/runt.h" 2>>"$BUILD/cc.log" || return 1
        "$LIMBO" -t Sys -I"$ROOT/module" "$ROOT/module/runt.m" > "$BUILD/sysmod.h" 2>>"$BUILD/cc.log" || return 1

        # $Bench, the same way: the C view of module/bench.m, which is
        # the interface the standard Inferno benchmarking procedure is
        # written against. Generated rather than committed for the same
        # reason as runt.h -- so the C declarations cannot drift from
        # the Limbo definitions they describe.
        "$LIMBO" -a -I"$ROOT/module" "$ROOT/module/bench.m" > "$BUILD/bench.h" 2>>"$BUILD/cc.log" || return 1
        "$LIMBO" -t Bench -I"$ROOT/module" "$ROOT/module/bench.m" > "$BUILD/benchmod.h" 2>>"$BUILD/cc.log" || return 1

        # $Draw and $Tk, the two builtin modules a GUI is made of.
        #
        # Both are C implementations of a Limbo interface, and both need
        # the compiler's C view of that interface -- the same generated
        # header libinterp's own mkfile makes, by the same recipe. Draw
        # is the image and screen module every graphical Limbo program
        # loads; Tk is the widget set on top of it.
        "$LIMBO" -t Draw -I"$ROOT/module" "$ROOT/module/runt.m" > "$BUILD/drawmod.h" 2>>"$BUILD/cc.log" || return 1
        "$LIMBO" -t Tk -I"$ROOT/module" "$ROOT/module/runt.m" > "$BUILD/tkmod.h" 2>>"$BUILD/cc.log" || return 1

        # $I420 and $Bayer, the video pixel loops.
        "$LIMBO" -a -I"$ROOT/module" "$ROOT/libinterp/i420if.m" > "$BUILD/i420if.h" 2>>"$BUILD/cc.log" || return 1
        "$LIMBO" -t I420 -I"$ROOT/module" "$ROOT/libinterp/i420if.m" > "$BUILD/i420mod.h" 2>>"$BUILD/cc.log" || return 1
        "$LIMBO" -a -I"$ROOT/module" "$ROOT/libinterp/bayerif.m" > "$BUILD/bayerif.h" 2>>"$BUILD/cc.log" || return 1
        "$LIMBO" -t Bayer -I"$ROOT/module" "$ROOT/libinterp/bayerif.m" > "$BUILD/bayermod.h" 2>>"$BUILD/cc.log" || return 1

        # $Keyring's C view, and $IPints' -- the bignum module keyring's
        # public-key paths stand on. Same recipe as every other builtin.
        "$LIMBO" -t Keyring -I"$ROOT/module" "$ROOT/module/runt.m" > "$BUILD/keyringmod.h" 2>>"$BUILD/cc.log" || return 1
        "$LIMBO" -t IPints -I"$ROOT/module" "$ROOT/module/runt.m" > "$BUILD/ipintsmod.h" 2>>"$BUILD/cc.log" || return 1

        # $Math, which is not optional once there are clock hands to
        # draw: appl/wm/clock.b loads it for sin and cos, and a module
        # that fails to load is a window that never opens.
        "$LIMBO" -t Math -I"$ROOT/module" "$ROOT/module/runt.m" > "$BUILD/mathmod.h" 2>>"$BUILD/cc.log" || return 1
        # $Tensor, a network's arithmetic for vision(4) (#1086).
        "$LIMBO" -a -I"$ROOT/module" "$ROOT/libinterp/tensorif.m" > "$BUILD/tensorif.h" 2>>"$BUILD/cc.log" || return 1
        "$LIMBO" -t Tensor -I"$ROOT/module" "$ROOT/libinterp/tensorif.m" > "$BUILD/tensormod.h" 2>>"$BUILD/cc.log" || return 1
    fi


    # os/port and libkern: sources imported from upstream Inferno.
    #
    # Warnings are suppressed wholesale EXCEPT the two that mark Plan 9 C
    # dialect, which are escalated to errors. Those are not style nits:
    # an anonymous "Lock;" member declares nothing under clang, so the
    # next field silently lands at offset 0 and every lock operation
    # corrupts it. That is not hypothetical -- it destroyed xalloc's free
    # list and made xalloc return nil for every request. Catching it at
    # build time is the difference between a compile error and memory
    # corruption in an imported file nobody is reading closely.
    # The root filesystem, compiled into the kernel image.
    #
    # A native Inferno kernel has no storage driver at boot, so its root
    # filesystem IS its image. tools/mkrootfs.py stands in for
    # os/port/mkroot: it takes a manifest, compiles each file in as a
    # byte array, and emits the roottab/rootdata pair devroot.c serves
    # them from.
    #
    # The shell needs more than itself. sh.b's initialise() loads
    # Filepat, String, Bufio, Env and Arg and calls badmodule() -- which
    # is fatal -- on any that are missing, so all five have to be in the
    # image before there can be a prompt.
    if [[ -n "$LIMBO" && -f "$ROOT/os/init/osinit.b" ]]; then
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/osinit.dis" \
            "$ROOT/os/init/osinit.b" 2>>"$BUILD/cc.log" || return 1

        # The USB Ethernet class driver, which is a program rather than
        # kernel code -- see "Decision: device protocols live outside
        # the kernel, mechanism inside" in os/bcm2837/README.md. osinit
        # loads it by name once the bus walk has found something it
        # might drive.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/etherusb.dis" \
            "$ROOT/os/init/etherusb.b" 2>>"$BUILD/cc.log" || return 1

        # The HID keyboard, likewise a program: the boot protocol when
        # the keyboard has one, its report descriptor (through the Hid
        # library, /dis/lib/hid.dis) when it has not or is asked to.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/kbdusb.dis" \
            "$ROOT/os/init/kbdusb.b" 2>>"$BUILD/cc.log" || return 1

        # The HID boot mouse, for the same reason and by the same route.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/mouseusb.dis" \
            "$ROOT/os/init/mouseusb.b" 2>>"$BUILD/cc.log" || return 1

        # A USB disk (mass storage, bulk-only, SCSI): serves the disk as
        # /chan/usbdiskN and mounts its FAT on /n/usbN through dossrv.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/diskusb.dis" \
            "$ROOT/os/init/diskusb.b" 2>>"$BUILD/cc.log" || return 1

        # USB serial adapters (CDC-ACM, FTDI, CP210x) as eia(3) ports,
        # /dev/eiaU<n>.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/usbserial.dis" \
            "$ROOT/os/init/usbserial.b" 2>>"$BUILD/cc.log" || return 1

        # The touch panel's frames as pointer events. Under QEMU there is
        # no panel, so what gets exercised is the driver noticing that
        # and its decoder self-test.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/touch.dis" \
            "$ROOT/os/init/touch.b" 2>>"$BUILD/cc.log" || return 1

        # The end-to-end check for the graphics stack: load $Draw,
        # attach a display, draw a rectangle and read a pixel of it
        # back through the draw protocol's own read. It is a program
        # rather than a kernel self-test because that is the thing
        # being tested -- a Limbo program's view of the screen.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/drawtest.dis" \
            "$ROOT/os/init/drawtest.b" 2>>"$BUILD/cc.log" || return 1

        # The same, one layer up: build a widget through $Tk and check
        # that it drew. Tk->toplevel takes a Display rather than a
        # Wmcontext, so this runs without a window manager -- which is
        # what makes it a test of Tk rather than of everything above it.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/tktest.dis" \
            "$ROOT/os/init/tktest.b" 2>>"$BUILD/cc.log" || return 1

        # Isochronous USB transfers, timed against a USB audio device:
        # the one kind of transfer nothing else here exercises.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/isotest.dis" \
            "$ROOT/os/init/isotest.b" 2>>"$BUILD/cc.log" || return 1

        # The interface lock after an unanswerable IPv6 datagram (#721):
        # one datagram to a closed port over a loopback interface of its
        # own, then a "remove" with a watchdog on it. The remove returns
        # or the read lock was leaked by the unreachable reply.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/iplocktest.dis" \
            "$ROOT/os/init/iplocktest.b" 2>>"$BUILD/cc.log" || return 1

        # A nil dereference in JIT-compiled code: the program's
        # exception, not the machine's panic.
        "$LIMBO" -I"$ROOT/module" -o "$BUILD/niltest.dis" \
            "$ROOT/os/init/niltest.b" 2>>"$BUILD/cc.log" || return 1

        rootmanifest=(
            "/osinit.dis=$BUILD/osinit.dis"
            "/dis/etherusb.dis=$BUILD/etherusb.dis"
            "/dis/kbdusb.dis=$BUILD/kbdusb.dis"
            "/dis/mouseusb.dis=$BUILD/mouseusb.dis"
            # the HID report-descriptor library: kbdusb reads a keyboard's
            # reports by it when they are not the boot protocol's, and
            # osinit asks it whether an interface that names no boot
            # protocol is a keyboard
            "/dis/lib/hid.dis=$ROOT/dis/lib/hid.dis"
            # what a finger on a touch screen means (touchgest(2)): the
            # touch panel's driver and mouseusb's for a USB touchscreen
            # both load it, and may start before the card is read
            "/dis/lib/touchgest.dis=$ROOT/dis/lib/touchgest.dis"
            "/dis/diskusb.dis=$BUILD/diskusb.dis"
            "/dis/usbserial.dis=$BUILD/usbserial.dis"
            "/dis/touch.dis=$BUILD/touch.dis"
            "/dis/drawtest.dis=$BUILD/drawtest.dis"
            "/dis/tktest.dis=$BUILD/tktest.dis"
            "/dis/isotest.dis=$BUILD/isotest.dis"
            "/dis/iplocktest.dis=$BUILD/iplocktest.dis"
            "/dis/niltest.dis=$BUILD/niltest.dis"

            # The FAT filesystem, as a program. Imported from upstream
            # Inferno (appl/cmd/dossrv.b) -- MIT, the same provenance as
            # os/port and os/ip, and byte-identical to the copy in the
            # local hellaphone tree.
            "/dis/dossrv.dis=$ROOT/dis/dossrv.dis"
            # The gefs(4) file server, for a root on a disk (rootpath
            # "gefs part"): what the machine lives on must be reachable,
            # checkable and repairable from the recovery shell however
            # the card is, and must be the build that matches the disk.
            # Everything it loads is here already (arg, daytime, styx).
            "/dis/disk/gefs.dis=$ROOT/dis/disk/gefs.dis"
            # ...and, for a root that is an encrypted volume
            # (diskcrypt(4)), what gefs opens one with: it is opened
            # before the card's /dis is anybody's.
            "/dis/lib/diskcrypt.dis=$ROOT/dis/lib/diskcrypt.dis"
            "/dis/lib/keyslot.dis=$ROOT/dis/lib/keyslot.dis"
            "/dis/lib/random.dis=$ROOT/dis/lib/random.dis"
            "/dis/lib/twofa.dis=$ROOT/dis/lib/twofa.dis"
            "/dev="
            "/net="
            "/prog="
            "/usb="
            "/chan="
            "/env="
            # Empty, like /usr: mount points for the card's artwork and
            # for Acme's and Xenith's commands (win, adiff, Mail, ...,
            # each binds /acme/dis or /xenith/dis before /dis).
            # /dis, /lib and /fonts exist because files are compiled
            # into them; these have none, so they have to be declared or
            # init has nothing to bind the card's over.
            "/icons="
            "/acme="
            "/xenith="
            "/dis/sh.dis=$ROOT/dis/sh.dis"
            "/dis/lib/filepat.dis=$ROOT/dis/lib/filepat.dis"
            "/dis/lib/string.dis=$ROOT/dis/lib/string.dis"
            "/dis/lib/bufio.dis=$ROOT/dis/lib/bufio.dis"
            "/dis/lib/env.dis=$ROOT/dis/lib/env.dis"
            "/dis/lib/arg.dis=$ROOT/dis/lib/arg.dis"

            # The 9P message library: dossrv, mount and memfs speak it,
            # and dossrv is how the card gets mounted at all.
            # (styxservers and nametree were here for etherusb's 9P
            # data path and left with it.)
            "/dis/lib/styx.dis=$ROOT/dis/lib/styx.dis"

            # Where etherusb binds #l/ether0. #I is bound on /net with
            # MBEFORE rather than MREPL precisely so this survives in
            # the union: devip has no "ether0" of its own, and a bind
            # needs its target to exist.
            "/net/ether0="

            # Where a filesystem gets mounted. dossrv mounts itself at
            # /n/dos, and a mount needs its target to exist.
            "/n="
            "/n/dos="
            "/n/remote="
            # ...and where init mounts each root source again through a
            # read-only export: /dis, /lib and the rest of the system's
            # trees are bound from these, so no session writes them (FAT
            # has no owners for a file server to refuse by, and a server
            # that has knows only the user boot mounted it as)
            "/n/dos.ro="
            "/n/remote.ro="
            "/n/gefs.ro="
            # ...where auxi/rstyxd mounts a cpu(1) caller's namespace
            # (the listener boot-baremetal.sh starts when the card has
            # cpulisten; docs/REMOTE-DESKTOP.md)
            "/n/client="
            # ...and a gefs root's three: the file system, its adm tree,
            # every snapshot -- 9front's places for them
            "/n/gefs="
            "/n/gefs.adm="
            "/n/dump="
            # ...and where diskusb mounts a USB disk's FAT: one per disk
            "/n/usb0="
            "/n/usb1="
            "/n/usb2="
            "/n/usb3="

            # Mount points for the window system. mount(2) will not
            # create its target, so /mnt/wm has to exist before wm/wm
            # can put its namespace there -- and a missing directory
            # reads as "'/mnt' file does not exist", which looks like a
            # broken program rather than a root image that was never
            # given the directory.
            "/mnt="
            "/mnt/wm="
            "/mnt/ui="
            "/mnt/llm="
            "/mnt/msg="
            "/tool="
            # acme mounts its own file server at /mnt/acme, and mount(2)
            # does not create its target. Without this the mount failed
            # and fsysmount returned nil WITHOUT a message, so acme drew
            # its background, cleaned up and vanished with nothing on
            # the console to say why.
            "/mnt/acme="
            "/tmp="
            "/usr="

            # Somewhere to mount a file server, which is how a native
            # Inferno is actually meant to get its userspace: upstream's
            # own native roots (os/pc/pc, os/gum/gum) create /n/remote
            # for exactly this, and os/init/bootinit.b mounts it before
            # reading anything real. A mount needs its target to exist,
            # and the root filesystem is read-only, so it cannot be
            # made later.
            "/n/remote="

            # A few commands, so the shell has something to run. Each
            # is a Dis module the shell loads by name out of $path, and
            # ls pulls in Readdir and Daytime on top of what sh already
            # needs.
            "/dis/echo.dis=$ROOT/dis/echo.dis"
            "/dis/cat.dis=$ROOT/dis/cat.dis"
            # read, for taking a bounded number of bytes off a serial
            # port: cat would wait for an EOF a UART never sends.
            "/dis/read.dis=$ROOT/dis/read.dis"
            # rngdump, the hardware generator's bytes for SP 800-90B's
            # assessment (docs/ENTROPY-ASSESSMENT.md; rngassess boots).
            "/dis/rngdump.dis=$ROOT/dis/rngdump.dis"
            # rm, for removing a file through dossrv and looking at
            # what it left on the card afterwards.
            "/dis/rm.dis=$ROOT/dis/rm.dis"
            "/dis/pwd.dis=$ROOT/dis/pwd.dis"
            "/dis/ls.dis=$ROOT/dis/ls.dis"
            "/dis/lib/readdir.dis=$ROOT/dis/lib/readdir.dis"
            "/dis/lib/daytime.dis=$ROOT/dis/lib/daytime.dis"
            "/dis/lib/workdir.dis=$ROOT/dis/lib/workdir.dis"

            # sh's loadable builtins. Inferno's shell keeps if/while/for
            # and friends in modules under BUILTINPATH (/dis/sh) rather
            # than in sh.dis itself, so a shell without them can run
            # commands and pipelines but has no control flow at all --
            # "for(i in 1 2 3)" fails looking for ./for.
            "/dis/sh/std.dis=$ROOT/dis/sh/std.dis"
            "/dis/sh/expr.dis=$ROOT/dis/sh/expr.dis"
            "/dis/sh/string.dis=$ROOT/dis/sh/string.dis"

            # The login profile. sh reads it only with -l, which is what
            # osinit passes; it is what runs "load std", so without it
            # the shell has no control flow.
            "/lib/sh/profile=$ROOT/lib/sh/profile"

            # Enough commands to use the machine.
            #
            # Every one of these is a Dis module loaded by name out of
            # $path, and $path already defaults to (/dis .) -- so a
            # missing command does not report itself as missing. It
            # reports the LAST path tried: "'./date' file does not
            # exist", which reads like a broken shell rather than an
            # image that was never given a date command.
            #
            # cd is among them deliberately. It is NOT a shell builtin
            # in Inferno -- the builtins are the control-flow words in
            # /dis/sh/std.dis -- so "cd" with no /dis/cd.dis is exactly
            # as absent as any other command.
            "/dis/cd.dis=$ROOT/dis/cd.dis"
            "/dis/date.dis=$ROOT/dis/date.dis"
            "/dis/ps.dis=$ROOT/dis/ps.dis"
            "/dis/ns.dis=$ROOT/dis/ns.dis"
            "/dis/bind.dis=$ROOT/dis/bind.dis"
            "/dis/mount.dis=$ROOT/dis/mount.dis"
            # a TCP client for the network-console interface check
            "/dis/dial.dis=$ROOT/dis/dial.dis"
            # bt9p and what it loads, to bring up a controller through #H
            # (section 3b: a fake one on QEMU's PL011)
            "/dis/bt9p.dis=$ROOT/dis/bt9p.dis"
            "/dis/lib/bthci.dis=$ROOT/dis/lib/bthci.dis"
            "/dis/lib/att.dis=$ROOT/dis/lib/att.dis"
            "/dis/lib/audit.dis=$ROOT/dis/lib/audit.dis"
            "/dis/lib/rfcomm.dis=$ROOT/dis/lib/rfcomm.dis"
            "/dis/lib/sdp.dis=$ROOT/dis/lib/sdp.dis"
            "/dis/lib/smp.dis=$ROOT/dis/lib/smp.dis"
            "/dis/lib/l2cap.dis=$ROOT/dis/lib/l2cap.dis"

            # An authenticated 9P connection, both ends on this kernel:
            # listen serves export / after Keyring->auth, mount takes it
            # after the same handshake on the client side. The
            # certificate is the tree's test one (tests/test-cross-host.sh
            # uses it too); every Limbo builtin here runs on a 16KB kernel
            # stack, which the handshake's ML-KEM material used to overrun
            # (#725).
            "/dis/listen.dis=$ROOT/dis/listen.dis"
            "/dis/export.dis=$ROOT/dis/export.dis"
            # ...and cpu(1), both ends: the listener boot-baremetal.sh
            # starts when the card has cpulisten, checked below
            "/dis/cpu.dis=$ROOT/dis/cpu.dis"
            "/dis/lib/lenddev.dis=$ROOT/dis/lib/lenddev.dis"
            "/dis/lib/memfs.dis=$ROOT/dis/lib/memfs.dis"
            "/dis/auxi/rstyxd.dis=$ROOT/dis/auxi/rstyxd.dis"
            "/dis/auxi/cpuslave.dis=$ROOT/dis/auxi/cpuslave.dis"
            "/dis/lib/ssl.dis=$ROOT/dis/lib/ssl.dis"
            "/usr/inferno/keyring/default=$ROOT/usr/inferno/keyring/default"
            # unmount is how a namespace is narrowed -- boot-baremetal.sh
            # takes the card and the pins out of the desktop's /dev with
            # it -- and a recovery shell that can bind but not unbind is
            # half a tool.
            "/dis/unmount.dis=$ROOT/dis/unmount.dis"
            # ftest is what boot-baremetal.sh's fail-closed check asks
            # whether the card and the pins are still there with, and
            # the namespace session below types that check verbatim.
            "/dis/ftest.dis=$ROOT/dis/ftest.dis"
            "/dis/mkdir.dis=$ROOT/dis/mkdir.dis"
            "/dis/rm.dis=$ROOT/dis/rm.dis"
            "/dis/cp.dis=$ROOT/dis/cp.dis"
            "/dis/mv.dis=$ROOT/dis/mv.dis"
            "/dis/wc.dis=$ROOT/dis/wc.dis"
            "/dis/sleep.dis=$ROOT/dis/sleep.dis"
            "/dis/tail.dis=$ROOT/dis/tail.dis"
            "/dis/sort.dis=$ROOT/dis/sort.dis"
            "/dis/grep.dis=$ROOT/dis/grep.dis"
            "/dis/basename.dis=$ROOT/dis/basename.dis"
            "/dis/du.dis=$ROOT/dis/du.dis"
            "/dis/kill.dis=$ROOT/dis/kill.dis"

            # What those commands load in turn. Resolved from each
            # source's "load X X->PATH" against the PATH constants in
            # module/*.m, not guessed: a command whose library is absent
            # does not fail to be found, it fails to LOAD, which is a
            # different and more confusing error.
            "/dis/lib/auth.dis=$ROOT/dis/lib/auth.dis"
            "/dis/lib/factotum.dis=$ROOT/dis/lib/factotum.dis"
            "/dis/lib/names.dis=$ROOT/dis/lib/names.dis"
            "/dis/lib/regex.dis=$ROOT/dis/lib/regex.dis"
            "/dis/lib/styxpersist.dis=$ROOT/dis/lib/styxpersist.dis"

            #
            # What is NOT in the image: the desktop.
            #
            # wm/wm, the clock, colors, the shell window, acme and the
            # fourteen libraries only they used were compiled in on 27
            # and 28 August, when the kernel could not yet read the card
            # and the image was the only place a program could come
            # from. The card has carried the whole of /dis since 2
            # September, init unions it over the root, and the desktop
            # has been started from it ever since; nothing at boot and
            # no test in this file ever ran the compiled-in copies. They
            # stayed, 389 KB of them, and did harm: the kernel's root is
            # first in that union, so its clock.dis was the one that ran
            # whatever was on the card, and every name the two shared
            # was listed twice (#655).
            #
            # The rule: the image holds what it takes to reach the card
            # and to have a usable console if the card is bad -- init,
            # the FAT server, the USB and Ethernet drivers, the shell and
            # the file utilities -- and what this harness runs. A program
            # that is only ever wanted once the machine is up belongs on
            # the card. Which libraries can go with a program is not a
            # guess: it is the closure of the /dis paths in the compiled
            # files that STAY, and a library outside it is removable.
            #
            "/dis/lib/string.dis=$ROOT/dis/lib/string.dis"

            "/dis/lib/styx.dis=$ROOT/dis/lib/styx.dis"
            "/dis/lib/daytime.dis=$ROOT/dis/lib/daytime.dis"
            "/dis/lib/arg.dis=$ROOT/dis/lib/arg.dis"
            "/dis/lib/bufio.dis=$ROOT/dis/lib/bufio.dis"
            "/dis/lib/env.dis=$ROOT/dis/lib/env.dis"

            # A writable /tmp, which the compiled-in root cannot be: the whole image is read-only, so anything
            # that opens a temporary file fails with a permission
            # error that reads like a bug in the program.
            "/dis/memfs.dis=$ROOT/dis/memfs.dis"
            # mntgen generates mount points under /mnt on reference (#713);
            # styxservers and nametree are what it is written on.
            "/dis/mntgen.dis=$ROOT/dis/mntgen.dis"
            "/dis/lib/styxservers.dis=$ROOT/dis/lib/styxservers.dis"
            "/dis/lib/nametree.dis=$ROOT/dis/lib/nametree.dis"
            "/dis/lib/styxlib.dis=$ROOT/dis/lib/styxlib.dis"
            # the exception handler's search, as a Limbo test run in the
            # kernel's own interpreter (#635: a 32-bit NOPC against a
            # 64-bit sentinel resumed Progs at prog - 1 for four days)
            "/dis/lib/testing.dis=$ROOT/dis/lib/testing.dis"
            "/dis/tests/exception_test.dis=$ROOT/dis/tests/exception_test.dis"
            # formats and parses reals in the kernel's own VM (os/port/printfp.c)
            "/dis/tests/fltfmt_test.dis=$ROOT/dis/tests/fltfmt_test.dis"
            # NaN and infinity in the kernel's own VM (libkernfp/nan.c)
            "/dis/tests/nan_test.dis=$ROOT/dis/tests/nan_test.dis"
            # AES-GCM, AES-CBC and SHA-256 against answers made elsewhere, in
            # the kernel's libsec (the ARMv8 instructions where the core has them)
            "/dis/tests/libsec_kat_test.dis=$ROOT/dis/tests/libsec_kat_test.dis"
            # 150 threads blocked in sys->sleep at once -- 150 concurrent
            # kprocs (os/port/dis.c release()) -- proves conf.nproc holds
            # more than the 100 that hung the board under a real GUI
            # session with a theme switch.
            "/dis/procstorm.dis=$ROOT/dis/procstorm.dis"
        )
        # A font, so acme has something to draw with.
        #
        # acme opens the login profile's acme-font, /fonts/combined/go.14.font,
        # and there was no /fonts at all in the image, which is why it drew a
        # background and vanished -- the missing /mnt/acme fixed earlier was
        # real but was not the whole of it.
        #
        # The stock file references dozens of subfonts out of the 10646
        # set and pulling all of those in would cost far more than the
        # rest of the image. Latin-1 is what a shell session and a
        # source file need, and Go.14.0000 covers exactly that in
        # 26KB, so the font file is trimmed here to the one line that
        # names it rather than checking a second copy into the tree.
        printf '18\t14\n0x0000\t0x00FF\t../go/Go/Go.14.0000\n' > "$BUILD/go.14.font"
        rootmanifest+=(
            "/fonts/combined/go.14.font=$BUILD/go.14.font"
            "/fonts/go/Go/Go.14.0000=$ROOT/fonts/go/Go/Go.14.0000"
        )

        # BAREMETAL_EXTRA_ROOT: more files for the root, as
        # "/path/in/root=/host/file" words, for an experiment's own
        # programs kept outside this tree.
        for x in ${BAREMETAL_EXTRA_ROOT:-}; do
            rootmanifest+=("$x")
        done

        python3 "$ROOT/tools/mkrootfs.py" "$BUILD/rootfs.c" \
            "${rootmanifest[@]}" 2>>"$BUILD/cc.log" || return 1
        "$CC" "${CFLAGS[@]}" -I"$BUILD" -Wno-everything \
            -c "$BUILD/rootfs.c" -o "$BUILD/rootfs.o" 2>>"$BUILD/cc.log" || return 1
        objs+=("$BUILD/rootfs.o")
    fi

    # serialboot, carried INSIDE the kernel.
    #
    # The kernel offers the loader back at the start of every boot, so
    # that a kernel installed as the boot file is still reachable when
    # it does not work -- see os/bcm2837/recover.c for why that matters
    # and how the handover is done. Generated from the same
    # serialboot.img that gets written to the card, so the copy the
    # kernel carries and the copy on the card cannot drift apart.
    if [[ -f "$BUILD/serialboot.img" ]]; then
        python3 - "$BUILD/serialboot.img" "$BUILD/serialbootimg.c" <<'SBEOF'
import sys
data = open(sys.argv[1], "rb").read()
with open(sys.argv[2], "w") as f:
    f.write("/* generated from serialboot.img -- do not edit */\n")
    f.write("typedef unsigned char uchar;\n")
    f.write("uchar serialbootimg[] = {\n")
    for i in range(0, len(data), 16):
        f.write("\t" + ",".join("0x%02x" % b for b in data[i:i+16]) + ",\n")
    f.write("};\n")
    f.write("int nserialbootimg = %d;\n" % len(data))
SBEOF
        "$CC" "${CFLAGS[@]}" -c "$BUILD/serialbootimg.c" \
            -o "$BUILD/serialbootimg.o" 2>>"$BUILD/cc.log" || return 1
        objs+=("$BUILD/serialbootimg.o")
    fi

    # errstr.h is GENERATED from os/port/error.h, exactly as upstream's
    # os/port/portmkfile does it: the sed rewrites each
    # "extern char Efoo[]; /* text */" declaration into
    # 'char Efoo[] = "text";'. Generating rather than committing it
    # keeps error.h the single place an error string is written, so a
    # declaration and its text cannot drift apart.
    sed 's/extern //;s,;.*/\* , = ",;s, \*/,";,' \
        < "$ROOT/os/port/error.h" > "$BUILD/errstr.h" || return 1


    # NB: object names keep the source extension. A port with both
    # arch.S and arch.c would otherwise produce arch.o twice, and the
    # duplicate would be linked twice rather than diagnosed.
    # os/arm64 holds everything an AArch64 board shares -- the boot stub,
    # vectors, trap decoding, spl, the Dis-level probes and kmain itself.
    # $SRC holds only what is genuinely machine-specific. Both are globbed
    # so a new file in either is picked up rather than silently untested.
    # $SHARED is a directory of drivers a family of boards has in common
    # -- os/bcm, for the Raspberry Pis: the same silicon blocks at
    # addresses and interrupt numbers each board's io.h supplies. It is
    # upstream's arrangement (os/sa1110 beside os/ipaq1110 and
    # os/cerf1110), and it is compiled per board, with -I"$SRC" first, so
    # that "io.h" in a shared driver is the board's. $SHAREDSKIP names
    # files of it a board does not want.
    local sharedsrc=()
    if [[ -n "${SHARED:-}" ]]; then
        for f in "$SHARED"/*.S "$SHARED"/*.c; do
            [[ -e "$f" ]] || continue
            case " ${SHAREDSKIP:-} " in *" $(basename "$f") "*) continue;; esac
            sharedsrc+=("$f")
        done
    fi
    # os/fb is the framebuffer console and the draw screen, which every
    # board with a linear framebuffer shares, of either architecture.
    for f in "$ROOT"/os/arm64/*.S "$ROOT"/os/arm64/*.c "$ROOT"/os/fb/*.c "${sharedsrc[@]}" "$SRC"/*.S "$SRC"/*.c; do
        # os/arm64 holds two drivers that are the architecture's but not
        # every board's: gic.c (GICv2) and clockgt.c (the generic timer
        # through a GIC). A board with an interrupt controller of its
        # own names them in $ARCHSKIP.
        if [[ "$f" == "$ROOT"/os/arm64/* ]]; then
            case " ${ARCHSKIP:-} " in *" $(basename "$f") "*) continue;; esac
        fi
        # serialboot is a separate program that happens to live in this
        # directory: it is the bootloader that fetches this kernel, has
        # a _start of its own, and must not be linked into it.
        case "$(basename "$f")" in serialboot.*) continue;; esac
        [[ -e "$f" ]] || continue
        # main.c may be substituted for a fault-injecting variant
        [[ "$(basename "$f")" == "main.c" && -n "$mainsrc" ]] && continue
        o="$BUILD/$(basename "$f").o"
        "$CC" "${CFLAGS[@]}" -I"$BUILD" -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        objs+=("$o")
    done

    if [[ -n "$mainsrc" ]]; then
        o="$BUILD/main-variant.o"
        "$CC" "${CFLAGS[@]}" -I"$BUILD" -c "$mainsrc" -o "$o" 2>>"$BUILD/cc.log" || return 1
        objs+=("$o")
    fi

    for f in "$ROOT"/os/port/*.c; do
        # A board says which of os/port it has no hardware for. devaudio.c
        # is the portable half of /dev/audio and calls a dozen functions
        # the board's half supplies; a machine with no audio device has
        # no such half, and the alternative to leaving the file out is a
        # file of stubs that exist to satisfy a linker.
        case " ${PORTSKIP:-} " in *" $(basename "$f") "*) continue;; esac
        #
        #
        # exportfs.c IS built again. It was held out because the window
        # manager corrupted the namespace within seconds of starting
        # with it linked, ending in a lock loop inside walk() on a
        # structure whose lock was never held. That is the signature of
        # a Chan used after it was freed, and the cause of that was
        # found afterwards and fixed: namec's Chan* was not volatile
        # across its waserror handler, so every failed namec released
        # one reference too many (see os/port/chan.c). Re-enabled to
        # find out whether anything of its own is still wrong.
        #
        [[ -e "$f" ]] || continue
        o="$BUILD/osport-$(basename "$f").o"
        # devprog.c formats Dis values -- reading /prog/N/heap prints a
        # REAL with %g -- so it needs FP, like libinterp and for the
        # same reason. Everything else in os/port keeps
        # -mgeneral-regs-only so no interrupt path can dirty FP state.
        # printfp.c holds snprint and sprint, through which Limbo formats
        # a REAL: a double passed to a variadic function is in a vector
        # register, and only an FP build spills those for va_arg. It is
        # built -mno-implicit-float as well, so that spill is ALL it does
        # with them: without it clang copies the va_list through q0/q1,
        # a write to FP state that would be wrong under an interrupt.
        if [[ "$(basename "$f")" == "printfp.c" ]]; then
            "$CC" "${IFLAGS[@]}" -mno-implicit-float -I"$BUILD" -Wno-everything \
                 -Werror=missing-declarations -Werror=incompatible-pointer-types -Werror=implicit-function-declaration \
                 -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
            objs+=("$o")
            continue
        fi
        if [[ "$(basename "$f")" == "devprog.c" ]]; then
            "$CC" "${IFLAGS[@]}" -I"$BUILD" -Wno-everything \
                 -Werror=missing-declarations -Werror=incompatible-pointer-types -Werror=implicit-function-declaration \
                 -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
            objs+=("$o")
            continue
        fi
        "$CC" "${CFLAGS[@]}" -I"$BUILD" -Wno-everything \
             -Werror=missing-declarations -Werror=incompatible-pointer-types -Werror=implicit-function-declaration \
             -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        objs+=("$o")
    done

    # os/ip -- the TCP/IP stack.
    #
    # Same treatment as os/port: warnings suppressed wholesale EXCEPT
    # the two that mark the Plan 9 C dialect, which are errors. That
    # escalation is not pedantry here -- it is what located all 167
    # call sites where an anonymous lock member was being passed as its
    # containing struct, each of which would otherwise have locked
    # whatever field happened to sit at offset 0.
    for f in "$ROOT"/os/ip/*.c; do
        [[ -e "$f" ]] || continue
        o="$BUILD/osip-$(basename "$f").o"
        "$CC" "${CFLAGS[@]}" -I"$ROOT/os/ip" -I"$BUILD" -Wno-everything \
             -Werror=missing-declarations -Werror=incompatible-pointer-types -Werror=implicit-function-declaration \
             -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        objs+=("$o")
    done

    # libmemdraw and libmemlayer -- the drawing engine.
    #
    # Already in this tree, built for the hosted emulator; devdraw needs
    # them linked into the KERNEL instead. Compiled with FP like
    # libinterp: memdraw itself is integer work, but it is reached from
    # the same call paths and the separation is not worth a second set
    # of flags to discover the hard way.
    # The file list comes from each library's own mkfile, not from a
    # glob: libmemdraw/drawtest.c is a test PROGRAM that happens to live
    # beside the library, and globbing pulled it in and failed to
    # compile it.
    #
    # iprint.c is dropped as well. It is the library's own stand-in for
    # a kernel facility, and in a kernel that facility already exists --
    # linking both is a duplicate symbol.
    #
    # read.c, write.c, cread.c and openmemsubfont.c go the same way.
    # They read and write images through open/read/write on FILES, which
    # a kernel does not have -- the kernel serves images over the draw
    # protocol rather than loading them from a path. Their absence is
    # what the undefined open/readn/write were telling us.
    #
    # libdraw comes whole, and that is a change from when this kernel
    # only served the draw protocol. It is the CLIENT side -- Display,
    # Image, Font, allocwindow, string drawing -- and $Draw, the builtin
    # module a graphical Limbo program loads, is written against exactly
    # that API. So the kernel is now both ends: devdraw serves the
    # protocol and libdraw speaks it back over /dev/draw.
    #
    # It used to be four files, because memdraw alone needs only the
    # rectangle arithmetic (Rect, rectclip, rectXrect, rectinrect,
    # bytesperline) and the channel descriptors (chantostr, chantodepth).
    for f in "$ROOT"/libmemdraw/{aa,aapath,arc,cmap,defont,ellipse,fillpoly,icossin,icossin2,line,poly,string,subfont,warp,alloc,cload,draw,load,unload}.c \
             "$ROOT"/libmemlayer/*.c \
             "$ROOT"/libdraw/*.c; do
        # test.c is a PROGRAM, not part of the library -- it has its
        # own main(). mkfont.c is a font-building tool for the host.
        # readcolmap.c reads a colour-map FILE through libbio, which a
        # kernel does not have -- and a 32-bit direct-colour screen has
        # no colour map to read into in the first place.
        case "$(basename "$f")" in test.c|mkfont.c|readcolmap.c) continue;; esac
        [[ -e "$f" ]] || continue
        o="$BUILD/draw-$(basename "$(dirname "$f")")-$(basename "$f").o"
        "$CC" "${IFLAGS[@]}" -I"$ROOT/libmemdraw" -I"$BUILD" -Wno-everything \
             -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        #
        # Into the ARCHIVE, not the object list -- for the same reason
        # libkern is an archive, and it is load-bearing here too.
        #
        # libinterp/draw.c deliberately REPLACES four of libdraw's
        # functions: freesubfont, subfontname, lookupsubfont and
        # installsubfont. $Draw keeps subfonts on the Dis heap so the
        # collector can see them, where libdraw keeps them in a static
        # cache it frees itself. Linking both unconditionally is four
        # duplicate symbols and a failed link.
        #
        # An archive member is extracted only if it resolves something
        # still undefined, so draw.c's definitions are found first and
        # libdraw's are never pulled in -- which is exactly how the
        # emulator's build behaves, since it links libdraw.a.
        #
        libobjs+=("$o")
    done

    # libmath -- fdlibm, for $Math.
    #
    # The module is thin: libinterp/math.c is mostly argument shuffling
    # in front of the real implementations, which are Sun's fdlibm.
    # Without them $Math links against nothing and every transcendental
    # is an undefined symbol.
    #
    # FPcontrol-Inferno.c is the one FPcontrol of eighteen: they are per
    # HOST, and this kernel is not hosted -- it IS Inferno. The others
    # are for the emulator on Linux, macOS, Windows and so on, and each
    # defines the same three functions, so linking more than one is a
    # duplicate symbol.
    #
    # libmath/pow10.c is NOT built. It defines ipow10 as pow(10., n)
    # and includes <math.h>, which a kernel does not have. libkernfp
    # already carries an exact table of powers of ten for atof, so
    # ipow10 is defined there instead, over that table.
    #
    # Into the archive, like libtk: a kernel whose Limbo never loads
    # $Math extracts none of it.
    for f in "$ROOT"/libmath/fdlibm/*.c "$ROOT"/libmath/dtoa.c \
             "$ROOT"/libmath/fdim.c "$ROOT"/libmath/g_fmt.c \
             "$ROOT"/libmath/gfltconv.c "$ROOT"/libmath/blas.c \
             "$ROOT"/libmath/gemm.c "$ROOT"/libmath/FPcontrol-Inferno.c; do
        [[ -e "$f" ]] || continue
        o="$BUILD/libmath-$(basename "$f").o"
        "$CC" "${IFLAGS[@]}" -I"$ROOT/libmath/fdlibm" -I"$BUILD" -Wno-everything \
             -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        libobjs+=("$o")
    done

    # libtk -- the widget set.
    #
    # Also an archive member set, and for a stronger reason than
    # libdraw's: nothing in a kernel that never starts a window system
    # references any of it, so on a build where tkmodinit() is not
    # called none of these thirty-seven files is extracted at all and
    # the whole widget set costs nothing.
    #
    # It sits on top of $Draw rather than beside it: Tk draws through
    # the same Display and Image a Limbo program uses, which is why it
    # could not be built until libdraw was linked whole.
    for f in "$ROOT"/libtk/*.c; do
        [[ -e "$f" ]] || continue
        o="$BUILD/libtk-$(basename "$f").o"
        "$CC" "${IFLAGS[@]}" -I"$ROOT/libmemdraw" -I"$BUILD" -Wno-everything \
             -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        libobjs+=("$o")
    done

    # libinterp -- the Dis VM.
    #
    # Compiled WITHOUT -mgeneral-regs-only, unlike everything else here.
    # That is not an oversight: Dis has a floating point type, so the
    # interpreter genuinely needs FP/SIMD and will not build without it.
    # The kernel core keeps the restriction so no interrupt path can
    # dirty FP state that is not being saved -- which means procsave()
    # has to start saving it before Dis code actually runs.
    #
    # EXACTLY ONE code generator may be linked. libinterp ships ten
    # comp-*.c files and each defines compile(), preamble() and comvec;
    # they are pulled from an archive, so the linker silently takes the
    # first that resolves the symbol and never reports the other nine.
    #
    # That is not hypothetical. Excluding only comp-amd64.c left
    # comp-386.c and comp-68020.c in the build, and the first time
    # cflag was set above zero the kernel compiled a Dis module with a
    # 68020 code generator and branched into it. It was harmless before
    # only because cflag was 0 and nothing ever called compile().
    #
    # comp-arm64.c IS built: -DINFERNO_NATIVE selects its bare-metal
    # arms, which take executable memory from malloc (this kernel maps
    # all RAM without PXN/UXN) and flush the icache with cacheiflush.
    #
    # Also excluded:
    # the optional modules draw/gpu/crypt/ipint/math/i420, each of which
    # needs its own limbo-generated header. A minimal kernel needs only
    # the sys module.
    for f in "$ROOT"/libinterp/*.c; do
        [[ -e "$f" ]] || continue
        case "$(basename "$f")" in
        comp-arm64.c) ;;			# the one we want
        comp-*.c) continue;;			# every other code generator
        gpu.c) continue;;
        # ipint.c stays: keyring's public-key paths stand on IPint_*.
        esac
        o="$BUILD/libinterp-$(basename "$f").o"
        "$CC" "${IFLAGS[@]}" -I"$BUILD" -Wno-everything -Werror=incompatible-function-pointer-types -Werror=incompatible-pointer-types -Wno-error=incompatible-pointer-types-discards-qualifiers -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        libobjs+=("$o")
    done

    # The crypto stack $Keyring stands on: bignums, ciphers and digests,
    # and the key I/O helpers. All portable integer C -- the same files
    # the hosted emulator links -- so they take the kernel's own flags,
    # general-regs included. "os.h" is libmp's three-line shim (lib9.h,
    # truerand, nsec; the kernel provides both), reached by putting
    # libmp on the include path for all three. Members land in the
    # archive, so nothing is paid for until keyringmodinit() pulls it.
    for f in "$ROOT"/libmp/*.c "$ROOT"/libsec/*.c "$ROOT"/libkeyring/*.c; do
        [[ -e "$f" ]] || continue
        case "$(basename "$f")" in
        prng.c) continue;;		# host entropy (getentropy/urandom); the kernel's own random.c stands in
        esac
        o="$BUILD/crypto-$(basename "$f").o"
        case "$(basename "$f")" in
        aesarm64.c|ghasharm64.c|sha256arm64.c)
            # The ARMv8 instructions (AES, PMULL, SHA-256): built with
            # NEON, as libinterp is, and used only where
            # ID_AA64ISAR0_EL1 says the core has them (a Pi 5; not a
            # Pi 3 or 4). Only processes call them -- devssl, Keyring,
            # the generator -- and procsave keeps a process's FP/SIMD
            # registers across every switch; no interrupt path reaches
            # them, and interrupts are built general-regs-only.
            "$CC" "${IFLAGS[@]}" -I"$ROOT/libmp" -I"$ROOT/libsec" -I"$BUILD" -Wno-everything \
                 -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
            libobjs+=("$o")
            continue;;
        esac
        # INFERNO_NATIVE: each core sets PSTATE.DIT for good at start (include/dit.h)
        "$CC" "${CFLAGS[@]}" -DINFERNO_NATIVE -I"$ROOT/libmp" -I"$ROOT/libsec" -I"$BUILD" -Wno-everything              -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        libobjs+=("$o")
    done

    # charstod and pow10 need hardware FP, so they are built with the
    # libinterp flags rather than the kernel's. libinterp's string and
    # float conversion needs them.
    for f in "$ROOT"/libkernfp/*.c; do
        [[ -e "$f" ]] || continue
        o="$BUILD/libkernfp-$(basename "$f").o"
        "$CC" "${IFLAGS[@]}" -I"$BUILD" -Wno-everything -Werror=incompatible-function-pointer-types -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        libobjs+=("$o")
    done

    # libkern is built as an ARCHIVE, not a list of objects.
    #
    # That is not a packaging preference: os/port/devcons.c defines
    # snprint and sprint itself, and libkern defines them too. Linking
    # every libkern object unconditionally makes those duplicate
    # symbols. An archive member is only pulled in if it resolves
    # something still undefined, so devcons.c's definitions win and
    # libkern's are simply never extracted -- which is exactly how
    # upstream's build behaves, since it links libkern.a.
    #
    # Warnings are not escalated here
    # -- these are imported upstream sources being ported, and the port is
    # tracked deliberately rather than by drowning the build in noise.
    for f in "$ROOT"/libkern/*.c; do
        [[ -e "$f" ]] || continue
        o="$BUILD/libkern-$(basename "$f").o"
        "$CC" "${CFLAGS[@]}" -I"$BUILD" -Wno-everything \
             -Werror=missing-declarations -Werror=incompatible-pointer-types -Werror=implicit-function-declaration \
             -c "$f" -o "$o" 2>>"$BUILD/cc.log" || return 1
        libobjs+=("$o")
    done
    # Delete the archive first. "ar r" REPLACES and ADDS members, but it
    # never removes one, so an object dropped from the build stays in
    # libkern.a forever and keeps satisfying the symbol it defines.
    #
    # That cost real time: libinterp ships ten comp-*.c code generators
    # and each defines compile(). After narrowing the build to
    # comp-arm64.c, the kernel still compiled Dis modules with the
    # 68020 generator, because its object from a previous run was still
    # in the archive and the linker took the first match.
    rm -f "$BUILD/libkern.a"
    "$AR" rcs "$BUILD/libkern.a" "${libobjs[@]}" 2>>"$BUILD/cc.log" || return 1

    # The ELF is named after the image it produces, NOT a shared k.elf.
    #
    # build_kernel runs twice -- once for the real kernel and once for the
    # fault-injection kernel -- so a fixed name means the second link
    # overwrites the first, and the ELF left on disk belongs to whichever
    # ran last. Every symbol then resolves against the wrong binary.
    #
    # That is not a theoretical tidiness point. Debugging a pool
    # corruption, "alloc:D2B (from 85218/a57b8)" resolved into cmount and
    # cvtup, at a nop and an FP load -- addresses that cannot be return
    # addresses at all. getcallerpc was blamed and rewritten before the
    # actual cause turned up: the ELF being read was the fault kernel's,
    # while the addresses came from the real one.
    local kelf="${outimg%.img}.elf"
    "$LLD" -T "$SRC/kernel.ld" "${objs[@]}" "$BUILD/libkern.a" -o "$kelf" 2>>"$BUILD/cc.log" || return 1
    "$OBJCOPY" -O binary "$kelf" "$outimg" 2>>"$BUILD/cc.log" || return 1
    return 0
}

# Boot an image and capture the serial output. The kernel never exits, so
# it must be killed; partial output is what we want.
# The optional third argument is a kernel command line, handed to QEMU
# as -append, which its firmware model returns for the GET_COMMAND_LINE
# property tag exactly as the Pi's firmware returns cmdline.txt. It is
# a separate argument rather than part of $QEMUARGS because that string
# is split on spaces and a command line has spaces in it.
#
# The optional fourth argument is a string that ends the boot as soon as
# the console prints it; the seconds are then a ceiling, not a duration.
# A check that needs output printed late in the boot should name the
# line it is waiting for: a fixed number of seconds is a guess about how
# fast the runner is, and a slow runner loses the guess (#760's run gave
# the JIT-off kernel 12 s; its interpreter was twice as slow as usual and
# the last two opcode classes had not printed yet).
#
# Two -serial arguments, everywhere a QEMU is started here. raspi3b
# hands the first to the PL011 (uart0) and the second to the AUX
# mini-UART (uart1) -- hw/arm/bcm2835_peripherals.c, serial_hd(0) and
# serial_hd(1). The console is on the mini-UART, as on a Pi 3 under
# Plan 9 or Linux, because the PL011 is wired to the radio
# (docs/BLUETOOTH.md); so the PL011 gets null and the console gets
# stdio. A test that wants the PL011 -- /dev/eia0 -- replaces the null.
boot_kernel() {
    local img="$1" secs="${2:-10}" append="${3:-}" until="${4:-}"
    python3 - "$QEMU" "$img" "$secs" "$QEMUARGS" "$append" "${SERIALARGS:--serial null -serial stdio}" "$until" <<'PYEOF'
import os, select, subprocess, sys, time
qemu, img, secs, extra, append = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5]
until = sys.argv[7].encode()
# Which -serial is the console is the machine's business: raspi3b's is
# its second (above), virt has one UART and it is the first.
args = [qemu] + extra.split() + ["-kernel", img, "-display", "none"] + sys.argv[6].split()
if append:
    args += ["-append", append]
p = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
out = b""
deadline = time.monotonic() + secs
fd = p.stdout.fileno()
while True:
    left = deadline - time.monotonic()
    if left <= 0 or (until and until in out):
        break
    r, _, _ = select.select([fd], [], [], left)
    if not r:
        continue
    chunk = os.read(fd, 65536)
    if not chunk:
        break
    out += chunk
p.kill()
out += p.stdout.read()
p.wait()
sys.stdout.write(out.decode(errors="replace"))
PYEOF
}

# Boot, wait for the shell prompt, type commands at it, and return
# everything the machine said.
#
# The shell is the point of the whole exercise, and nothing else in this
# file can catch it breaking: every other check reads output the kernel
# produces on its own, and a shell that never reaches a prompt -- or
# reaches one and cannot be typed at -- looks identical to a clean boot
# from the outside.
shell_session() {
    local img="$1"; shift
    python3 - "$QEMU" "$img" "$QEMUARGS" "${SERIALARGS:--serial null -serial stdio}" "$@" <<'PYEOF'
import os, subprocess, sys, time, threading
qemu, img, extra, serial = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
cmds = sys.argv[5:]
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img,
                      "-display", "none"] + serial.split(),
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)

# Read continuously in the background so the wait below can watch for
# the prompt. Without this the pipe is only drained at the end, and
# there is nothing to wait ON -- which is why this used to sleep a fixed
# eight seconds and hope.
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()

# Wait for the shell, do not guess at it.
#
# A fixed sleep encodes one boot's timing as if it were a constant, and
# the moment boot got slower -- init now waits for the bus walk and for
# the network before handing over, so the prompt is the last thing on
# screen rather than the middle -- every command was typed into a
# machine that had not reached a shell yet. They still ran, because the
# line discipline buffers them, which is worse: the tests passed or
# failed on how much time happened to be left after the backlog drained.
deadline = time.time() + 90
while time.time() < deadline:
    if b"init: starting the shell" in buf:
        break
    time.sleep(0.2)
time.sleep(1.5)                   # let sh load and print its prompt

try:
    for c in cmds:
        # CR, not NL -- this is what a terminal's Enter key sends, and
        # what anything driving the line from a script sends. Typing NL
        # here for eight months meant the cooked-mode line discipline was
        # never tested with the byte it actually receives, and the board
        # duly took input that never reached the shell: consread ends a
        # line on NL or ^D, so an untranslated CR was appended to
        # kbd.line and the line was never terminated.
        p.stdin.write(c.encode() + b"\r")
        p.stdin.flush()
        time.sleep(1.0)

    # Wait for the session to DRAIN, rather than guessing how long the
    # last command takes.
    #
    # There used to be a flat two-second wait here, which is a guess
    # about the slowest thing in the list -- and the list contains
    # "sleep 1". Two checks near the end of it failed intermittently
    # for exactly that reason: the machine was killed mid-command and
    # the output the check looked for had not been printed yet. A test
    # that fails on how busy the host is says nothing about the kernel.
    #
    # So type one more command whose output is unmistakable and wait
    # for it. It appears twice -- once echoed as it is typed, once
    # printed by echo -- and the second occurrence is the one that
    # means every command before it has finished.
    p.stdin.write(b"echo dRaInEd\r")
    p.stdin.flush()
    # SESSION_DRAIN: how long the last command may take before the
    # session is given up on; the scheduler soak below runs for minutes
    deadline = time.time() + int(os.environ.get("SESSION_DRAIN", "30"))
    while time.time() < deadline:
        if bytes(buf).count(b"dRaInEd") >= 2:
            break
        time.sleep(0.2)
except Exception:
    pass
time.sleep(0.3)
p.kill()
p.wait()
sys.stdout.write(bytes(buf).decode(errors="replace"))
PYEOF
}

# A shell session with a PEER on the PL011.
#
# The same as shell_session, except that the PL011 -- /dev/eia0, the
# radio's UART on a Pi 3 -- is attached to a host socket instead of
# null, and a thread on this side echoes back every byte it receives,
# keeping a copy. So a command that writes to /dev/eia0 sees its own
# bytes come back through the receive path, and what the peer saw is
# appended to the output as a PL011-PEER-SAW line for the checks. The
# port comes from the per-run QMP base like every other socket here.
pl011_session() {
    local img="$1"; shift
    python3 - "$QEMU" "$img" "$QEMUARGS" "$@" <<'PYEOF'
import subprocess, sys, time, threading, socket, os
qemu, img, extra = sys.argv[1], sys.argv[2], sys.argv[3]
cmds = sys.argv[4:]
QMP = os.path.join(os.environ["QMPDIR"], "12")   # this run's own socket
def qmpconn(timeout=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(QMP); return s
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img,
                      "-display", "none",
                      "-chardev", "socket,id=pl011,path=%s,server=on,wait=off" % QMP,
                      "-serial", "chardev:pl011", "-serial", "stdio"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)

seen = bytearray()
HCI = os.environ.get("PL011PEER") == "hci"
# PL011PEER=hci: the peer is a Bluetooth controller, as on a board, not an
# echo. Each H4 command (01, opcode, length, parameters) is answered with
# a Command Complete event (04 0e) carrying status 0 and the return
# parameters bt9p reads for it; anything else is kept and not answered.
RET = {
    0x1001: bytes([8, 0, 0, 8, 0x0f, 0, 0, 0]),	# Read_Local_Version: 4.2, Broadcom (15)
    0x1009: bytes([0x42, 0, 0, 0xeb, 0x27, 0xb8]),	# Read_BD_ADDR: b8:27:eb:00:00:42
    0x1005: bytes([0xfd, 0x03, 0x40, 8, 0, 0, 0]),	# Read_Buffer_Size: ACL 1021 x8
    0x2002: bytes([0, 0, 0]),			# LE_Read_Buffer_Size: the ACL pool
    0x1002: bytes(64),				# Read_Local_Supported_Commands
    0x1003: bytes(8),				# Read_Local_Supported_Features
    0x0c14: bytes(248),				# Read_Local_Name
}
ncmds = 0
def answer(s, pend):
    global ncmds
    while len(pend) >= 4 and pend[0] == 0x01 and len(pend) >= 4 + pend[3]:
        op = pend[1] | pend[2] << 8
        del pend[:4 + pend[3]]
        r = bytes([1, op & 0xff, op >> 8, 0]) + RET.get(op, b"")
        s.sendall(bytes([0x04, 0x0e, len(r)]) + r)
        ncmds += 1
    if pend and pend[0] != 0x01:
        del pend[:]		# not a command: kept in seen, not answered
def peer():
    s = None
    for _ in range(100):
        try:
            s = qmpconn()
            break
        except OSError:
            time.sleep(0.1)
    if s is None:
        return
    pend = bytearray()
    while True:
        try:
            d = s.recv(4096)
        except OSError:
            return
        if not d:
            return
        seen.extend(d)
        if HCI:
            pend.extend(d)
            answer(s, pend)
        else:
            s.sendall(d)
threading.Thread(target=peer, daemon=True).start()

buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()

try:
    deadline = time.time() + 120
    while time.time() < deadline:
        if b"init: starting the shell" in buf:
            break
        time.sleep(0.2)
    time.sleep(1.5)
    for c in cmds:
        # "@N command" is given N seconds before the next line is typed,
        # for a command that takes longer than the usual one
        pause = 1.0
        if c.startswith("@"):
            n, c = c[1:].split(" ", 1)
            pause = float(n)
        p.stdin.write(c.encode() + b"\r")
        p.stdin.flush()
        time.sleep(pause)
        # and then until the console has been quiet for half a second (eight
        # at most): the next line is not typed into the middle of this one's
        # output, however slowly the host is running the machine
        quiet = time.time(); last = len(buf); limit = time.time() + 8
        while time.time() - quiet < 0.5 and time.time() < limit:
            time.sleep(0.1)
            if len(buf) != last:
                last = len(buf); quiet = time.time()
    p.stdin.write(b"echo dRaInEd\r")
    p.stdin.flush()
    deadline = time.time() + 30
    while time.time() < deadline:
        if bytes(buf).count(b"dRaInEd") >= 2:
            break
        time.sleep(0.2)
except Exception:
    pass
time.sleep(0.3)
p.kill()
p.wait()
sys.stdout.write(bytes(buf).decode(errors="replace"))
if HCI:
    sys.stdout.write("\nPL011-PEER-ANSWERED: %d commands, %d bytes\n" % (ncmds, len(seen)))
else:
    sys.stdout.write("\nPL011-PEER-SAW: " + bytes(seen).decode(errors="replace") + "\n")
PYEOF
}

#
# Everything below runs once per platform.
#
# $PLAT selects the machine-specific half: which os/<plat> directory is
# built, which QEMU machine boots it, and which assertions apply. The
# common checks -- os/port, libkern, the Dis VM -- are asserted
# identically on both, which is what makes a divergence between them
# mean something.
#
# The body is deliberately NOT indented into the function. It contains
# quoted heredocs carrying Python, and indenting those would leave the
# Python indented too -- a syntax error inside a heredoc that bash -n
# cannot see.
#
# A 64MB card image: an MBR, one FAT16 partition at sector 2048, and
# HELLO.TXT in its root. A function because both machines boot it --
# the board's through its SD controller model, virt's as a virtio disk.
make_sd_image() {
python3 - "$1" <<'PYEOF'
import struct, sys

# A card with a partition table and a real FAT16 filesystem in it.
#
# Built here rather than with mkfs or hdiutil so the test carries its own
# fixture and does not depend on what the host happens to provide. It is
# also the only way to assert on EXACT contents: the partition entry and
# the file inside it are both known because both were written right here.
SEC   = 512
PSTART = 2048            # where the partition begins, in sectors
PSECS  = 65536           # 32MB
SPC    = 4               # sectors per cluster
RESV   = 1
NFAT   = 2
FATSECS = 64
ROOTENT = 512
ROOTSECS = ROOTENT * 32 // SEC

part = bytearray(PSECS * SEC)

# Boot sector: the BIOS parameter block is what dossrv reads to find
# everything else, so every field below is load-bearing.
bs = bytearray(SEC)
bs[0:3]   = b"\xEB\x3C\x90"
bs[3:11]  = b"INFRNODE"
struct.pack_into("<H", bs, 11, SEC)       # bytes per sector
bs[13] = SPC
struct.pack_into("<H", bs, 14, RESV)      # reserved sectors
bs[16] = NFAT
struct.pack_into("<H", bs, 17, ROOTENT)   # root directory entries
struct.pack_into("<H", bs, 19, PSECS if PSECS < 65536 else 0)
bs[21] = 0xF8                             # media descriptor
struct.pack_into("<H", bs, 22, FATSECS)   # sectors per FAT
struct.pack_into("<H", bs, 24, 32)        # sectors per track
struct.pack_into("<H", bs, 26, 64)        # heads
struct.pack_into("<I", bs, 28, PSTART)    # hidden sectors
struct.pack_into("<I", bs, 32, 0 if PSECS < 65536 else PSECS)
bs[36] = 0x80                             # drive number
bs[38] = 0x29                             # extended boot signature
struct.pack_into("<I", bs, 39, 0x12345678)
bs[43:54] = b"INFRBOOT   "
bs[54:62] = b"FAT16   "
bs[510] = 0x55; bs[511] = 0xAA
part[0:SEC] = bs

CONTENT = b"hello from the SD card\n"

# Two FATs. Cluster 0 and 1 are reserved; the file occupies cluster 2
# and ends there.
fat = bytearray(FATSECS * SEC)
struct.pack_into("<H", fat, 0, 0xFFF8)
struct.pack_into("<H", fat, 2, 0xFFFF)
struct.pack_into("<H", fat, 4, 0xFFFF)
for i in range(NFAT):
    off = (RESV + i*FATSECS) * SEC
    part[off:off+len(fat)] = fat

# One root directory entry, in the 8.3 form FAT stores.
rootoff = (RESV + NFAT*FATSECS) * SEC
d = bytearray(32)
d[0:11] = b"HELLO   TXT"
d[11] = 0x20                              # archive
struct.pack_into("<H", d, 26, 2)          # first cluster
struct.pack_into("<I", d, 28, len(CONTENT))
part[rootoff:rootoff+32] = d

dataoff = (RESV + NFAT*FATSECS + ROOTSECS) * SEC
part[dataoff:dataoff+len(CONTENT)] = CONTENT

# And the card around it.
#
# 64MB exactly, because QEMU's SD model requires a power-of-two image
# and silently refuses to present a card otherwise -- which arrives as
# "sd: no card in the slot" and reads like a driver fault.
buf = bytearray(64*1024*1024)
e = bytearray(16)
e[0] = 0x80                               # bootable
e[4] = 0x06                               # FAT16
struct.pack_into("<I", e, 8, PSTART)
struct.pack_into("<I", e, 12, PSECS)
buf[446:462] = e
buf[510] = 0x55; buf[511] = 0xAA
buf[PSTART*SEC : PSTART*SEC + len(part)] = part
open(sys.argv[1], "wb").write(buf)
PYEOF
}

# The compiler flags for $SRC. A function because there are two
# platforms and each sets them the same way; called by run_platform and
# run_virt once $SRC is known.
platform_flags() {
# Rebuilt per platform rather than once at the top: -I"$SRC" is what
# selects which os/<plat> supplies mem.h, io.h and board.h to the shared
# os/arm64 and os/port sources, and $SRC is not known until here.
IFLAGS=(--target=aarch64-elf -ffreestanding -nostdlib -DINFERNO_NATIVE
        -O2 -fno-omit-frame-pointer -I"$SRC" -I"$ROOT/os/arm64" -I"$ROOT/os/fb" -I"$ROOT/os/port" -I"$ROOT/os/ip" -I"$ROOT/Inferno/arm64/include"
        -I"$ROOT/include" -I"$ROOT/libkern" -I"$ROOT/libinterp")

# The two escalations the os/port and os/ip loops below apply are applied to
# the platform files too: an anonymous "QLock;" member in a NEW driver
# (audiopwm.c, 2026-09-18) declared nothing, qlock() took the Rendez at
# offset 0, and the first open of /dev/audio was a data abort. The
# warning was in cc.log all along; this makes it the build's business.
CFLAGS=(--target=aarch64-elf -ffreestanding -nostdlib -mgeneral-regs-only
        -O2 -fno-omit-frame-pointer -Wall -Wextra
        -Werror=missing-declarations -Werror=incompatible-pointer-types -Werror=implicit-function-declaration -I"$SRC" -I"$ROOT/os/arm64" -I"$ROOT/os/fb" -I"$ROOT/os/port" -I"$ROOT/os/ip" -I"$ROOT/Inferno/arm64/include" -I"$ROOT/libinterp"
        -I"$ROOT/include" -I"$ROOT/libkern")
}

run_platform() {
PLAT="$1"
SRC="$ROOT/os/$PLAT"
QEMUARGS="$2"
# Set outright, every one, by every platform's function: these are
# globals, the platforms run one after another in one shell, and a value
# left over from the last machine is a kernel built from the wrong files.
SHARED="$ROOT/os/bcm"
SHAREDSKIP="rng200.c"		# the BCM2837 has the BCM2835's generator: os/bcm2837/random.c
ARCHSKIP="gic.c clockgt.c"	# the BCM2837 has its own controller: os/bcm2837/intr.c, clock.c
PORTSKIP="ethermii.c pci.c usbxhci.c usbxhcipci.c"	# a PHY library, a bus and what is on it: this board has none
SERIALARGS="-serial null -serial stdio"

[[ -d "$SRC" ]] || { echo "ERROR: $SRC not found" >&2; exit 1; }

platform_flags

echo -e "${BOLD}--- $PLAT (qemu $QEMUARGS) ---${NC}"

#
# serialboot, the serial bootloader.
#
# Built here because this is the only supported build path, and
# regression-checked because it is the piece that must keep working
# when the kernel does not: it lives on the card permanently and pulls
# the kernel down the wire on every reset, so a board with a broken
# kernel costs a reset rather than a trip to find the card reader.
#
# It shares no code with the kernel, deliberately.
#
if [[ "$PLAT" == "bcm2837" ]]; then
    # Objects go in their own directory: the kernel link collects .o
    # files from the build dir, and serialboot has a _start of its own.
    mkdir -p "$BUILD/sb"
    SBF=("${CFLAGS[@]}")
    if "$CC" "${SBF[@]}" -c "$ROOT/os/bcm2837/serialboot.c" -o "$BUILD/sb/c.o" 2>>"$BUILD/cc.log" \
    && "$CC" "${SBF[@]}" -c "$ROOT/os/bcm2837/serialboot.S" -o "$BUILD/sb/s.o" 2>>"$BUILD/cc.log" \
    && "$LLD" -T "$ROOT/os/bcm2837/serialboot.ld" "$BUILD/sb/s.o" "$BUILD/sb/c.o" \
            -o "$BUILD/sb/serialboot.elf" 2>>"$BUILD/cc.log" \
    && "$OBJCOPY" -O binary "$BUILD/sb/serialboot.elf" "$BUILD/serialboot.img" 2>>"$BUILD/cc.log"; then
        sbsz=$(wc -c < "$BUILD/serialboot.img" | tr -d ' ')
        # It relocates itself out of 0x80000 before loading anything
        # there, so it must stay far smaller than the kernel it fetches.
        if [[ "$sbsz" -gt 64 && "$sbsz" -lt 16384 ]]; then
            pass "serialboot builds and is $sbsz bytes"
        else
            fail "serialboot is $sbsz bytes, which is not a plausible size"
        fi
    else
        fail "serialboot failed to build"
    fi
fi

#
# 1. It builds.
#
if build_kernel "$BUILD/$PLAT-kernel.img" ""; then
    pass "kernel cross-builds for aarch64-elf"
else
    fail "kernel failed to build"
    [[ "$VERBOSE" -eq 1 ]] && cat "$BUILD/cc.log"
    echo ""
    echo "Passed: $PASSED  Failed: $FAILED  Skipped: $SKIPPED"
    exit 1
fi

#
# 2. The vector table is where VBAR_EL1 requires (2048-byte aligned).
#    Getting this wrong produces exceptions that vanish into nothing.
#
NM="$(command -v llvm-nm 2>/dev/null || echo /opt/homebrew/opt/llvm/bin/llvm-nm)"
if [[ -x "$NM" ]]; then
    vaddr="$("$NM" "$BUILD/$PLAT-kernel.elf" 2>/dev/null | awk '$3=="vectors"{print $1}')"
    if [[ -n "$vaddr" ]]; then
        if (( 0x$vaddr % 2048 == 0 )); then
            pass "vector table is 2048-byte aligned (0x$vaddr)"
        else
            fail "vector table misaligned at 0x$vaddr -- VBAR_EL1 requires 2048"
        fi
    else
        skip "could not locate 'vectors' symbol"
    fi
else
    skip "llvm-nm not available for alignment check"
fi

[[ -n "$BUILDONLY" ]] && return

#
# 3. It boots and reports.
#
# 120 seconds, not 30, and not 10.
#
# The DHCP client waits two seconds for the switch to start forwarding
# and then retries for twenty, because a link that has just come up does
# not carry traffic yet. Under emulation nobody answers, so the boot
# spends the whole of that budget before the network configuration is
# printed -- and a boot window shorter than the code's own timeouts
# tests how fast the kernel gives up, not what it does.
#
# It went from 30 when the clock went to 1000Hz. That is ten times as
# many timer interrupts for QEMU's TCG to emulate, which costs nothing
# on real silicon and a great deal here, and the address and route
# checks began failing on a kernel that configures both perfectly well
# on hardware.
#
# The number is measured, not guessed -- twice, because the first
# guess was wrong. The driver's own message says "14 tries over ~45
# seconds", which is what the schedule asks for in wall-clock terms
# and NOT what it costs under emulation: timing the lines out of a
# QEMU boot puts "serving /net/ether0" at 11.6s and the fallback at
# 83.8s. 75 was still short. The schedule itself is deliberate --
# fourteen tries is for real networks that are slow to start
# forwarding, not for an emulator that never answers DHCP at all -- so
# the window moves rather than the timeouts.
OUT="$(boot_kernel "$BUILD/$PLAT-kernel.img" 120)"
info "--- serial output ---"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"

# The inverse of check: some faults announce themselves, and the absence
# of the announcement is the thing worth asserting.
refute() {
    local pattern="$1" what="$2"
    if grep -q "$pattern" <<<"$OUT"; then
        fail "$what (matched: $pattern)"
    else
        pass "$what"
    fi
}

check() {
    local pattern="$1" what="$2"
    if grep -q "$pattern" <<<"$OUT"; then
        pass "$what"
    else
        fail "$what (no match for: $pattern)"
    fi
}

check "InferNode bare-metal"          "kernel boots and reaches kmain"
check "midr_el1:        0x00000000410fd0" \
                                      "reports a Cortex-A53 MIDR"
    # The Pi firmware enters at EL2 and l.S drops to EL1. virt has no
    # EL2 at all unless -M virt,virtualization=on, so it starts at EL1
    # and the drop path is never exercised there.
    check "exception level: EL1"      "drops from EL2 to EL1"
check "types:           arm64 u.h OK" "arm64 type foundation holds (LP64 + stdarg)"
KIMG="$BUILD/$PLAT-kernel.img"
kimgsz=$(wc -c < "$KIMG" | tr -d ' ')
check "init: /dev/bootimage $kimgsz bytes stat $kimgsz sha1 $(shasum "$KIMG" | cut -c1-40)" \
    "/dev/bootimage reproduces the image the loader was given, byte for byte"
check "init: gpio 21 out 1->1 0->0; pin 14: in use by uart" "GPIO pins are files: an output reads back what was written, the console pin refuses"

# The boot watchdog's two ends on a boot that does not arm it.
#
# Only a boot whose command line says "tryboot" (or "bootwatchdog") is
# put under the watchdog; this boot has no -append, so the kernel must
# say it read an empty command line and chose not to arm -- and osinit
# must still write "booted", because the release line is how the
# handshake is known to reach the board hook at all. The PM registers
# are printed so that a wrong PMREGS base would show as garbage here
# rather than as a watchdog write that lands nowhere. 0x1000 and 0x102
# are the reset values QEMU's model reports; the board reports the
# reset cause.
check "boot: command line: (empty)"  "the kernel reads the firmware command line through the mailbox"
check "pm:   rsts 0x0000000000001000 rstc 0x0000000000000102" "the PM block reads back at PMREGS (QEMU's reset values)"
check "wdog: not armed (not a tryboot candidate)" "a boot the command line does not mark is not put under the watchdog"
check "init: bootargs: (none)"        "#B/bootargs serves the command line to osinit"
check "wdog: boot complete; no watchdog was armed" "osinit's booted on /dev/sysctl reaches the board hook"
check "vectors:         installed"    "installs VBAR_EL1"
check "save/restore OK"               "exception save/dispatch/restore round trips"
check "boot OK"                       "completes boot without faulting"

# SMP. Until these lines nothing here asserted that the secondaries came
# up at all, let alone that they keep time: the kernel claimed in two
# comments that cores 1-3 ticked and preempted, and for months neither
# was true -- each secondary's clock interrupt walked an empty Timer
# queue and returned. The three checks below are the three claims.
#
# "cpuN: up" is squidboy's ack, printed after the core has its vectors,
# MMU and clock. "cpuN: did not answer" is launchsmp giving up on a core.
# The refutation is anchored to launchsmp's exact form because osinit
# has a "did not answer" of its own -- "init: port N did not answer;
# resetting it again", from reresetport() -- and that one is a device
# failing to enumerate on the first try, which its own comment says is
# routine on this board. A bare "did not answer" would fail an SMP check
# for a USB retry.
check "cpu1: up"                      "core 1 answers the release and enters its scheduler"
check "cpu2: up"                      "core 2 answers the release and enters its scheduler"
check "cpu3: up"                      "core 3 answers the release and enters its scheduler"
refute "cpu[0-9]*: did not answer"    "no secondary core failed to answer the release"
# osinit reads /dev/sysstat twice, 200ms apart, and counts the cores
# whose tick count moved. A core with a live interrupt and a dead
# hzclock shows here as "3 of 4".
check "init: clock ticks on 4 of 4 cores" \
                                      "every core's clock advances (hzclock runs on cpu1-3, read back through /dev/sysstat)"
# smpcheck (main.c) wires a spinning kproc to each secondary, then a
# second kproc to the same core, and times how long the second waits to
# run there. Preemption makes that a tick or two; without it the probe
# waits for the hog to finish, 250ms, and the line says BROKEN.
check "smp:  preempt cpu1 [0-9]*us cpu2 [0-9]*us cpu3 [0-9]*us OK" \
                                      "a kproc wired to a busy secondary is preempted onto it within the tick budget"

# The mailbox round trip. 0xa02082 is a real Pi 3B board revision, so
# this also confirms we are talking to a plausible BCM2837 and not just
# reading back zeroes.
# Pin the actual revision. "board rev 0x" matched an all-zero readback,
# so a mailbox that returned nothing would have passed -- the very thing
# the check claimed to rule out. 0xa02082 is a real Pi 3B revision word.
    check "board rev 0x0000000000a02082" "mailbox returns the true board revision"
    check "ARM memory 9[0-9][0-9]MB"     "mailbox reports a plausible ARM memory split"

# MMU. The unaligned check is the one that matters: it is a regression
# guard on the memory ATTRIBUTES, not on translation working. RAM
# accidentally mapped Device would still boot and still show a working
# identity map, then fail unpredictably wherever the compiler merged
# stores.
# func=2 is ALT5 in GPFSEL's encoding: the mini-UART on the header pins.
# It read 4 (ALT0, the PL011) until the console moved (docs/BLUETOOTH.md).
    check "gpio: pin14 func=2 pin15 func=2 (ALT5/mini-UART as set) OK" "GPIO pin-mux readback matches what the console UART set"
check "mmu:  on, caches on"           "MMU and caches enabled"
check "unaligned 64-bit access OK"    "RAM is mapped Normal (unaligned access legal)"
# The clock. "clocks AGREE" is the load-bearing one: CNTFRQ_EL0 is a
# value firmware writes rather than something hardware derives, so it can
# be wrong, and a wrong one never presents as a clock bug -- it presents
# as flaky networking or early timeouts. Cross-checking against the
# fixed-rate 1MHz system timer catches it at boot.
# The primitives os/port/taslock.c is written directly against. A _tas
# that does not exclude does not misbehave visibly -- every lock in the
# kernel just stops excluding, and the damage appears somewhere else.
# libkern -- the freestanding libc, imported from upstream. The snprint
# check is the significant one: dofmt is the engine behind print(), which
# os/port uses everywhere, and %lud/%lux must consume 64 bits under LP64.
check "conf: [0-9]* free pages"       "confinit finds the free memory bank"
check "xall: xalloc OK"               "os/port/xalloc allocates distinct zeroed in-bank memory"

check "pool: malloc/free OK"           "os/port/alloc pool allocator works"
check "blok: allocb/freeb OK"          "os/port/allocb Blocks have headroom and correct extents"
check "lbl:  setlabel/gotolabel OK"     "context switch restores sp AND callee-saved registers"
check "gcpc: getcallerpc OK"            "getcallerpc names the caller from both the macro and the asm"
check "proc: procinit/newproc OK"       "os/port/proc allocates processes with distinct pids and stacks"
check "qlok: qlock/rwlock OK"           "os/port/qlock blocking locks work uncontended"
check "qlok: canrlock punts for a writer only" \
                                      "canrlock fails for a writer, not beside another reader (os/ip dropped packets)"
check "pgrp: newpgrp OK"                "os/port/pgrp allocates a process group"
check "chan: newchan/cname OK"          "os/port/chan allocates channels and composes paths"
check "root: devattach/walk/cclose OK"   "root device attaches, walks to /dev, and closes cleanly"
check "file: kopen/kread/kclose OK"      "os/port/sysfile opens, reads and closes a real path"
check "qio:  qopen/qwrite/qread/qbwrite OK" "os/port/qio queues bytes and Blocks with correct accounting"
check "cons: hello from /dev/cons"       "text written to the PATH /dev/cons reaches the console"
check "cons: /dev/cons OK"               "console device binds into the namespace and is writable"
# The secondaries' "CLKn ctl=..." and "cpuN: up" can land inside this line,
# as they can in setpower's (below): 4 boots in 180 of raspi3b.
OUT_SAVED="$OUT"
OUT="$(perl -0pe 's/CLK[0-9]+ ctl=[^\n]*\n//g; s/cpu[0-9]+: up\r?\n//g' <<<"$OUT")"
check "Initial Dis:"                    "disinit loads the Dis module from the in-kernel root filesystem"
OUT="$OUT_SAVED"
check "Dis is running on bare metal"     "Limbo bytecode executes and reaches the console through Sys"
check "init: 127.0.0.1/8 configured"    "an IP interface is configured on the loopback medium"

# A packet, end to end. ipoput4 -> loopback medium -> ipiput4 -> ICMP
# recognises the request, generates a reply, and it is delivered back to
# the conversation that sent it. Checksums, the route lookup, the
# interface's self addresses and the protocol demultiplexer are all on
# that path, and none of them can be verified by reading a stats file.
check "ICMP echo reply from 127.0.0.1"  "the stack moves packets: an ICMP echo completes over loopback"

# TCP is the hard part: a three-way handshake, sequence numbers
# advancing on both sides, windows, and an ordered byte stream each
# way. It is also the direct exercise of the arithmetic that was wrong
# under LP64 -- every segment compares sequence numbers, and a
# connection whose comparisons answer wrongly stalls rather than fails.
check "TCP echo over loopback returned"  "TCP completes a connection and returns data over loopback"

# The first USB transaction: an 8-byte setup packet written to the root
# hub's control endpoint, intercepted by devusb and turned into
# hp->portstatus(), read back out of the DWC controller's hport0
# register. "present" appears only when a device is actually attached --
# with an empty bus the same request reports 0x0500 powered highspeed.
check "USB root hub port 1 status"       "a USB control transfer reaches the DWC controller"
check "present"                          "the root hub sees the attached device"

# Enumeration: reset the port, allocate a device, and read its device
# descriptor over the wire. The values are checked rather than just the
# line, because the failure this replaced produced a descriptor of the
# right LENGTH full of zeros -- the DMA target is the cache-line-rounded
# address and the block's rp was left pointing at the padding in front
# of it, so the reply read back as a device that answered with nothing.
#
# QEMU's raspi3b puts a hub (NEC 0409:55aa) on the root port, so class 9
# is the expected answer and the usb-net sits behind it. If a future
# QEMU models a different hub this will fail loudly, which is the point:
# a wrong-but-plausible descriptor is exactly what must not pass.
# The firmware's answer to the power request, not just the request.
#
# setpower passed `sizeof buf` where mboxprop wants a u32int COUNT, so it
# declared a 32-byte value buffer for an 8-byte tag, read six words past
# a two-element array and wrote eight words back over the caller's stack
# frame -- and discarded the result, so none of it showed. Asserting the
# reply is what makes the contract testable rather than assumed.
#
# osinit's setpower line goes out a character at a time (os/bcm/uart.c:
# a process's console output, interrupts on), and the secondaries' boot
# iprints -- "CLKn ctl=..." and "cpuN: up" -- can land in the middle of
# it, a line inside a line: "setpower: devcpu3: up" then " 3 -> ... ON"
# three lines on. Match against the boot with those lines taken out,
# wherever they fell, so the line is whole again.
USBOUT="$(perl -0pe 's/CLK[0-9]+ ctl=[^\n]*\n//g; s/cpu[0-9]+: up\r?\n//g' <<<"$OUT")"
OUT_SAVED="$OUT"; OUT="$USBOUT"
check "setpower: dev 3"                  "the USB power domain is requested by id"
check "setpower: dev 3 .* ON"            "the firmware confirms the USB block is powered"
OUT="$OUT_SAVED"
refute "FIRMWARE REFUSED"                "the USB block is not left unpowered"

check "USB port 1 after reset"           "SET_FEATURE(PORT_RESET) enables the port"
check "enabled"                          "the port reports itself enabled after reset"
check "ep2.0 0x0409:0x55aa class 9 (hub)" "the device descriptor reads back real values"
check "maxpkt 8 usb 1.1"                 "descriptor fields are the device's, not padding"

# Enumerating THROUGH the hub. Everything above talks to the first
# device on the bus; these need it addressed first, which is the step
# that requires a control transfer with no data stage to complete.
check "is a hub with 8 port(s)"          "the hub descriptor reports its port count"
check "port 1 0x0103 present enabled"    "a hub port powers up, resets and enables"
check "ep3.0 0x0525:0xa4a2 class 2"      "the device behind the hub enumerates"
check "class 2 maxpkt 64 usb 2.0"        "it is the CDC Ethernet adapter, at high speed"

# The configuration descriptor: what the device can DO, as opposed to
# what it is. This is the first MULTI-PACKET control transfer in the
# port -- 67 bytes at maxpkt 64 -- and it needed a driver fix to
# complete, so the endpoint lines are checked rather than just the
# header.
check "config: 2 interface(s), 67 bytes"  "the full configuration descriptor reads back"
check "if 0 alt 0: class 2.2.255"        "interface 0 of the first configuration is CDC control, vendor protocol (RNDIS)"
check "if 1 alt 0: class 10.0.0"         "interface 1 is CDC data"
check "ep2 in bulk maxpkt 64"            "the bulk IN endpoint is described"
check "ep2 out bulk maxpkt 64"           "the bulk OUT endpoint is described"

# The class driver, which is a PROGRAM -- loaded by osinit, not linked
# into the kernel. See the driver-placement decision in
# os/bcm2837/README.md.
#
# QEMU's usb-net has two configurations: RNDIS first, then CDC ECM.
# The driver reads both and takes ECM, the open standard, as Linux
# does; RNDIS is kept tested by the boots that ask for it by name
# (etherusb=rndis on the command line: the hot-plug boot below and
# virt's MSI boot).
#
# The MAC is the load-bearing check: it is not a constant anywhere in
# this tree, it is read out of the device -- for ECM, the string its
# Ethernet functional descriptor names -- so a correct answer means
# the whole chain worked: both configuration descriptors, the union
# and Ethernet descriptors walked, SET_CONFIGURATION to the second,
# a string descriptor in UTF-16, and the data interface's setting 1.
check "etherusb: ep3.0 configuration 2 offers rndis" "the driver reads the first configuration: RNDIS"
check "etherusb: ep3.0 configuration 1 offers ecm (interfaces 0, 1)" "and the second: ECM, with its union descriptor"
check "etherusb: ep3.0 bulk in ep3.2 out ep3.2" "the driver creates a bulk endpoint through #u, from the data interface's setting 1"
if grep -qE 'etherusb: ep3\.0 ecm, MAC ([[:xdigit:]]{2}:){5}[[:xdigit:]]{2}' <<<"$OUT"; then
    pass "ECM is chosen over RNDIS and a valid MAC is read out of the device"
else
    fail "ECM was not chosen or its device supplied no valid MAC"
fi
refute "SET_INTERFACE"                         "the data interface accepts setting 1"
check "etherusb: ep3.0 ready"                  "the device is in the configuration asked for"

# The file interface, and the interface bound to it. "configured"
# only appears if ethermedium dialled /net/ether0, opened its three
# connections, read the MAC out of <n>/stats, and accepted the address
# -- which in turn required a gratuitous ARP to be TRANSMITTED over
# USB. Verified independently against QEMU's own packet capture:
#
#   ARP, Announcement 10.0.2.15
#   ARP, Request who-has 10.0.2.2 tell 10.0.2.15
#   ARP, Reply 10.0.2.2 is-at 52:55:0a:00:02:02
#
# The reply comes back too, now; the race that once ate it is under
# "Networking works, intermittently (RESOLVED)" in os/bcm2837/README.md.
check "etherusb: serving /net/ether0"          "the driver publishes a netif file interface"
check "ether0: kernel data path bound (ecm,"     "the kernel frames ECM: a transfer is a frame"
# The kernel data path specifically. The endpoints are exclusive-open,
# so this line only appears if etherusb's "fd = nil" actually closed
# them before #l tried to take them -- the "init: fd:" destructor
# checks after the JIT section, exercised on a real device rather than
# a pipe. It used to be reached only through a sys->dup of #c/null
# over the descriptors.
check "etherusb: serving /net/ether0 (kernel data path)" "the endpoints are free for #l when etherusb drops its fds, with no dup workaround"
check "10.0.2.15 mask 255.255.255.0 on ipifc"       "os/ip binds an interface to a driver outside the kernel"
check "default route via 10.0.2.2"             "a default route is installed"

# The DHCP client's reader lives exactly as long as the exchange. It is
# parked in a read the kernel returns from only when a datagram arrives,
# so it used to outlive its caller for the life of the machine, holding
# port 68's conversation open. The client now kills it and says whether
# it went. Under QEMU the exchange ends in the fallback, which is the
# path that matters: a client that gets no answer is the one that used
# to leave its reader behind.
check "etherusb: dhcp reader [0-9]* exited"    "the DHCP reader is reaped when the exchange is over"
refute "dhcp reader [0-9]* still running"      "no DHCP reader outlives its exchange"

# Interrupts, asserted rather than assumed.
#
# The clock probe elsewhere tests the generic timer, which is PER-CORE
# and never touches the VideoCore controller -- so it says nothing
# about devices. These two do.
#
# They matter because a driver whose interrupt line goes nowhere is
# indistinguishable from a working one under emulation: transfers
# complete inside the register write that starts them, every wait finds
# its condition already true, and nothing is ever left to wake. It
# stays indistinguishable right up until it meets hardware.
check "intr: device interrupt delivered" "a device interrupt reaches the CPU through the VideoCore controller"
# The check for the USB controller's interrupt was removed with the
# self-test behind it: it asked whether start-of-frame arrived before
# the root port was enabled, which it cannot, so it reported a fault
# that was not one. chanwait's timeout is what reports a genuinely
# broken interrupt path now.

check "init: starting the shell"        "the initial Dis program hands over to /dis/sh.dis"

# The radio driver (os/bcm/ether4330.c) probes at board init, after
# sdmmc.c has moved the card off the Arasan. QEMU's raspi3b has no
# CYW43455 and hangs no SDIO function on the Arasan, so the one outcome
# it can prove is the absent-radio path: the probe answers CMD5 twice,
# gets nothing, and says so in one line. That the shell line above was
# reached at all is the proof the probe did not hang the boot on
# hardware that never answers -- a bounded wait, exercised.
check "ether4330: no radio"             "the radio probe reports an absent radio in one line under QEMU, and the boot went on to a shell"
check "init: radio: ether4330: no radio" "osinit's attempt to name the firmware files is refused with the driver's words, and init carries on"
refute "init: radio: firmware"   "nothing claims a firmware load under emulation"

#
# The shell, driven for real.
#
# Boots, waits for the prompt, and types at it over the serial line. A
# marker string proves the whole chain end to end: kbdputc's line
# discipline, kbdq, /dev/cons, sh's parser, loading a command module out
# of the in-kernel root filesystem, and its output coming back.
#
# Worth the seconds it costs. Everything else in this file reads output
# the kernel produces unprompted, so a shell that never reaches a prompt
# -- or reaches one and ignores the keyboard -- would look exactly like
# a clean boot.
SHOUT="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        'echo shell-is-alive' \
        'ls /dis' \
        'echo piped-through | cat' \
        '/dis/tests/exception_test.dis' \
        '/dis/tests/fltfmt_test.dis' \
        'echo 0 > /dev/jit; /dis/tests/fltfmt_test.dis; echo 1 > /dev/jit' \
        '/dis/tests/nan_test.dis' \
        'echo 0 > /dev/jit; /dis/tests/nan_test.dis; echo 1 > /dev/jit' \
        '/dis/tests/libsec_kat_test.dis -v' \
        '/dis/procstorm.dis 150' \
        'echo env-round-trip > /env/probe' \
        'cat /env/probe' \
        'q=`{echo one two three}; echo subst-count $#q' \
        'load std' \
        'for(i in a b c){ echo loop-$i }' \
        'cat /dev/drivers' \
        'cat /net/ipifc/stats' \
        'cat /net/iproute' \
        'cat /net/tcp/stats' \
        'iplocktest' \
        'cat /dev/audiostat' \
        "dial 'tcp!nosuchhost!9' echo DIALBAD-connected &" \
        "dial 'tcp!0.0.0.0!9' echo DIALZERO-connected &" \
        "dial 'tcp!127.0.0.1!9' echo DIALLOOP-connected &" \
        'niltest' \
        'cd /dis; pwd; cd /' \
        'date' \
        'basename /a/b/see-me' \
        'echo one two three | wc' \
        'ns' \
        'echo grep-found-it | grep found' \
        'ps | wc -l' \
        'sleep 0; echo slept-ok' \
        'cat /dev/sysstat' \
        'for(i in x y z){ echo loop2-$i }' \
        "ls '#G/gpio/128' '#G/gpio/135'" \
        "ls '#G/gpio/136'" \
        "ls '#G/gpio'" \
        "cat '#G/gpio/128/level'" \
        "echo 1 > '#G/gpio/128/level'" \
        "cat '#G/gpio/128/level'" \
        "echo 0 > '#G/gpio/129/level'" \
        "echo function out > '#G/gpio/128/ctl'" \
        "cat '#G/gpio/129/ctl'" \
        "echo PTEMP; cat '#P/cputemp'" \
        "echo PTHROT; cat '#P/throttled'" \
        "listen 'tcp!*!17030' export / &" \
        'sleep 1; mount tcp!127.0.0.1!17030 /n/remote; echo AUTHMOUNT-$status; ls /n/remote/dis/sh.dis' \
        'echo console > /dev/sysctl; echo CONSOLEARGS-$status' \
        'echo SHELL-ENDS')"

# Strip carriage returns once, here.
#
# This is a serial console: every line ends CR LF, so a pattern anchored
# with $ cannot match and a command that worked perfectly reports as
# broken. Two checks below were written, failed, and were investigated
# before the cause turned out to be the terminal rather than the shell.
SHOUT="$(tr -d '\r' <<<"$SHOUT")"
# Keep the transcript. Dozens of checks below grep it, and a check that
# fails in CI says only FAIL unless the artifact has what it grepped
# (CI uploads $BUILD/*.txt). The other sessions are kept the same way,
# as $PLAT-shell-*.txt.
printf '%s\n' "$SHOUT" > "$BUILD/$PLAT-shell.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- shell session ---"; echo "$SHOUT"; }

# What the shell said in reply to one typed command: the lines after
# its echo, up to the next line the shell starts with a prompt. The
# n'th time the command was typed if it was typed more than once.
#
# Not "the line that starts '; cmd' and the next two". The kernel
# writes to the same console whenever it likes -- etherusb's link
# watcher, its time-server timeout, a ping's reply -- and a line of its
# that lands just after a prompt takes the prompt with it:
#
#     ; etherusb: link watch ended: no link state for ecm
#     cat '#G/gpio/128/level'
#     ?
#
# That is from a run of this session on a loaded host, and the check
# anchored on "^; cat '#G/gpio/128/level'" took the SECOND cat for the
# first and read 1 where it wanted ?. One landing between an echo and
# its reply pushes the reply out of a fixed window the same way. The
# echo is found with or without prompts in front of it, compared
# whole, and the reply's own lines can be anywhere in it.
reply_to() {
    CMD="$2" N="${3:-1}" awk '
        inreply && /^; / { exit }
        inreply { print; next }
        {
            l = $0
            while (substr(l, 1, 2) == "; ")
                l = substr(l, 3)
            if (l == ENVIRON["CMD"] && ++seen == ENVIRON["N"])
                inreply = 1
        }' <<<"$1"
}

# The marker appears twice: once as the terminal echo of what was
# typed, and once as the command's output. Only the second is evidence,
# so drop any line that still carries the command word.
if grep -v 'echo ' <<<"$SHOUT" | grep -q 'shell-is-alive'; then
    pass "the shell reads typed input and runs a command from /dis"
else
    fail "the shell did not run a typed command (no 'shell-is-alive')"
fi

if grep -q "/dis/sh.dis" <<<"$SHOUT"; then
    pass "ls lists the in-kernel root filesystem"
else
    fail "ls did not list /dis"
fi

# An authenticated 9P connection between two processes of this kernel:
# listen (Keyring->auth as the server) serving export /, mount
# (typed last, because the two ML-KEM handshakes take seconds under
# emulation and the session types on a fixed cadence: anything typed
# after them would wait in the line discipline and miss its check)
# (Keyring->auth as the client) taking it, on the loopback interface,
# with the test certificate. Both handshakes run on 16KB kernel stacks;
# the first authenticated connection a Pi 3 ever took overran one and
# took the machine down (#725). "AUTHMOUNT-" with nothing after it is
# sh's $status for a mount that succeeded; the ls proves the export is
# served through it.
# #P, the firmware's temperature and throttle flags (os/bcm/devarch.c),
# shared with the Pi 4 so a soak can watch both boards' heat. QEMU's
# firmware model answers the temperature tag; the line after the marker
# must be a number of degrees.
R="$(reply_to "$SHOUT" "echo PTEMP; cat '#P/cputemp'")"
if grep -qxE '[0-9]+\.[0-9]' <<<"$R"; then
    pass "#P/cputemp reads the firmware's temperature ($(grep -xE '[0-9]+\.[0-9]' <<<"$R") C)"
else
    fail "#P/cputemp -- $(tr '\n' ' ' <<<"$R")"
fi
echo "  #P/throttled under QEMU: $(reply_to "$SHOUT" "echo PTHROT; cat '#P/throttled'" | grep -vx PTHROT | tr '\n' ' ')"

if grep -q '^AUTHMOUNT-$' <<<"$SHOUT" && grep -q '^/n/remote/dis/sh.dis' <<<"$SHOUT"; then
    pass "an authenticated 9P mount (Keyring->auth both ends: ML-KEM-1024, ML-DSA-87) works on the kernel (#725)"
else
    fail "authenticated 9P mount failed -- $(grep -a -E 'AUTHMOUNT|mount:|listen:|auth' <<<"$SHOUT" | head -2 | tr '\n' ' ')"
fi
# sysctl's console verb takes on or off: lookupcmd counts the verb, and
# with a count of 1 "console off" was refused and a bare "console" read
# past its arguments in the kernel (upstream's, from 2006)
if grep -q 'wrong #args in control message "console"' <<<"$SHOUT" && grep -q '^CONSOLEARGS-..*' <<<"$SHOUT"; then
    pass "sysctl: console with no on or off is refused"
else
    fail "sysctl: console with no argument -- $(grep -a -E 'CONSOLEARGS|console' <<<"$SHOUT" | head -2 | tr '\n' ' ')"
fi

# The interface lock after an unanswerable IPv6 datagram (#721).
# os/init/iplocktest.b: a loopback interface of its own, ::1, one UDP
# datagram to ::1!9, and a "remove ::1" written from a process of its
# own with a five-second watchdog. icmphostunr (os/ip/icmp6.c) used to
# return with the interface's read lock held, so the remove never came
# back -- the Wi-Fi that authenticated and never got an address, and a
# wired interface that went silent when anything wrote to its ctl.
if grep -q "iplocktest: PASS: " <<<"$SHOUT"; then
    pass "os/ip: the interface lock is balanced after an unanswerable IPv6 datagram (#721)"
else
    fail "os/ip: interface lock leaked by the ICMPv6 unreachable reply -- $(grep -a 'iplocktest:' <<<"$SHOUT" | tail -1)"
fi
# And an address changed beside route lookups: each held a lock the
# other waited for (os/ip/ipifc.c, findipifc), and no packet was routed
# again: dhcp's "remove 0.0.0.0" beside a dial.
if grep -q "iplocktest: PASS-ROUTES" <<<"$SHOUT"; then
    pass "os/ip: an address is changed while routes are looked up, and both go on"
else
    fail "os/ip: an address change beside route lookups -- $(grep -a 'iplocktest:' <<<"$SHOUT" | tail -1)"
fi

# #A/audiostat: what the jack has done (os/port/devaudio.c, the board's
# line from os/bcm/audiopwm.c). QEMU has no PWM, so nothing is played
# here: the file is bound in /dev, and at boot nothing is open and
# nothing has been missed. Underruns used to count the silence the
# engine plays after the last close, about 21 a second for ever; a
# board run is what checks that they no longer do.
if grep -a -q "engine idle open 0 rate 44100 chans 2 bits 16 frames [0-9]* ahead [0-9]* played 0 underruns 0" <<<"$SHOUT"; then
    pass "#A/audiostat is in /dev: the jack idle, nothing played, no underruns"
else
    fail "#A/audiostat -- $(grep -a -E 'engine |audiostat' <<<"$SHOUT" | head -2 | tr '\n' ' ')"
fi
# A connect to something that is not an IP address fails at once.
# parseip reads a name it cannot ("localhost", with no connection
# server) as 0.0.0.0, and TCP sent its SYN there and sat in Syn_sent
# for ever: an old sdrfs's "source localhost" hung on a Pi 4 that way.
# Dialled in the background, so a hang is a missing line, not a wedged
# shell. A closed port on loopback is refused, as it always was.
if grep -a -q "cannot dial tcp!nosuchhost!9.*invalid IP address" <<<"$SHOUT" &&
   grep -a -q "cannot dial tcp!0.0.0.0!9.*invalid IP address" <<<"$SHOUT"; then
    pass "os/ip: a connect to a name or to 0.0.0.0 is refused as an invalid IP address, not sent to 0.0.0.0"
else
    fail "os/ip: connect to a non-address -- $(grep -a -E 'DIAL|cannot dial tcp!(nosuchhost|0\.0\.0\.0)' <<<"$SHOUT" | head -2 | tr '\n' ' ')"
fi
if grep -a -q "cannot dial tcp!127.0.0.1!9.*connection refused" <<<"$SHOUT"; then
    pass "os/ip: a connect to a closed loopback port is refused"
else
    fail "os/ip: loopback connect to a closed port -- $(grep -a -E 'DIALLOOP|cannot dial tcp!127' <<<"$SHOUT" | head -1)"
fi

# A nil dereference in JIT-compiled code is the program's exception.
# os/init/niltest.b loads a field through a nil ref inside an exception
# block. The JIT emits no nil checks and relies on the hardware fault
# being turned into "dereference of nil"; the bare-metal trap handler
# did not, so the load panicked the machine and nothing after it ran.
if grep -q '^niltest: CAUGHT dereference of nil' <<<"$SHOUT" && grep -q '^niltest: STILL RUNNING' <<<"$SHOUT"; then
    pass "a nil dereference in JIT code raises 'dereference of nil' in the program, not a kernel panic"
else
    fail "nil dereference in JIT code -- $(grep -a -E 'niltest:|unhandled exception|panic:' <<<"$SHOUT" | head -2 | tr '\n' ' ')"
fi
# The second field of a nil ref is address 7. With page zero mapped it
# read the firmware's stub there, and a nil pointer in the kernel's own C
# read the same bytes and used them (#727); unmapped, both fault (#735).
if grep -q '^niltest: OFFSET CAUGHT dereference of nil' <<<"$SHOUT"; then
    pass "page zero is not mapped: a nil ref's later field faults too (#735)"
else
    fail "page zero -- $(grep -a -E 'niltest: OFFSET|unhandled exception|panic:' <<<"$SHOUT" | head -2 | tr '\n' ' ')"
fi

# The exception handler's search, in the kernel's own interpreter: an
# exception block whose clauses do not match and has no wildcard is not
# a handler (#635). exception_test.dis raises across two such blocks to
# the one that names the exception, four ways; "4 passed" is the whole
# verdict, and "misaligned PC" anywhere in the session is the old bug.
if grep -q "^4 passed" <<<"$SHOUT" && ! grep -q "misaligned PC" <<<"$SHOUT"; then
    pass "exception_test: an unmatched exception block is not a handler (4 passed; #635)"
else
    fail "exception_test did not report 4 passed (or a misaligned PC appeared): $(grep -E 'passed|FAIL|misaligned|Broken' <<<"$SHOUT" | head -3 | tr '\n' ' ')"
fi

# A REAL formatted and parsed as text in the kernel's own VM, with the
# JIT and without it. Every one of these printed garbage until snprint
# and sprint moved to printfp.c, built with FP: a double passed to a
# variadic function is in a vector register, and a -mgeneral-regs-only
# va_start never saves it. The hosted emulator was always right, so
# only a kernel run shows it. Two "8 passed", one per mode.
if [[ "$(grep -c '^8 passed$' <<<"$SHOUT")" -ge 2 ]]; then
    pass "fltfmt_test: %g, %f, %e, string and real of a string are right in the kernel, JIT and interpreter (8 passed twice)"
else
    fail "fltfmt_test did not report 8 passed with the JIT and without: $(grep -E 'passed|got ' <<<"$SHOUT" | head -4 | tr '\n' ' ')"
fi

# libsec in the kernel against answers made elsewhere (OpenSSL's for
# AES-GCM, NIST's for CBC and SHA-256). The kernel takes the ARMv8 AES,
# PMULL and SHA-256 instructions where ID_AA64ISAR0_EL1 says the core
# has them (QEMU's cortex-a53 and the Pi 5 do; the Pi 3 and 4 do not),
# so this is what checks those paths as the kernel builds them.
if grep -q -- '--- PASS: Libsec/AESGCM' <<<"$SHOUT" && grep -q -- '--- PASS: Libsec/AESCBC' <<<"$SHOUT" \
        && grep -q -- '--- PASS: Libsec/SHA256' <<<"$SHOUT" && ! grep -q -- '--- FAIL: Libsec/' <<<"$SHOUT"; then
    pass "libsec_kat_test: the kernel's AES-GCM, AES-CBC and SHA-256 give OpenSSL's and NIST's answers"
else
    fail "libsec_kat_test did not pass in the kernel: $(grep -aE 'Libsec/|passed' <<<"$SHOUT" | head -6 | tr '\n' ' ')"
fi

# NaN and infinity in the kernel's VM. libkernfp/nan.c took a double as
# two longs -- 64-bit each on this kernel -- so isnan never saw a NaN,
# NaN() was a denormal, Inf() was 0.0, and the Limbo compiler run on a
# board died at startup ("bad canonical NaN"). Two "4 passed": JIT and
# interpreter.
if [[ "$(grep -c '^4 passed$' <<<"$SHOUT")" -ge 2 ]]; then
    pass "nan_test: isnan, the canonical NaN, real of \"NaN\" and \"Inf\", and Infinity's bits are right in the kernel, JIT and interpreter (4 passed twice)"
else
    fail "nan_test did not report 4 passed with the JIT and without: $(grep -aE 'nan_test|passed|FAIL|assert' <<<"$SHOUT" | head -6 | tr '\n' ' ')"
fi

# 150 Limbo threads blocked in sys->sleep at once, so the kernel holds
# 150 concurrent kprocs (os/port/dis.c release() spawns one per blocked
# Prog once the VM's ready queues are both empty). A GUI session with a
# handful of apps and a theme switch hit the old flat limit of 100 and
# every process in the system -- desktop, apps, the soak's own shells
# -- hung on "no procs" until the board was power-cycled. conf.nproc is
# now scaled from RAM, capped at 1000 (os/arm64/main.c).
if grep -q "^PROCSTORM-OK 150$" <<<"$SHOUT"; then
    pass "procstorm: 150 concurrently blocked Limbo threads all complete -- conf.nproc holds more than the 100 that hung the board"
else
    fail "procstorm 150 did not report PROCSTORM-OK 150: no procs table is still too small, or something else hung: $(grep -E 'no procs|PROCSTORM' <<<"$SHOUT" | head -4 | tr '\n' ' ')"
fi

# The per-core clock is readable from the shell, not only asserted at
# boot: one line per core that came up, and the fourth core's line is
# the one that proves the file is not merely core 0 talking about itself.
if grep -q "^cpu3 ticks [0-9][0-9]* idle [0-9][0-9]* intrs [0-9][0-9]* timers [0-9][0-9]*$" <<<"$SHOUT"; then
    pass "/dev/sysstat reports every core's ticks, idle ticks, interrupts and timer callbacks"
else
    fail "/dev/sysstat did not show a line for cpu3"
fi

# Pipelines and command substitution both go through #|. Before the pipe
# device was imported, sysfile.c's kpipe() indexed devtab via
# devno('|', 0) -- and a devno miss with user==0 PANICS, so typing a
# backquote at the shell took the kernel down. Worth a check of its own:
# a shell without pipelines is half a shell, and the failure mode was a
# dead machine rather than an error message.
if grep -v 'echo ' <<<"$SHOUT" | grep -q 'piped-through'; then
    pass "pipelines work (echo | cat)"
else
    fail "pipeline produced no output"
fi

# #e, exercised from the shell rather than merely linked. Setting a
# variable CREATES a file, so this needs both the device and a mount
# point that permits creation: binding it MREPL without MCREATE gives
# "mounted directory forbids creation" on an ordinary assignment, and
# the failed create then took the kernel down with "panic: cclose".
if grep -v 'echo ' <<<"$SHOUT" | grep -q 'env-round-trip'; then
    pass "#e stores and returns a variable through /env"
else
    fail "environment variable did not round-trip through /env"
fi

if grep -q 'subst-count 3' <<<"$SHOUT"; then
    pass "command substitution works (backquote through a pipe)"
else
    fail "command substitution did not return 3 words"
fi

# Inferno's shell keeps if/while/for in loadable modules under
# BUILTINPATH (/dis/sh), not in sh.dis, so a shell without them runs
# commands and pipelines but has no control flow at all -- "for(...)"
# fails looking for ./for. Counts iterations rather than just checking
# the command did not error.
# Count distinct iterations, not lines: the first one shares a line with
# the prompt. The echoed command carries "loop-$i", which does not match
# [abc], so it cannot inflate the count.
if [[ "$(grep -o 'loop-[abc]' <<<"$SHOUT" | sort -u | wc -l | tr -d ' ')" == "3" ]]; then
    pass "shell control flow works (load std, for loop over three items)"
else
    fail "for loop did not produce three iterations"
fi

# #u is the USB device framework -- the kernel half of the split this
# port deliberately kept (host controller and endpoint I/O in the
# kernel, enumeration and class drivers out). /dev/drivers is devcons
# listing devtab, so this asks the running kernel rather than the build.
if grep -q '^#u usb' <<<"$SHOUT"; then
    pass "#u is registered: the USB framework is in the running kernel"
else
    fail "#u missing from /dev/drivers"
fi

# #I is the IP stack. Reading its MIB is a stronger check than the
# device merely existing: DefaultTTL comes from ip_init having run and
# ipifcinit having registered the protocol that owns interfaces, so a
# stack that linked but never initialised would not produce it.
if grep -q '^#I ip' <<<"$SHOUT"; then
    pass "#I is registered: the IP stack is in the running kernel"
else
    fail "#I missing from /dev/drivers"
fi

if grep -q '^DefaultTTL: 255' <<<"$SHOUT"; then
    pass "the IP stack initialised (ipifc reports its MIB)"
else
    fail "#I/ipifc/stats did not report DefaultTTL"
fi

# Loopback configured, end to end: osinit clones an interface, binds
# the loopback medium and assigns 127.0.0.1/8, and this reads back the
# routes that assignment created.
if grep -q '^127\.0\.0\.1 .* 4u ' <<<"$SHOUT"; then
    pass "loopback is configured (127.0.0.1 present as a unicast self route)"
else
    fail "no unicast route for 127.0.0.1"
fi

# The directed broadcast is derived from the route's END ADDRESS -- the
# "ea = sa | ~m" arithmetic that produced 0xffffffff_xxxxxxxx under
# LP64 until iproute.c was fixed. Seeing 127.255.255.255 rather than
# something enormous is that fix confirmed in the running kernel, not
# just in the host test.
if grep -q '^127\.255\.255\.255 ' <<<"$SHOUT"; then
    pass "route end addresses are right (broadcast is 127.255.255.255)"
else
    fail "directed broadcast for 127.0.0.0/8 is wrong or missing"
fi

# A connection with broken seq_lt/seq_gt does not fail outright: it
# reorders or stalls, and that shows up here before it shows up as a
# symptom. OutOfOrder is the counter that means it.
#
# RETRANSMITS ARE NOT. This asked for zero and got it only because the
# harness used to leave QEMU's stdout undrained: the pipe filled, QEMU
# blocked on write, and a frozen guest cannot reach a retransmit timer.
# Draining continuously lets real time pass and two appear -- on
# loopback, where nothing is ever lost, so what expired was the RTO
# while the receiving process waited to be scheduled during a busy boot.
# That measures emulated scheduling latency, not sequence arithmetic,
# and asserting zero on it would be asserting that the test machine is
# never slow.
#
# So it is reported, and only an implausible count fails -- that would
# mean something is genuinely refusing to make progress.
RETRANS="$(sed -n 's/^RetransSegs: \([0-9]*\).*/\1/p' <<<"$SHOUT" | head -1)"
info "TCP RetransSegs: ${RETRANS:-unknown}"
if grep -q '^OutOfOrder: 0' <<<"$SHOUT" && [[ -n "$RETRANS" && "$RETRANS" -lt 10 ]]; then
    pass "TCP sequencing is sound (nothing out of order, $RETRANS retransmit(s))"
else
    fail "TCP reordered segments or retransmitted excessively (OutOfOrder/Retrans=$RETRANS)"
fi

#
# The JIT, measured against itself.
#
#
# tryboot and the boot watchdog, this side of the firmware.
#
# The A/B path is: install the running kernel as tryboot.img, write
# "tryboot" to /dev/sysctl, and the firmware boots the [tryboot]
# section of config.txt exactly once -- a different kernel file and a
# command line carrying the word "tryboot". That word is what makes the
# kernel arm the boot watchdog in kmain and osinit print the promotion
# step; "booted" on /dev/sysctl releases the watchdog once the shell is
# loaded. See os/bcm/board.c and the README's "Working on the board
# without moving the card".
#
# What QEMU can and cannot show here is settled by two facts about its
# model, both read in the source (hw/misc/bcm2835_powermgt.c and
# bcm2835_property.c, v8.2) and confirmed by the boots below:
#
#   - PM_WDOG is stored and never counted down, and a write to PM_RSTC
#     with the full-reset WRCFG resets the machine on the spot. So a
#     candidate boot under QEMU prints "wdog: armed" and is reset by
#     the arming write itself, and boots again, for ever. That is
#     asserted below as at least two boot banners in eight seconds. It
#     proves the write reached the PM block with the right password
#     and bits -- a wrong password is dropped without a reset -- and
#     nothing about the countdown or the reload from the clock tick,
#     which only the board can show (README: "wdogtest").
#
#   - The property mailbox sets the response bit on every tag, known
#     or not, so "firmware acknowledged reboot flags" is what the
#     message round trip looks like and not the firmware's opinion.
#
# Because arming under QEMU is a reset, the candidate boot that runs
# to the shell -- osinit recognising the word, printing the promotion
# step, and writing "booted" -- is driven with "nowatchdog" on the same
# command line, which is the word a kernel under a debugger uses. A
# variant image that skips the release and must reset at the budget
# would be the natural third check; it is not here because the model
# has no budget to reach, and a check that cannot fail is not one.
# For the same reason nothing here exercises the reload -- the tick's
# or microdelay's poll for the interrupts-masked half of kmain -- nor
# the unreadable-command-line arming: -append is short, and QEMU
# answers GET_COMMAND_LINE. Those are board results (README).
#
WDOUT="$(boot_kernel "$BUILD/$PLAT-kernel.img" 8 tryboot)"
OUT_SAVED="$OUT"; OUT="$WDOUT"
check "boot: command line: tryboot"  "-append reaches the kernel as the firmware command line"
check "wdog: armed, 90 s boot budget; a hang resets to config.txt's kernel" \
      "a candidate boot arms the boot watchdog before the MMU is on"
nboot="$(grep -c 'InferNode bare-metal' <<<"$WDOUT")"
if [[ "$nboot" -ge 2 ]]; then
    pass "the arming write reached the PM block with the password and WRCFG bits (QEMU resets on it: $nboot boots in 8s)"
else
    fail "the arming write did not reset QEMU's PM model ($nboot boot banner(s) in 8s)"
fi
OUT="$OUT_SAVED"

# 45 seconds: the shell is loaded at about 12s under emulation, and the
# release line follows it directly; the rest is margin for a busy host.
CANDOUT="$(boot_kernel "$BUILD/$PLAT-kernel.img" 45 "tryboot nowatchdog")"
OUT_SAVED="$OUT"; OUT="$CANDOUT"
check "wdog: not armed (nowatchdog on the command line)" "nowatchdog overrides a candidate's arming"
check "init: bootargs: tryboot nowatchdog" "osinit reads the command line through #B/bootargs"
check "init: CANDIDATE kernel: this boot came from the tryboot configuration" "osinit recognises a candidate boot"
check "init: to keep it:     mv /n/dos/tryboot.img /n/dos/infernode8.img" "osinit prints the promotion step, from a candidate name"
check "wdog: boot complete; no watchdog was armed" "the candidate's booted handshake reaches the board hook"
OUT="$OUT_SAVED"

# "tryboot" typed at the shell. The reset is asserted the only way a
# reset can be from outside: the boot banner appears a second time.
# shell_session waits up to 30s for a drain marker the reset machine
# never echoes, which is what gives the second boot time to print.
#
# Honest accounting: of these three, only the middle one is new with
# the mailbox handshake. The first line and the reset were already
# there when boardtryboot set a PM_RSTS bit -- notyet.c's print and
# the PM_RSTC full reset predate the change -- so those two PIN the
# path from /dev/sysctl to the PM block against regression rather than
# test the fix; and the middle one shows only that the tag message was
# well formed, since QEMU acknowledges every tag. Nothing QEMU prints
# distinguishes the SET_REBOOT_FLAGS tag from the old PM_RSTS write,
# and this block does not pretend otherwise.
TBOUT="$(shell_session "$BUILD/$PLAT-kernel.img" 'echo tryboot > /dev/sysctl')"
TBOUT="$(tr -d '\r' <<<"$TBOUT")"
printf '%s\n' "$TBOUT" > "$BUILD/$PLAT-shell-tryboot.txt"
OUT_SAVED="$OUT"; OUT="$TBOUT"
check "tryboot: resetting; next boot is the CANDIDATE kernel" \
      "tryboot on /dev/sysctl reaches the board's reset path (pre-existing path, pinned)"
check "tryboot: firmware acknowledged reboot flags 0x1 (tryboot)" \
      "the reboot-flags tag round-trips the mailbox (the firmware's real answer is a board result)"
nboot="$(grep -c 'InferNode bare-metal' <<<"$TBOUT")"
if [[ "$nboot" -ge 2 ]]; then
    pass "tryboot reset the machine: it booted again ($nboot banners; pre-existing reset, pinned)"
else
    fail "tryboot did not reset the machine ($nboot boot banner(s))"
fi
OUT="$OUT_SAVED"

# Build a second image differing ONLY by -DCFLAG=0 and compare the same
# fixed arithmetic loop. Two things are being checked and they are not
# the same: that compiled code computes the RIGHT ANSWER (the accumulator
# must match the interpreter's bit for bit), and that it is faster.
#
# A JIT that is merely fast is a miscompilation waiting to be found.
JITMS="$(grep -o 'bench: [0-9]* iterations in [0-9]* ms (acc=-*[0-9]*)' <<<"$OUT" | head -1)"
if build_kernel "$BUILD/$PLAT-nojit.img" "" "-DCFLAG=0"; then
    NOJITOUT="$(boot_kernel "$BUILD/$PLAT-nojit.img" 90 "" "jit: stress ends")"
    NOJITMS="$(grep -o 'bench: [0-9]* iterations in [0-9]* ms (acc=-*[0-9]*)' <<<"$NOJITOUT" | head -1)"
    info "JIT:    $JITMS"
    info "no JIT: $NOJITMS"

    jms="$(sed -n 's/.* in \([0-9]*\) ms.*/\1/p' <<<"$JITMS")"
    nms="$(sed -n 's/.* in \([0-9]*\) ms.*/\1/p' <<<"$NOJITMS")"
    jacc="$(sed -n 's/.*acc=\(-*[0-9]*\).*/\1/p' <<<"$JITMS")"
    nacc="$(sed -n 's/.*acc=\(-*[0-9]*\).*/\1/p' <<<"$NOJITMS")"

    if [[ -n "$jacc" && "$jacc" == "$nacc" ]]; then
        pass "compiled code computes the same result as the interpreter (acc=$jacc)"
    else
        fail "JIT and interpreter disagree: JIT acc=$jacc interpreter acc=$nacc"
    fi

    if [[ -n "$jms" && -n "$nms" && "$jms" -gt 0 && "$nms" -gt "$jms" ]]; then
        pass "compiled Dis is faster than interpreted (${nms}ms -> ${jms}ms, $((nms / jms))x)"
    else
        fail "JIT not faster: interpreter ${nms}ms vs JIT ${jms}ms"
    fi

    #
    # Per opcode class, by the standard method.
    #
    # The single benchmark above is one arithmetic loop -- six opcodes.
    # These seven classes cover the places a miscompilation actually
    # hides: 64-bit arithmetic, floating point, arrays, strings, deep
    # calls, channels. Each is sampled several times and reports its
    # MINIMUM, because every disturbance makes a sample longer and never
    # shorter, so the minimum is the closest thing to the cost of the
    # work itself.
    #
    # The CHECKSUM is what is asserted. A class whose compiled result
    # differs from the interpreted one is a miscompilation, and it is
    # named rather than reported as "something, somewhere, is wrong".
    # The times are recorded for the log; they are not a pass condition,
    # because a machine that is busy is not a machine that is broken.
    #
    jitclasses=0
    jitbad=0
    while read -r cls jsum jmin; do
        [[ -z "$cls" ]] && continue
        nline="$(grep -oE "jit: $cls [0-9a-f]{8} min [0-9]+" <<<"$NOJITOUT" | head -1)"
        nsum="$(awk '{print $3}' <<<"$nline")"
        nmin="$(awk '{print $5}' <<<"$nline")"
        jitclasses=$((jitclasses+1))
        if [[ -z "$nsum" ]]; then
            fail "class '$cls' produced no interpreter result to compare against"
            jitbad=$((jitbad+1))
        elif [[ "$jsum" != "$nsum" ]]; then
            fail "JIT miscompiles '$cls': compiled $jsum, interpreted $nsum"
            jitbad=$((jitbad+1))
        else
            info "  $cls: JIT ${jmin}us, interpreter ${nmin}us"
        fi
    done < <(grep -oE 'jit: [a-z]+ [0-9a-f]{8} min [0-9]+' <<<"$OUT" \
             | awk '{print $2, $3, $5}')

    if [[ "$jitclasses" -ge 7 && "$jitbad" -eq 0 ]]; then
        pass "all $jitclasses opcode classes compile to the same results as the interpreter"
    else
        fail "opcode class comparison incomplete or wrong ($jitclasses classes, $jitbad bad)"
    fi

    if grep -q 'jit: measurement overhead' <<<"$OUT"; then
        pass "the benchmark measures its own overhead before measuring anything else"
    else
        fail "no measurement-overhead baseline was taken"
    fi
else
    fail "the JIT-off comparison kernel failed to build"
fi

# Destructors run in compiled code. The opcode classes above compute
# the right ANSWERS; this is about what compiled code does when it
# drops a reference. comp-arm64.c's macfrp() used to branch on the nil
# check's flags and never reach rdestroy, so "fd = nil" closed nothing
# and every dropped fd waited for the collector -- the reason etherusb
# once needed a sys->dup of #c/null to free its endpoints for #l.
# osinit drops a pipe's write end two ways (assignment, and a local
# going out of scope with its frame) and reads the other end; EOF
# within two seconds means the destructor ran at the drop. The main
# boot runs with the JIT on, so these lines come from compiled code.
check "init: fd: dropped fd closed its pipe"           "compiled code runs the FD destructor when the last reference is assigned away"
check "init: fd: fd dropped on return closed its pipe" "compiled code runs the FD destructor when a frame holding the last reference returns"

check "pool: smprint/strdup OK"       "libkern allocator-dependent entry points work"

check "libk: mem/str OK"              "libkern mem/str primitives work"
check "snprint OK"                    "Plan 9 fmt engine formats correctly under LP64"

check "arch: _tas OK"                 "_tas implements test-and-set"
check "spl OK"                        "spl returns the previous level rather than assuming"

check "clk:  cntfrq [0-9]"            "generic timer reports a frequency"
    check "clocks AGREE"              "generic timer agrees with the 1MHz system timer"
check "clk:  irq firing"              "timer interrupts are delivered"

    check "fb:   [0-9]"               "framebuffer allocated"

    # The touch panel: QEMU implements neither firmware tag, so the
    # kernel must say there is no panel (and say what the firmware
    # answered), refuse to serve /dev/touch, and the driver must notice
    # the file is absent and exit -- rather than any of them inventing
    # a panel. The driver's line carries the %r suffix, hence the colon.
    check "touch: no panel ("          "the kernel reports no touch panel, with the firmware's answer"
    check "touch: no panel: "          "the touch driver finds /dev/touch absent and exits"
    refute "touch: buffer at"          "nothing claims a touch buffer under emulation"
    check "test pattern drawn"        "framebuffer written without faulting"

#
# 3a. The framebuffer actually contains what was drawn.
#
#     Allocating a framebuffer and writing to it can both "succeed" while
#     nothing reaches the display -- wrong pitch, wrong base, wrong
#     channel order. Pull the real framebuffer back out of QEMU with a
#     QMP screendump and check pixel values against the pattern kmain
#     draws. This is the only check here that would catch a byte-order
#     regression, which is otherwise invisible from the console.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$BUILD/$PLAT-screen.ppm" <<'PYEOF' > "$BUILD/$PLAT-pixels.txt" 2>&1
import subprocess, socket, time, json, os, sys
qemu, img, ppm = sys.argv[1], sys.argv[2], sys.argv[3]

# A free-ish high port; QMP over TCP because the AF_UNIX path limit
# (~104 chars) is easy to exceed under a temp dir.
QMP = os.path.join(os.environ["QMPDIR"], "0")   # this run's own socket
def qmpconn(timeout=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(QMP); return s
p = subprocess.Popen([qemu, "-M", "raspi3b", "-kernel", img,
                      "-display", "none", "-serial", "null",
                      "-qmp", f"unix:{QMP},server=on,wait=off"],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    deadline = time.time() + 15
    s = None
    while time.time() < deadline:
        try:
            s = qmpconn(1); break
        except OSError:
            time.sleep(0.3)
    if s is None:
        print("SKIP no QMP"); sys.exit(0)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()

    # Dump the screen until the console has drawn a page or 25 s have
    # passed. A fixed delay here was the harness's own flake: under a
    # loaded host the same kernel had drawn one line at the 3 s mark
    # and a page a few seconds later, and the check read the one line
    # as "nothing legible".
    BG = (0x10, 0x10, 0x18)
    FG = (0xC8, 0xC8, 0xC8)
    w = h = nbg = nfg = 0
    rows = set()
    deadline = time.time() + 25
    while True:
        time.sleep(1)
        if os.path.exists(ppm):
            os.unlink(ppm)
        f.write(json.dumps({"execute": "screendump",
                            "arguments": {"filename": ppm}}) + "\n"); f.flush()
        f.readline()
        if os.path.exists(ppm):
            d = open(ppm, "rb").read()
            parts = d.split(b"\n", 3)
            if parts[0] == b"P6":
                w, h = map(int, parts[1].split()); px = parts[3]
                nbg = nfg = 0
                rows = set()
                for y in range(h):
                    for x in range(0, w, 2):        # every other column is plenty
                        o = (y*w + x)*3
                        c = tuple(px[o:o+3])
                        if c == BG:
                            nbg += 1
                        elif c == FG:
                            nfg += 1
                            rows.add(y)
                if nfg >= 500 and len(rows) >= 32:
                    break
        if time.time() > deadline:
            break
    s.close()
finally:
    p.kill(); p.communicate()

if not os.path.exists(ppm):
    print("SKIP no screendump"); sys.exit(0)
if w == 0:
    print("SKIP not a P6 ppm"); sys.exit(0)

# The console has taken the screen, so the boot test pattern is gone --
# correctly: a console clears what was there. What replaces the pattern
# check proves strictly more.
#
# Background colour still proves CHANNEL ORDER on its own: 0x101018 is
# asymmetric across the three channels, so a swap reads 0x181010 and is
# caught. Glyph pixels prove the font rendered and that pitch and base
# put it where it belongs -- which the pattern also proved, except that
# a console exercises far more of the path to get there.
bad = []
if nbg < (w // 2) * h // 4:
    bad.append(f"background {BG} covers only {nbg} sampled pixels")
if nfg < 500:
    bad.append(f"only {nfg} text pixels -- console drew nothing legible")
if len(rows) < 32:
    bad.append(f"text spans {len(rows)} scanlines -- expected many lines")

print("DIMS %dx%d bg=%d fg=%d rows=%d" % (w, h, nbg, nfg, len(rows)))
print("OK" if not bad else "BAD " + "; ".join(bad))
PYEOF

PIXOUT="$(cat "$BUILD/$PLAT-pixels.txt")"
info "$PIXOUT"
if grep -q '^SKIP' <<<"$PIXOUT"; then
    skip "framebuffer pixel check ($(grep '^SKIP' <<<"$PIXOUT"))"
elif grep -q '^OK' <<<"$PIXOUT"; then
    pass "the console rendered text (correct pitch, base, channel order and font)"
else
    fail "framebuffer contents wrong: $(grep '^BAD' <<<"$PIXOUT")"
fi

#
# 3b. Scrolling by copying the pixels, never by moving the window.
#
#     The console used to scroll by moving the GPU's scanout window down
#     a buffer twice the screen's height, and the draw device then had
#     to paint where the window was left. On real firmware the window
#     did not reliably go where it was told: a login screen painted 80
#     rows below what a 1280x800 HDMI panel on a 3B+ showed, with
#     console text above it and the cursor off the touch. So the buffer
#     is now the screen's size, the window stays at 0,0, and the console
#     copies. What is checked is that design: the console says it
#     copies, and the allocation the firmware returned has no room for
#     the window to be anywhere else.
#
check "console on display 0, .*(scroll by copy)" "the console scrolls by copying, not by moving the scanout window"
refute "scroll by GPU offset"                     "nothing moves the scanout window"
fbline="$(grep -aoE 'fb:   [0-9]+x[0-9]+x32 pitch=[0-9]+ base=0x[0-9a-f]+ size=[0-9]+' <<<"$OUT" | head -1)"
if [[ -z "$fbline" ]]; then
    fail "no framebuffer allocation line in the boot log"
else
    fbh="$(sed -E 's/fb:   [0-9]+x([0-9]+)x32.*/\1/' <<<"$fbline")"
    fbpitch="$(sed -E 's/.*pitch=([0-9]+).*/\1/' <<<"$fbline")"
    fbsize="$(sed -E 's/.*size=([0-9]+).*/\1/' <<<"$fbline")"
    if [[ "$fbsize" -lt $((fbpitch * fbh * 2)) ]]; then
        pass "the framebuffer is the screen's size, not taller: nowhere for the window to move ($fbline)"
    else
        fail "the framebuffer is still at least twice the screen's height: $fbline"
    fi
fi

#
# 2f. The shell can actually run commands.
#
#     A command that is missing from the image does NOT report itself
#     missing. $path already defaults to (/dis .), so the shell tries
#     /dis/date.dis, then ./date, and reports the LAST one -- "'./date'
#     file does not exist" -- which reads like a broken shell rather
#     than an image that was never given a date command. Being in the
#     manifest is also not enough: a command whose library is absent is
#     found and then fails to LOAD, which is a third distinct error.
#
#     So run them. Each check below is a command doing its job, which is
#     the only form of this that cannot pass while the machine is
#     unusable.
#
# "#/dis", not "/dis": the root filesystem is compiled into the kernel
# and served by the root DEVICE, so a path under it names that device.
# That prefix is correct and worth asserting rather than trimming.
if grep -qE '^#?/dis$' <<<"$SHOUT"; then
    pass "cd changes directory and pwd reports it"
else
    fail "cd or pwd did not work"
fi

if grep -qE '^(Sun|Mon|Tue|Wed|Thu|Fri|Sat) ' <<<"$SHOUT"; then
    pass "date runs and prints a date"
else
    fail "date did not run (is /dis/date.dis in the image?)"
fi

if grep -q '^see-me$' <<<"$SHOUT"; then
    pass "basename runs"
else
    fail "basename did not run"
fi

# wc on "one two three" is 1 line, 3 words, 14 bytes.
if grep -qE '^ *1 +3 +14' <<<"$SHOUT"; then
    pass "a pipeline works (echo into wc counts correctly)"
else
    fail "echo | wc did not produce the right counts"
fi

if grep -q 'slept-ok' <<<"$SHOUT"; then
    pass "sleep runs and returns"
else
    fail "sleep did not run"
fi

if grep -qE '^(bind|mount) ' <<<"$SHOUT"; then
    pass "ns prints the namespace"
else
    fail "ns did not print a namespace"
fi

if grep -q 'grep-found-it' <<<"$SHOUT"; then
    pass "grep runs and matches"
else
    fail "grep did not run"
fi

if grep -v 'echo ' <<<"$SHOUT" | grep -q 'loop2-y'; then
    pass "control flow works without typing 'load std' first (the profile ran)"
else
    fail "for(){} did not run -- /lib/sh/profile did not load std"
fi

#
# 3a'. The firmware GPIO expander as pins 128..135 of #G.
#
#     The radios' power enables and the Ethernet chip's reset are on a
#     GPIO expander the firmware drives over I2C; they are pins in the
#     same directory, with the same two files, numbered as the firmware
#     numbers them. 128 is BT_ON and belongs to a program (bt9p); 129
#     is WL_ON and belongs to ether4330, which claims it, so it reads
#     but refuses writes -- the same refusal the console pins make.
#     QEMU accepts the set tag and answers no get, so a level reads "?"
#     until something is written and the last write afterwards; on a
#     board the firmware answers and the "?" never appears.
#
R="$(reply_to "$SHOUT" "ls '#G/gpio/128' '#G/gpio/135'")"
if grep -q '#G/gpio/135/level' <<<"$R"; then
    pass "expander lines are pins 128..135 in #G/gpio, each with ctl and level"
else
    fail "#G/gpio/128 and 135 did not list as pin directories -- $(tr '\n' ' ' <<<"$R")"
fi
# A listing names every pin: gpiogen gave devdir a name in a buffer on
# its own stack, and devdir keeps the pointer, so by the time the
# directory was packed the names were whatever the stack held next.
# A walk to a pin by name compared it sooner and mostly got away with it.
R="$(reply_to "$SHOUT" "ls '#G/gpio'")"
ng="$(tr -d '\r' <<<"$R" | grep -cE '^#G/gpio/([0-9]|[1-4][0-9]|5[0-3]|12[89]|13[0-5])$')"
if [[ "$ng" -eq 62 ]]; then
    pass "ls '#G/gpio' names all 62 pins, 0..53 and 128..135 (a name devdir keeps outlives the generator)"
else
    fail "ls '#G/gpio' named $ng of 62 pins: $(head -4 <<<"$R" | tr '\n' ' ')"
fi
R="$(reply_to "$SHOUT" "ls '#G/gpio/136'")"
if grep -q 'does not exist\|file does not exist\|not found' <<<"$R"; then
    pass "the expander stops at 135: #G/gpio/136 does not exist"
else
    fail "#G/gpio/136 should not exist -- $(tr '\n' ' ' <<<"$R")"
fi
R="$(reply_to "$SHOUT" "cat '#G/gpio/128/level'" 1)"
if grep -qx '?' <<<"$R"; then
    pass "an expander level the firmware will not report and nothing has written reads as ?"
else
    fail "#G/gpio/128/level did not read ? before the first write under QEMU -- $(tr '\n' ' ' <<<"$R")"
fi
R="$(reply_to "$SHOUT" "cat '#G/gpio/128/level'" 2)"
if grep -qx '1' <<<"$R"; then
    pass "writing 1 to #G/gpio/128/level (BT_ON) goes to the firmware and reads back"
else
    fail "#G/gpio/128/level did not read 1 after the write -- $(tr '\n' ' ' <<<"$R")"
fi
R="$(reply_to "$SHOUT" "echo 0 > '#G/gpio/129/level'")"
if grep -q 'in use by ether4330' <<<"$R"; then
    pass "#G/gpio/129 (WL_ON) is claimed by ether4330: the radio's power cannot be pulled from under its driver"
else
    fail "a write to #G/gpio/129/level was not refused as ether4330's -- $(tr '\n' ' ' <<<"$R")"
fi
R="$(reply_to "$SHOUT" "echo function out > '#G/gpio/128/ctl'")"
if grep -q 'no function select' <<<"$R"; then
    pass "an expander line's ctl refuses function/pull truthfully: the hardware has neither"
else
    fail "#G/gpio/128/ctl did not refuse a function write -- $(tr '\n' ' ' <<<"$R")"
fi
R="$(reply_to "$SHOUT" "cat '#G/gpio/129/ctl'")"
if grep -q '^function \(unknown\|out\|in\)$' <<<"$R"; then
    pass "an expander line's ctl reads its configuration as the firmware reports it (or unknown, under QEMU)"
else
    fail "#G/gpio/129/ctl did not read as a function/pull report -- $(tr '\n' ' ' <<<"$R")"
fi

#
# 3b. Serial ports as files, and the radio's UART as #H.
#
#     #t has the board's serial ports. Its eia0 is the mini-UART the
#     shell above was typed at; this session was typed at it too, byte
#     by byte through the receive interrupt rather than the 10ms poll it
#     replaced. The PL011 is not in #t: on a Pi 3, a 3B+ and a Zero 2 W
#     it is wired to the radio, and it is #H's (#1330, hci(3)). Until
#     then it was eia0, and a program opening eia0 for a GPS took the
#     radio's line.
#
#     Here the PL011 goes to a socket with a fake controller on it
#     (pl011_session, PL011PEER=hci) that answers each H4 command with a
#     Command Complete. bt9p runs on /dev/hci0/data and brings it up:
#     whole packets out through #H, whole events back, the line set to
#     the ROM's rate first, and no byte lost or out of frame.
#
#     The long echo is the burst check. The old polled console lost
#     everything past the 16-byte FIFO of anything a script sent at it
#     (AGENTS.md); QEMU's chardev never overran it, so this cannot fail
#     here for that reason, but it pins the interrupt path taking a
#     whole line, and it is the assertion to run on the board.
#
LONGLINE="burst-0123456789abcdefghijklmnopqrstuvwxyz-0123456789abcdefghijklmnopqrstuvwxyz-0123456789abcdefghijklmnopqrstuvwxyz-0123456789abcdefghijklmnopqrstuvwxyz-end"
export PL011PEER=hci
PLOUT="$(pl011_session "$BUILD/$PLAT-kernel.img" \
        "bind -a '#t' /dev" \
        'ls /dev/eia0 /dev/eia0ctl /dev/eia0status' \
        'ls /dev/eia1' \
        'cat /dev/eia0status' \
        "bind -a '#H' /dev" \
        'ls /dev/hci0' \
        '@4 bt9p -t /dev/hci0/data' \
        '@8 echo up > /net/bt/ctl' \
        'cat /net/bt/status' \
        'cat /dev/hci0/status' \
        "echo $LONGLINE" \
        'echo 0 > /dev/jit; /dis/echo.dis JIT-TO-INTERP-HANDOFF-OK; echo 1 > /dev/jit' \
        'ls -d /mnt/mntprobe; /dis/echo.dis MNT-PROBE-DONE')"
unset PL011PEER
PLOUT="$(tr -d '\r' <<<"$PLOUT")"
printf '%s\n' "$PLOUT" > "$BUILD/$PLAT-shell-pl011.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- #t and #H session ---"; echo "$PLOUT"; }

OUT_SAVED="$OUT"; OUT="$PLOUT"
check "/dev/eia0status"                 "#t binds at /dev: eia0 (the mini-UART) with ctl and status files"
if grep -q "eia1.*does not exist" <<<"$PLOUT"; then
    pass "#t has no second port: the PL011 is not in #t (#1330)"
else
    fail "#t still serves an eia1: the PL011 is in #t as well as #H"
fi
if grep -q '^b115200 c0 d0 e0 l8 m0 pn r1 s1' <<<"$PLOUT"; then
    pass "eia0status describes the console: 115200 8n1, no flow control"
else
    fail "eia0status did not read back as the console's settings"
fi
if grep -q '^/dev/hci0/data' <<<"$PLOUT" && grep -q '^/dev/hci0/ctl' <<<"$PLOUT" && grep -q '^/dev/hci0/status' <<<"$PLOUT"; then
    pass "#H serves hci0: data, ctl and status"
else
    fail "#H did not list hci0's data, ctl and status"
fi
if grep -q '^transport pl011' <<<"$PLOUT" && grep -q '^baud 115200' <<<"$PLOUT" && grep -q '^flow on' <<<"$PLOUT"; then
    pass "hci0's status: the PL011 at the ROM's 115200, flow control on"
else
    fail "hci0's status did not say pl011, 115200 and flow on: $(grep -E '^(transport|baud|flow) ' <<<"$PLOUT" | tr '\n' ' ')"
fi
if grep -q '^clock 48000000' <<<"$PLOUT"; then
    pass "the PL011 disbelieved QEMU's 3MHz UART clock and used the firmware default (48MHz)"
else
    fail "hci0's clock is not the firmware default 48MHz: $(grep -E '^clock ' <<<"$PLOUT")"
fi
if grep -q '^up 1' <<<"$PLOUT" && grep -q '^addr b8:27:eb:00:00:42' <<<"$PLOUT"; then
    pass "bt9p brought the controller up through #H: up, and the address the controller gave"
else
    fail "bt9p on /dev/hci0/data did not come up with the controller's address: $(grep -E '^(up|addr) ' <<<"$PLOUT" | tr '\n' ' ')"
fi
# every command bt9p wrote was one packet out, and each Command Complete
# one packet in: the device's counts and the peer's agree, nothing lost
TX=$(grep -o '^tx [0-9]*' <<<"$PLOUT" | tail -1 | cut -d' ' -f2)
RX=$(grep -o '^rx [0-9]*' <<<"$PLOUT" | tail -1 | cut -d' ' -f2)
NP=$(grep -o 'PL011-PEER-ANSWERED: [0-9]*' <<<"$PLOUT" | grep -o '[0-9]*$')
if [[ -n "$TX" && "$TX" -ge 5 && "$TX" == "$NP" && "$RX" == "$NP" ]] && grep -q '^lost 0' <<<"$PLOUT" && grep -q '^badtype 0' <<<"$PLOUT"; then
    pass "#H framed every packet: $TX commands out, $RX events in, the peer answered $NP; none lost, none out of frame"
else
    fail "#H's counts and the peer's disagree: tx=$TX rx=$RX peer=$NP; $(grep -E '^(lost|badtype) ' <<<"$PLOUT" | tr '\n' ' ')"
fi
if [[ "$(grep -c "$LONGLINE" <<<"$PLOUT")" -ge 2 ]]; then
    pass "a ${#LONGLINE}-byte line typed at the console arrived intact through the receive interrupt (echo and output)"
else
    fail "the long line typed at the console did not come back whole (got $(grep -c "$LONGLINE" <<<"$PLOUT") copies, wanted 2)"
fi
# The JIT switched off at run time, then a module loaded interpreted and
# called from the still-compiled shell. The arm64 JIT branched into that
# module's bytecode as if it were code: a kernel panic on the board, found
# by the benchmark's interpreter runs (#687). The kernel must print the
# module's line, not reset.
if [[ "$(grep -c '^JIT-TO-INTERP-HANDOFF-OK' <<<"$PLOUT")" -ge 1 ]]; then
    pass "a compiled module calls an interpreted one: the JIT hands off to the interpreter instead of branching into bytecode (#687)"
else
    fail "no output from an interpreted module called after 'echo 0 > /dev/jit' (#687: the kernel panicked here before the fix)"
fi
# A program that serves a tree opens its own mount point under /mnt
# before mounting on it, as it does on the hosted emulator. The kernel's
# root is read only, so osinit mounts mntgen after /mnt and a new name
# appears there on reference; before that, matrix's /mnt/matrix did not
# exist and it died before drawing (#713).
if grep -q '^/mnt/mntprobe' <<<"$PLOUT"; then
    pass "a name under /mnt appears on reference: mntgen serves programs' own mount points (#713)"
else
    fail "ls -d /mnt/mntprobe found nothing: no mntgen on /mnt (#713: matrix cannot mount at /mnt/matrix)"
fi
OUT="$OUT_SAVED"

#
# 3c. A USB keyboard, enumerated and typed on.
#
#     This is the regression guard for the failure that cost an entire
#     evening, and it is worth saying exactly what it catches, because
#     nothing else here does.
#
#     The keyboard is a LOW-SPEED device behind a hub, so every transfer
#     to it is a split transaction -- and a split that goes wrong does
#     not report an error. It returns 0x55 repeating, alternating bits,
#     a bus sampled at the wrong rate, and the caller takes that for a
#     descriptor: a configuration value of 85, an interface class of 85,
#     no driver matched, and a boot log that reads as success. Three
#     separate mistakes in the split state machine presented that way,
#     and each was found by a person typing at a board and getting
#     nothing back.
#
#     QEMU will attach one (-device usb-kbd) and its dwc2 model carries
#     the whole path: enumeration, the HID boot interface, the interrupt
#     endpoint, and the driver. So the whole path can be asserted here
#     instead.
#
SAVEDARGS="$QEMUARGS"
QEMUARGS="$QEMUARGS -device usb-kbd"
KBDOUT="$(boot_kernel "$BUILD/$PLAT-kernel.img" 22)"
QEMUARGS="$SAVEDARGS"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- usb keyboard boot ---"; echo "$KBDOUT"; }

OUT_SAVED="$OUT"; OUT="$KBDOUT"
check "class 3.1.1"                 "a HID boot keyboard interface is found on the bus"
check "kbdusb: .* ready on endpoint" "the keyboard driver claims it and opens its interrupt endpoint"

# The specific corruption, named. A descriptor read that returns 0x55
# yields these exact numbers, and asserting their ABSENCE is what makes
# this test fail for the reason it was written rather than for some
# other one.
refute "class 85"                   "no descriptor read returned 0x55 garbage"
refute "value 85"                   "no configuration was selected from a corrupt descriptor"
refute "is not one"                 "no descriptor had to be rejected as malformed"
refute "configuration unreadable"   "every device configuration was readable"
OUT="$OUT_SAVED"

#
#     Detaching a device twice.
#
#     osinit writes "detach" once when a hub port empties. devusb's
#     CMdetach runs a release loop that drops the file system's one
#     reference to each endpoint, and a second pass through it drops
#     references the open files hold, freeing endpoints under their
#     owners. Two writers that arrive TOGETHER both used to run it; the
#     transition to Ddetach is now made under epslck so only one does.
#
#     This check does not reach that race, and is not claimed to: two
#     writes typed one after the other are serial, and the second is
#     turned away by ctlwrite's pre-existing Ddetach check before epctl
#     is called -- so this passes on the unfixed kernel too. What it
#     pins is the contract the fix depends on, which nothing else
#     asserted: a detach written at the shell reaches the driver, which
#     exits once; a second write down the SAME open fd (typed as one
#     block, so it reaches the device rather than a path that has gone)
#     is refused with the device's own error and not "i/o error"; and
#     the shell still answers. The compare-and-set itself is verified
#     by inspection only -- there is one assignment of Ddetach in the
#     tree, and epslck is taken in process context with no other lock
#     held. The keyboard is the victim because it is the device the
#     machine can spare.
#
#     The sleep first is not padding. The prompt appears while the hub
#     walk is still powering ports, and a detach typed then reaches a
#     device the driver has not yet opened: the endpoint is freed under
#     kbdusb's own open, which is a different failure from the one this
#     is written to catch. Fifteen seconds is what the keyboard boot
#     check above allows the driver, with margin.
#
KBDEP="$(grep -oE 'kbdusb: ep[0-9]+\.0 ready' <<<"$KBDOUT" | head -1 | sed 's/kbdusb: //;s/ ready//')"
if [[ -n "$KBDEP" ]]; then
    SAVEDARGS="$QEMUARGS"
    QEMUARGS="$QEMUARGS -device usb-kbd"
    # Wait for the keyboard's endpoint to exist rather than for a
    # fixed fifteen seconds: enumeration is a bus walk plus a 1 Hz hub
    # poll plus the driver's start, and on a loaded host it has taken
    # longer than the guess, at which point the detach went to a file
    # that was not there yet and the check blamed the driver.
    DETOUT="$(shell_session "$BUILD/$PLAT-kernel.img" \
            'path=(/dis .)' \
            'load std' \
            "while {! ftest -e /usb/usb/$KBDEP/ctl} {sleep 1}" \
            'sleep 3' \
            "{echo detach; echo detach} > /usb/usb/$KBDEP/ctl" \
            'echo detach-twice-survived' \
            "cat /usb/usb/$KBDEP/ctl")"
    QEMUARGS="$SAVEDARGS"
    DETOUT="$(tr -d '\r' <<<"$DETOUT")"
    printf '%s\n' "$DETOUT" > "$BUILD/$PLAT-shell-detach.txt"
    [[ "$VERBOSE" -eq 1 ]] && { echo "  --- double detach ---"; echo "$DETOUT"; }
    if grep -q "kbdusb: $KBDEP detached" <<<"$DETOUT"; then
        pass "detach written at the shell detaches the keyboard and its driver exits"
    else
        fail "the first detach of $KBDEP did not reach the driver"
    fi
    # Refused with the device's own error, not "i/o error": that would
    # mean the endpoint had been freed between the two writes, i.e.
    # nobody -- not even the driver -- still held it.
    if grep -q 'echo: write error: device is detached' <<<"$DETOUT" \
       && grep -v 'echo ' <<<"$DETOUT" | grep -q 'detach-twice-survived' \
       && ! grep -qi 'panic' <<<"$DETOUT"; then
        pass "a second detach of the same device is refused and the machine carries on"
    else
        fail "the second detach of $KBDEP was not refused cleanly"
    fi
else
    skip "double detach (no keyboard endpoint name in the keyboard boot)"
fi

#
# 3d. A keystroke, from the HID device to the shell.
#
#     3c proves the keyboard is found and claimed. It does NOT prove a
#     key press survives the trip, and that is the part that kept
#     breaking: the driver was ready, the endpoint was open, and the
#     transfers still returned nothing usable -- or returned the same
#     report eight times, or wrote past the end of the buffer.
#
#     So press keys. QEMU's input-send-event drives the emulated HID
#     device exactly as a finger would, and the assertion is made at the
#     far end: the SHELL runs what was typed and prints the result. Every
#     stage is on that path -- split interrupt transfer, report decode,
#     /dev/keyboard, the line discipline, the shell.
#
#     The path is set over the serial line first, deliberately. That is
#     setup, not the thing under test, and typing it on the emulated
#     keyboard would make a failure anywhere in setup look like a
#     keyboard fault.
#
#     Compose is tested the same way and for the same reason: it is
#     invisible on the panel unless the console can draw the rune, so
#     asserting it here -- where the shell echoes the composed character
#     back as UTF-8 -- separates "compose is broken" from "the font has
#     no glyph". Alt then apostrophe then e is U+00E9, which is C3 A9.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$QEMUARGS" <<'PYEOF' > "$BUILD/$PLAT-keys.txt" 2>&1
import subprocess, socket, json, time, sys, threading, os
qemu, img, extra = sys.argv[1], sys.argv[2], sys.argv[3]
QMP = os.path.join(os.environ["QMPDIR"], "2")   # this run's own socket
def qmpconn(timeout=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(QMP); return s
p = subprocess.Popen([qemu] + extra.split() + ["-device", "usb-kbd",
                     "-kernel", img, "-display", "none", "-serial", "null", "-serial", "stdio",
                     "-qmp", f"unix:{QMP},server=on,wait=off"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()

try:
    s = None
    deadline = time.time() + 20
    while time.time() < deadline and s is None:
        try:
            s = qmpconn(1)
        except OSError:
            time.sleep(0.3)
    if s is None:
        print("SKIP no QMP"); p.kill(); sys.exit(0)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()

    # Wait for the driver to claim the keyboard, then let the shell settle.
    deadline = time.time() + 60
    while time.time() < deadline:
        if b"ready on endpoint" in buf:
            break
        time.sleep(0.2)
    else:
        print("SKIP keyboard driver never became ready"); p.kill(); sys.exit(0)
    time.sleep(3)

    # Setup over the serial line -- not part of what is being tested.
    p.stdin.write(b"path=(/dis .)\r"); p.stdin.flush()
    time.sleep(1.5)

    def press(*keys):
        for k in keys:
            for down in (True, False):
                f.write(json.dumps({"execute": "input-send-event", "arguments":
                    {"events": [{"type": "key", "data": {"down": down,
                     "key": {"type": "qcode", "data": k}}}]}}) + "\n")
                f.flush(); f.readline()
                time.sleep(0.06)

    press("e","c","h","o","spc","k","b","d","o","k","ret")
    time.sleep(3)
    press("e","c","h","o","spc","alt","apostrophe","e","ret")
    time.sleep(3)
    s.close()
finally:
    p.kill(); p.wait()

out = bytes(buf)
txt = out.decode("utf-8", "replace")
print("TYPED-OK" if "kbdok" in txt.split("echo kbdok")[-1] else "TYPED-MISSING")
print("COMPOSE-OK" if b"\xc3\xa9" in out else "COMPOSE-MISSING")
PYEOF

KEYOUT="$(cat "$BUILD/$PLAT-keys.txt")"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- keystroke test ---"; echo "$KEYOUT"; }
if grep -q '^SKIP' <<<"$KEYOUT"; then
    skip "keystroke delivery ($(grep '^SKIP' <<<"$KEYOUT" | head -1))"
elif grep -q 'TYPED-OK' <<<"$KEYOUT"; then
    pass "a keypress on the USB keyboard reaches the shell and runs a command"
else
    fail "keys pressed on the USB keyboard did not reach the shell"
fi

#
# 3f. A mouse, from the HID device to /dev/pointer.
#
#     The pointer is a FILE. Anything that can write to /dev/pointer is
#     a pointing device, and the USB mouse driver is a Limbo program
#     that does exactly that -- so this can be checked without a window
#     system, which is just as well, because there is not one yet.
#
#     QEMU's usb-mouse plus input-send-event moves a real emulated
#     device, so the whole path is under test: split interrupt transfer,
#     the three-byte boot report, the signed deltas, the button
#     remapping, /dev/pointer, and the shell reading it back.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$QEMUARGS" <<'PYEOF' > "$BUILD/$PLAT-mouse.txt" 2>&1
import subprocess, socket, json, time, sys, threading, os
qemu, img, extra = sys.argv[1], sys.argv[2], sys.argv[3]
QMP = os.path.join(os.environ["QMPDIR"], "4")   # this run's own socket
def qmpconn(timeout=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(QMP); return s
p = subprocess.Popen([qemu] + extra.split() + ["-device", "usb-mouse",
                     "-kernel", img, "-display", "none", "-serial", "null", "-serial", "stdio",
                     "-qmp", f"unix:{QMP},server=on,wait=off"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
try:
    s = None
    deadline = time.time() + 20
    while time.time() < deadline and s is None:
        try:
            s = qmpconn(1)
        except OSError:
            time.sleep(0.3)
    if s is None:
        print("SKIP no QMP"); p.kill(); sys.exit(0)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()

    deadline = time.time() + 60
    while time.time() < deadline and b"mouseusb: " not in buf:
        time.sleep(0.2)
    if b"mouseusb: " not in buf:
        print("SKIP mouse driver never started"); p.kill(); sys.exit(0)
    time.sleep(3)

    # Read the pointer from the shell, then move the mouse.
    p.stdin.write(b"path=(/dis .)\r"); p.stdin.flush()
    time.sleep(1.5)
    p.stdin.write(b"cat /dev/pointer\r"); p.stdin.flush()
    time.sleep(2)

    for _ in range(6):
        f.write(json.dumps({"execute": "input-send-event", "arguments":
            {"events": [{"type": "rel", "data": {"axis": "x", "value": 12}},
                        {"type": "rel", "data": {"axis": "y", "value": 7}}]}}) + "\n")
        f.flush(); f.readline()
        time.sleep(0.25)
    time.sleep(3)
    s.close()
finally:
    p.kill(); p.wait()

txt = bytes(buf).decode("utf-8", "replace")
print("DRIVER-OK" if "mouseusb: " in txt and "ready on endpoint" in txt else "DRIVER-MISSING")
# A pointer report is "m" then x, y, buttons, msec. Non-zero x or y
# means the deltas were accumulated rather than dropped.
import re
rep = [m for m in re.findall(r"m\s*(-?\d+)\s+(-?\d+)\s+(-?\d+)\s+(\d+)", txt)]
moved = [r for r in rep if int(r[0]) != 0 or int(r[1]) != 0]
print("REPORTS %d MOVED %d" % (len(rep), len(moved)))
print("MOVED-OK" if moved else "MOVED-NONE")
PYEOF

MOUSEOUT="$(cat "$BUILD/$PLAT-mouse.txt")"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- mouse ---"; echo "$MOUSEOUT"; }
if grep -q '^SKIP' <<<"$MOUSEOUT"; then
    skip "mouse ($(grep '^SKIP' <<<"$MOUSEOUT" | head -1))"
else
    if grep -q 'DRIVER-OK' <<<"$MOUSEOUT"; then
        pass "the mouse driver claims a HID boot mouse and opens its endpoint"
    else
        fail "the USB mouse driver did not start"
    fi
    if grep -q 'MOVED-OK' <<<"$MOUSEOUT"; then
        pass "moving the mouse moves the pointer ($(grep -o 'REPORTS [0-9]* MOVED [0-9]*' <<<"$MOUSEOUT"))"
    else
        fail "mouse movement did not reach /dev/pointer ($(grep -o 'REPORTS [0-9]* MOVED [0-9]*' <<<"$MOUSEOUT"))"
    fi
fi

#
# 3f2. A touchscreen that calls itself a mouse (#927).
#
#     QEMU's usb-tablet is a HID mouse interface whose reports are
#     ABSOLUTE positions, 0..32767 -- the Waveshare panel's kind of
#     device. The pointer driver must read the report descriptor,
#     notice, and write "a" (a fraction of the screen) rather than
#     treating the numbers as movement. Half-way across and a quarter
#     of the way down must land there on the screen, whatever its size.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$QEMUARGS" <<'PYEOF' > "$BUILD/$PLAT-tablet.txt" 2>&1
import subprocess, socket, json, time, sys, threading, os, re
qemu, img, extra = sys.argv[1], sys.argv[2], sys.argv[3]
QMP = os.path.join(os.environ["QMPDIR"], "5")   # this run's own socket
def qmpconn(timeout=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(QMP); return s
p = subprocess.Popen([qemu] + extra.split() + ["-device", "usb-tablet",
                     "-kernel", img, "-display", "none", "-serial", "null", "-serial", "stdio",
                     "-qmp", f"unix:{QMP},server=on,wait=off"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
try:
    s = None
    deadline = time.time() + 20
    while time.time() < deadline and s is None:
        try:
            s = qmpconn(1)
        except OSError:
            time.sleep(0.3)
    if s is None:
        print("SKIP no QMP"); p.kill(); sys.exit(0)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
    deadline = time.time() + 60
    while time.time() < deadline and b"mouseusb: " not in buf:
        time.sleep(0.2)
    if b"mouseusb: " not in buf:
        print("SKIP pointer driver never started"); p.kill(); sys.exit(0)
    time.sleep(3)
    p.stdin.write(b"path=(/dis .)\r"); p.stdin.flush()
    time.sleep(1.5)
    p.stdin.write(b"cat /dev/pointer\r"); p.stdin.flush()
    time.sleep(2)
    for _ in range(3):
        f.write(json.dumps({"execute": "input-send-event", "arguments":
            {"events": [{"type": "abs", "data": {"axis": "x", "value": 16384}},
                        {"type": "abs", "data": {"axis": "y", "value": 8192}}]}}) + "\n")
        f.flush(); f.readline()
        time.sleep(0.5)
    time.sleep(2)
    p.stdin.write(b"cat /dev/fbinfo >[2] /dev/null\r"); p.stdin.flush()
    time.sleep(1)
    s.close()
finally:
    p.kill(); p.wait()
txt = bytes(buf).decode("utf-8", "replace")
print("ABSOLUTE-OK" if re.search(r"mouseusb: \S+ ready on endpoint .*absolute", txt) else "ABSOLUTE-MISSING")
fb = re.search(r"fb:\s+(\d+)x(\d+)x", txt)
w, h = (int(fb.group(1)), int(fb.group(2))) if fb else (0, 0)
rep = re.findall(r"m\s*(-?\d+)\s+(-?\d+)\s+(-?\d+)\s+(\d+)", txt)
print("SCREEN %dx%d LAST %s" % (w, h, rep[-1][:2] if rep else "none"))
if w and rep:
    x, y = int(rep[-1][0]), int(rep[-1][1])
    print("PLACED-OK" if abs(x - w//2) <= 3 and abs(y - h//4) <= 3 else "PLACED-WRONG")
else:
    print("PLACED-NONE")
PYEOF

TABOUT="$(cat "$BUILD/$PLAT-tablet.txt")"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- tablet ---"; echo "$TABOUT"; }
if grep -q '^SKIP' <<<"$TABOUT"; then
    skip "tablet ($(grep '^SKIP' <<<"$TABOUT" | head -1))"
else
    if grep -q 'ABSOLUTE-OK' <<<"$TABOUT"; then
        pass "the pointer driver reads a tablet's report descriptor and finds absolute X and Y"
    else
        fail "the pointer driver did not take the tablet as absolute"
    fi
    if grep -q 'PLACED-OK' <<<"$TABOUT"; then
        pass "a tablet position lands at that fraction of the screen ($(grep -o 'SCREEN.*' <<<"$TABOUT"))"
    else
        fail "a tablet position did not land where it should ($(grep -o 'SCREEN.*' <<<"$TABOUT"))"
    fi
fi

#
# 3g. The SD card, as blocks.
#
#     QEMU's raspi3b models both of the SoC's SD controllers -- the
#     BCM2835 SDHOST the card now lives on and the Arasan it used to --
#     and the GPIO mux that decides which one the card is wired to, and
#     takes a card image. So the whole driver can be exercised here
#     rather than against the one card on the one board, which matters
#     more than usual for this device: the only card a real Pi has is
#     the one holding the firmware and the loader that put this kernel
#     in memory.
#
#     The image is built with a known partition table, so the assertion
#     is on VALUES rather than on plausibility. An initialised
#     controller that reads the wrong sector, or treats a byte-addressed
#     card as block-addressed, comes up perfectly and returns data --
#     just not this data.
#
SDIMG="$BUILD/$PLAT-sd.img"
make_sd_image "$SDIMG"

#     Boot with a card, wait for the driver's verdict on it, and then
#     ask QEMU which controller the card is on.
#
#     The serial output alone cannot prove the card moved. A driver
#     that prints "sdhost" and then quietly keeps talking to the Arasan
#     -- because the mux write was wrong, or never happened -- passes
#     every text check in this section, since the card works either
#     way. QEMU's device tree is the one witness that cannot be talked
#     round: its GPIO model reparents the sd-card device from the SDHCI
#     bus to the SDHOST bus only when all six pins read ALT0, so
#     "info qtree" over QMP says which bus the card is actually on.
#     The answer comes back as a QTREE-SDCARD-BUS line after the
#     serial output.
#
sd_boot() {
    local img="$1" sdimg="$2" sock="$3"
    python3 - "$QEMU" "$img" "$QEMUARGS" "$sdimg" "$sock" <<'PYEOF'
import subprocess, socket, json, time, sys, threading, os
qemu, img, extra, sd = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
QMP = os.path.join(os.environ["QMPDIR"], sys.argv[5])   # this run's own socket
def qmpconn(timeout=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(QMP); return s
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img,
                     "-drive", "file=%s,if=sd,format=raw" % sd,
                     "-display", "none", "-serial", "null", "-serial", "stdio",
                     "-qmp", f"unix:{QMP},server=on,wait=off"],
                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
qtree = None
try:
    s = None
    deadline = time.time() + 20
    while time.time() < deadline and s is None:
        try:
            s = qmpconn(1)
        except OSError:
            time.sleep(0.3)

    # The mux is written by the driver, so the tree is only worth
    # reading once the driver has finished with the card -- one way or
    # the other.
    deadline = time.time() + 40
    while time.time() < deadline and not any(k in buf for k in
            (b"sd: MBR ok", b"sd: no card", b"sd: cannot read",
             b"sd: sector 0 has no boot signature")):
        time.sleep(0.2)
    time.sleep(1)

    if s is not None:
        f = s.makefile("rw")
        f.readline()
        f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
        f.write(json.dumps({"execute": "human-monitor-command",
                            "arguments": {"command-line": "info qtree"}}) + "\n")
        f.flush()
        qtree = json.loads(f.readline()).get("return", "")
        s.close()
    time.sleep(3)                      # let init name the partitions
finally:
    p.kill(); p.wait()

sys.stdout.write(bytes(buf).decode("utf-8", "replace"))

# In qtree's indented listing every bus prints "bus: <name>" then
# "type <bus type>" and then its devices, so the last type seen before
# "dev: sd-card" is the bus the card sits on.
bus = "absent"
if qtree is None:
    bus = "no-qmp"
else:
    seen = "unknown"
    for line in qtree.splitlines():
        t = line.strip()
        if t.startswith("type "):
            seen = t[5:].strip()
        elif t.startswith("dev: sd-card"):
            bus = seen
            break
print("\nQTREE-SDCARD-BUS: " + bus)
PYEOF
}

SAVEDARGS="$QEMUARGS"
SDOUT="$(sd_boot "$BUILD/$PLAT-kernel.img" "$SDIMG" sd8)"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- sd ---"; grep 'sd\|gpio: pin48\|QTREE' <<<"$SDOUT"; }

OUT_SAVED="$OUT"; OUT="$SDOUT"
check "sd: sdhost: card ready"      "the SDHOST controller initialises a card"
# The capacity is the raw-layout proof. SDHOST stores a 136-bit response
# with bits 127:96 in RSP3 where the Arasan stores 127:104, and a CSD
# parsed in the wrong layout does not fail: it reports a wrong size and
# reads wrong sectors. The fixture is 64MB, so the driver must say so.
check "sd: sdhost: card ready, standard capacity (byte addressed), 64 MB" \
                                    "the CSD is decoded in the raw response layout: the 64MB fixture reads as 64MB"
check "gpio: pin48 func=4 pin49 func=4 pin50 func=4 pin51 func=4 pin52 func=4 pin53 func=4" \
                                    "GPIO 48-53 read back ALT0: the card's pins are muxed to SDHOST"
check "sd: MBR ok"                  "sector 0 reads back with a valid boot signature"
check "start 2048 sectors 65536"    "the partition table holds the values the image was built with"
refute "sd: cannot read"            "no read failed"
refute "^sdhost: "                  "the SDHOST driver reported no fault"
refute "QTREE-SDCARD-BUS: sdhci-bus" "the card is not still on the Arasan's bus"
OUT="$OUT_SAVED"

if grep -q 'QTREE-SDCARD-BUS: bcm2835-sdhost-bus' <<<"$SDOUT"; then
    pass "QEMU's device tree shows the sd-card under bcm2835-sdhost-bus"
elif grep -q 'QTREE-SDCARD-BUS: no-qmp' <<<"$SDOUT"; then
    skip "no QMP connection, so the card's bus could not be read from QEMU"
else
    fail "the card is not on the SDHOST bus ($(grep -o 'QTREE-SDCARD-BUS: .*' <<<"$SDOUT"))"
fi

#
#     A filesystem, end to end.
#
#     This is the check that ties the whole stack together and the only
#     one that would catch most of it breaking: the SDHOST driver reads
#     blocks, #S turns a range of them into a file, init reads the
#     partition table and names that range, dossrv reads a FAT
#     filesystem out of the named file and mounts it, and the shell
#     reads a file through the mount. Every layer is on the path, and
#     the content asserted is the content this test wrote into the
#     image.
#
#     It also pins down a bug that cost real time: dossrv must be CALLED,
#     not spawned. It mounts in the calling process and returns once the
#     mount is done, while sh forks its namespace the moment it starts --
#     so a spawned dossrv raced the shell and the mount landed in a
#     namespace the shell did not share. The symptom was an empty
#     /n/dos with no error anywhere, which reads like a broken
#     filesystem rather than a lost race.
#
QEMUARGS="$SAVEDARGS -drive file=$SDIMG,if=sd,format=raw"
FSOUT="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        'ls /n/dos' \
        'cat /n/dos/HELLO.TXT' \
        'echo first > /n/dos/RW.TXT' \
        'echo second >> /n/dos/RW.TXT' \
        'cat /n/dos/RW.TXT' \
        'cat '\''#l1/ether1/addr'\''' \
        'cat '\''#l/ether0/addr'\''')"
QEMUARGS="$SAVEDARGS"
FSOUT="$(tr -d '\r' <<<"$FSOUT")"
printf '%s\n' "$FSOUT" > "$BUILD/$PLAT-shell-fs.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- filesystem ---"; echo "$FSOUT"; }

OUT_SAVED="$OUT"; OUT="$FSOUT"
check "/n/dos/hello.txt"           "the FAT filesystem is mounted and lists its files"
OUT="$OUT_SAVED"

if grep -q 'hello from the SD card' <<<"$FSOUT"; then
    pass "a file is read from the card through dossrv, block driver to shell"
else
    fail "could not read a file from the mounted filesystem"
fi

# Creating a file is one path; EXTENDING one is a different path and it
# is the one that goes wrong quietly. A failed append does not report an
# error -- the bytes reach the card and the directory entry is not
# updated, so the file simply has not grown. Both lines must come back.
if grep -q '^first$' <<<"$FSOUT" && grep -q '^second$' <<<"$FSOUT"; then
    pass "a file can be created and then appended to"
else
    fail "appending to a file on the card did not take"
fi

# The second Ethernet instance, from the shell. Walking "#l1" attaches
# ether1, which runs the radio driver's attach in the shell's own
# process; with no radio present it refuses with the driver's own
# words, and cat reports them. That the message is "ether4330: no
# radio" and not "no such device" is the proof devether selected
# instance 1 and handed the attach to the driver rather than to
# instance 0. "#l" in the same session still attaches ether0 and reads
# its addr without that error, so the second instance did not disturb
# the first -- and every etherusb/ether0 check in the network section
# above passed unchanged in this same run.
if grep -q "cannot open.*#l1/ether1/addr.*ether4330: no radio" <<<"$FSOUT"; then
    pass "#l1 attaches the radio driver, which refuses cleanly with 'ether4330: no radio' when no radio is present"
else
    fail "#l1 did not report the absent radio (no 'cat: cannot open #l1/ether1/addr: ether4330: no radio' from the shell)"
fi
if grep -q 'cannot open .#l/ether0/addr' <<<"$FSOUT"; then
    fail "reading #l/ether0/addr errored: the second instance disturbed ether0"
else
    pass "#l/ether0 still attaches and reads in the same session: ether0 is unchanged"
fi

#
#     The desktop's namespace can be narrowed, and the console's is not.
#
#     Every process on this machine is the host owner, so the only thing
#     between a desktop program and the raw card is what its namespace
#     does not contain. lib/lucifer/boot-baremetal.sh builds that
#     namespace before it starts logon: forks it, unmounts #S and #G
#     from /dev, binds /dev/null over /dev/sysctl and /dev/hostowner,
#     and refuses the desktop if any of them is still there. This types
#     those lines -- read out of the script here, not copied into this
#     file, so that the two cannot drift apart and deleting them from
#     the script turns these checks red -- into a child shell, and
#     asserts both halves: inside, the card, the pins and sysctl are
#     gone and the script's own check says so; back outside, the
#     console shell still has every one of them. Both halves matter. A
#     narrowing that leaked into the parent would take the management
#     plane's card away, and pass a test that only looked inside.
#
#     What this does NOT run is the script: it needs the card userspace
#     (wm/logon, luciuisrv, lucifer) this kernel image does not carry.
#     The $status handling and the retry loop below the narrowing are
#     exercised on the hosted emulator against child shells, not here.
#
#     "echo halt > /dev/sysctl" inside is the check that means it: were
#     /dev/sysctl still #c's, the machine would stop there and nothing
#     after it would print. The marker lines are echoed on their own so
#     the extraction below can tell the command being typed (which
#     carries the marker word too) from its output.
#
#     The outer probe lists the pin's DIRECTORY, /dev/gpio/21, whose
#     listing names both files; a stat of the leaf itself is a separate
#     check further down, because until devgpio's gen answered for a
#     leaf that stat failed on every kernel, narrowed or not, and a
#     namespace check that trips over it says nothing about namespaces.
#
#     The card image is the FAT16 one, attached so that #S has a card
#     to bind and /dev/sdcard is there to take away.
#
BOOTSH="$ROOT/lib/sh/session"
NARROW=()
while IFS= read -r l; do NARROW+=("$l"); done \
    < <(sed -n $'/^\tpctl forkns$/,/^\tbind \\/dev\\/null \\/dev\\/hostowner$/p' "$BOOTSH" | sed 's/^[[:space:]]*//')
# The check block, from narrowed=1 to the close of the if that refuses
# the desktop. Leading tabs are dropped: the shell does not need them
# and the serial line discipline should not be asked about them here.
NARROWCHK=()
while IFS= read -r l; do NARROWCHK+=("$l"); done \
    < <(sed -n $'/^\tnarrowed=1$/,/^\t}$/p' "$BOOTSH" | sed 's/^[[:space:]]*//')

if [[ ${#NARROW[@]} -ge 5 && "${NARROW[0]}" == 'pctl forkns' ]] \
   && printf '%s\n' "${NARROW[@]}" | grep -q "^unmount '#S' /dev$" \
   && printf '%s\n' "${NARROW[@]}" | grep -q "^unmount '#G' /dev$" \
   && printf '%s\n' "${NARROW[@]}" | grep -q '^bind /dev/null /dev/sysctl$' \
   && [[ ${#NARROWCHK[@]} -ge 6 && "${NARROWCHK[0]}" == 'narrowed=1' ]] \
   && printf '%s\n' "${NARROWCHK[@]}" | grep -q '^exit$'; then
    pass "boot.sh carries a board's narrowing (forkns, unmount #S #G, null over sysctl) and a fail-closed check after it"
else
    fail "could not read the narrowing or its check out of boot.sh (${#NARROW[@]} and ${#NARROWCHK[@]} lines)"
fi

QEMUARGS="$SAVEDARGS -drive file=$SDIMG,if=sd,format=raw"
NSOUT="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        'load std' \
        'sh' \
        'load std' \
        "${NARROW[@]}" \
        "${NARROWCHK[@]}" \
        'echo INNER' \
        'echo narrowed $narrowed' \
        'ls /dev/sdcard /dev/sdctl /dev/gpio' \
        'v=`{cat /dev/sysctl}; echo inner-sysctl-words $#v' \
        'echo halt > /dev/sysctl' \
        'echo inner-still-alive' \
        'echo INNER-END' \
        'exit' \
        'echo OUTER' \
        'ls /dev/sdcard /dev/sdctl /dev/gpio/21' \
        'v=`{cat /dev/sysctl}; echo outer-sysctl-words $#v' \
        'echo OUTER-END' \
        'echo LEAF' \
        'ls /dev/gpio/21/level' \
        'echo LEAF-END')"
QEMUARGS="$SAVEDARGS"
# The prompt is "; " with no newline. A command that takes longer than
# the typing interval -- the first `{cat ...} in a fresh child shell
# does, it loads cat -- lets the lines typed after it echo as
# type-ahead, and the prompts for those lines are then printed just
# before the output that was waited for, as a prefix on it: the first
# run of this session saw "; ; inner-still-alive" and "; LEAF", and two
# checks that the transcript itself showed passing went red on the
# anchored match. So leading prompt fragments are stripped before any
# line is matched. An output line never begins with "; ".
tr -d '\r' <<<"$NSOUT" > "$BUILD/$PLAT-shell-ns.txt"
NSOUT="$(tr -d '\r' <<<"$NSOUT" | sed 's/^\(; \)*//')"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- namespace ---"; echo "$NSOUT"; }

# Only whole-line markers delimit the sections: the typed command line
# carries "echo INNER" and is not a match for ^INNER$.
NSIN="$(sed -n '/^INNER$/,/^INNER-END$/p' <<<"$NSOUT")"
NSOUTER="$(sed -n '/^OUTER$/,/^OUTER-END$/p' <<<"$NSOUT")"
NSLEAF="$(sed -n '/^LEAF$/,/^LEAF-END$/p' <<<"$NSOUT")"

if grep -q 'INNER-END' <<<"$NSIN" && grep -q 'OUTER-END' <<<"$NSOUTER"; then
    pass "a child shell forks its namespace, narrows it, exits, and the console shell comes back"
else
    fail "the narrowed-namespace session did not run to both markers"
fi

if grep -q '^narrowed 1$' <<<"$NSIN"; then
    pass "boot.sh's own fail-closed check (ftest on the card and the pins, an empty sysctl) passes in the narrowed namespace"
else
    fail "the script's narrowed= check did not come out 1 in the narrowed namespace (or its exit fired)"
fi

if grep -q "/dev/sdcard.*does not exist" <<<"$NSIN" \
   && grep -q "/dev/sdctl.*does not exist" <<<"$NSIN"; then
    pass "unmount '#S' /dev takes the raw card and its partition table out of the namespace"
else
    fail "/dev/sdcard or /dev/sdctl is still reachable after unmount '#S' /dev"
fi

if grep -q "/dev/gpio.*does not exist" <<<"$NSIN"; then
    pass "unmount '#G' /dev takes the pins out of the namespace"
else
    fail "/dev/gpio is still reachable after unmount '#G' /dev"
fi

if grep -q '^inner-sysctl-words 0$' <<<"$NSIN"; then
    pass "bind /dev/null /dev/sysctl: sysctl reads empty in the narrowed namespace"
else
    fail "/dev/sysctl still reads the kernel's version line after bind /dev/null over it"
fi

if grep -q '^inner-still-alive$' <<<"$NSIN"; then
    pass "'echo halt > /dev/sysctl' in the narrowed namespace does not halt the machine"
else
    fail "the machine did not answer after a halt written to the narrowed /dev/sysctl"
fi

if grep -q '^/dev/sdcard$' <<<"$NSOUTER" && grep -q '^/dev/sdctl$' <<<"$NSOUTER" \
   && grep -q '^/dev/gpio/21/ctl$' <<<"$NSOUTER" && grep -q '^/dev/gpio/21/level$' <<<"$NSOUTER"; then
    pass "the console shell still has /dev/sdcard, /dev/sdctl and the pins after the child narrowed its own"
else
    fail "the narrowing leaked into the console shell's namespace (card or pins missing outside)"
fi

if grep -q '^outer-sysctl-words [1-9]' <<<"$NSOUTER"; then
    pass "the console shell's /dev/sysctl is still the kernel's"
else
    fail "the console shell's /dev/sysctl reads empty: the null bind leaked out of the child"
fi

#
#     A GPIO leaf file can be stat'ed. devgpio's gen used to answer -1
#     for every s >= 0 when called on /dev/gpio/N/ctl or /level, so
#     devstat printed "devstat G <qid>" and raised "file does not
#     exist" for a file the directory listing showed and reads worked
#     on -- ls on the leaf, and ftest -e, were the ways to see it.
#
if grep -q '^/dev/gpio/21/level$' <<<"$NSLEAF" \
   && ! grep -q 'devstat G\|does not exist' <<<"$NSLEAF"; then
    pass "stat of a GPIO leaf file (/dev/gpio/21/level) succeeds"
else
    fail "stat of /dev/gpio/21/level failed: devgpio's gen does not answer for a leaf"
fi

#
#     The remote-desktop listener (docs/REMOTE-DESKTOP.md). boot-baremetal.sh
#     starts auxi/rstyxd under listen -a aes_256_gcm when, and only when,
#     the card has /n/dos/cpulisten and this machine has a certificate.
#     Its block is read out of the script, as the narrowing above is, and
#     typed three times into child shells:
#
#       no cpulisten        nothing is started and nothing is said
#       cpulisten, a key    it listens; an encrypted cpu(1) session from
#                           this same kernel runs a command through it,
#                           and a cleartext one (-C none) and a MAC-only
#                           one (-C hmac_sha384) are refused
#       cpulisten, no key   it refuses to start, and says why
#
#     The first is the one that matters for every card in the field: the
#     listener is off by default, and a boot without the file must not
#     differ at all. The certificate is the tree's test one, which the
#     root image carries for the authenticated-mount check.
#
CPUL=()
while IFS= read -r l; do CPUL+=("$l"); done \
    < <(sed -n $'/^\tif {ftest -f \\/n\\/dos\\/cpulisten} {$/,/^\t}$/p' "$BOOTSH" | sed 's/^[[:space:]]*//')
if [[ ${#CPUL[@]} -ge 8 ]] && printf '%s\n' "${CPUL[@]}" | grep -q 'listen -a aes_256_gcm \$cpuaddr auxi/rstyxd &'; then
    pass "boot.sh gates the cpu listener on /n/dos/cpulisten and requires AES-256-GCM"
else
    fail "could not read the cpu listener block out of boot.sh (${#CPUL[@]} lines)"
fi
QEMUARGS="$SAVEDARGS -drive file=$SDIMG,if=sd,format=raw"
CLOUT="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        'load std' \
        'rm -f /n/dos/cpulisten' \
        'echo CPUL-OFF' \
        'sh' \
        'load std' \
        "${CPUL[@]}" \
        'exit' \
        'echo CPUL-NOKEY' \
        "echo 'tcp!*!17032' > /n/dos/cpulisten" \
        'sh' \
        'load std' \
        'mkdir /tmp/nokey; bind /tmp/nokey /usr/inferno/keyring' \
        "${CPUL[@]}" \
        'exit' \
        'echo CPUL-ON' \
        "echo 'tcp!*!17031' > /n/dos/cpulisten" \
        'mkdir /tmp/client; bind -a /tmp /n' \
        'sh' \
        'load std' \
        "${CPUL[@]}" \
        'exit' \
        'sleep 1' \
        "cpu -C none tcp!127.0.0.1!17031 echo CLEAR-GOT-IN; echo CLEAR-DONE" \
        "cpu -C hmac_sha384 tcp!127.0.0.1!17031 echo MACONLY-GOT-IN; echo MACONLY-DONE" \
        "cpu tcp!127.0.0.1!17031 echo CPU-RAN-REMOTELY &" \
        'sleep 8' \
        'rm -f /n/dos/cpulisten' \
        'echo CPUL-END')"
CLOUT="$(tr -d '\r' <<<"$CLOUT")"
printf '%s\n' "$CLOUT" > "$BUILD/$PLAT-shell-cpulisten.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- cpu listener session ---"; echo "$CLOUT"; }
CLOFF="$(sed -n '/^CPUL-OFF$/,/^CPUL-NOKEY$/p' <<<"$CLOUT")"
CLNOKEY="$(sed -n '/^CPUL-NOKEY$/,/^CPUL-ON$/p' <<<"$CLOUT")"
CLON="$(sed -n '/^CPUL-ON$/,/^CPUL-END$/p' <<<"$CLOUT")"
if grep -q '^CPUL-NOKEY$' <<<"$CLOUT" && ! grep -q '^boot: cpu listener\|^boot: /n/dos/cpulisten' <<<"$CLOFF"; then
    pass "cpu listener: with no /n/dos/cpulisten nothing is started (off by default)"
else
    fail "cpu listener: started, or spoke, without /n/dos/cpulisten"
fi
if grep -q '^boot: cpu listener on tcp!\*!17031 (AES-256-GCM' <<<"$CLON" && grep -q '^CPU-RAN-REMOTELY$' <<<"$CLON"; then
    pass "cpu listener: with cpulisten and a certificate, an encrypted and MAC'd cpu(1) session runs a command"
else
    fail "cpu listener: no encrypted session -- $(grep -a -E 'boot: cpu|cpu:|CPU-RAN' <<<"$CLON" | head -2 | tr '\n' ' ')"
fi
if grep -q '^CLEAR-DONE$' <<<"$CLON" && ! grep -q '^CLEAR-GOT-IN$' <<<"$CLON"; then
    pass "cpu listener: a cleartext session (-C none) is refused"
else
    fail "cpu listener: cleartext was not refused -- $(grep -a -E 'CLEAR|cpu:' <<<"$CLON" | head -2 | tr '\n' ' ')"
fi
if grep -q '^MACONLY-DONE$' <<<"$CLON" && ! grep -q '^MACONLY-GOT-IN$' <<<"$CLON"; then
    pass "cpu listener: a MAC-only session (hmac_sha384, the data in clear) is refused"
else
    fail "cpu listener: MAC-only was not refused -- $(grep -a -E 'MACONLY|cpu:' <<<"$CLON" | head -2 | tr '\n' ' ')"
fi
if grep -q '^boot: /n/dos/cpulisten is set but /usr/.*/keyring/default is missing; NOT starting' <<<"$CLNOKEY"; then
    pass "cpu listener: with cpulisten but no certificate it refuses to start, and says why"
else
    fail "cpu listener: without a certificate it did not refuse -- $(grep -a 'boot: cpu\|cpulisten' <<<"$CLNOKEY" | head -1)"
fi

#
#     The network console, and keeping it to one interface.
#
#     osinit starts it when the card has /n/dos/netconsole: the first
#     line a token, and a later line "interface ether0" restricting it
#     to connections that arrive at that interface's own addresses --
#     the documented posture is wired only, because the token crosses
#     the network in clear (docs/BAREMETAL.md, section 7). The file is
#     read at boot, so this is three boots on one card image:
#
#       1  the file is created, token only, through the running system
#       2  token only: a connection over loopback is served, as every
#          card before this change expects, and the boot line warns that
#          the console answers on every interface
#       3  "interface ether0" added: a connection to the guest's own
#          Ethernet address is served, one over loopback is closed
#          before the token is asked for, and the refusal is logged
#
#     "Served" is proven the only way that does not need the host: the
#     client sends the token and one command, and the command writes a
#     marker to /dev/cons, the kernel console the harness reads.
#
NCIMG="$BUILD/$PLAT-netcons.img"
cp "$SDIMG" "$NCIMG"
QEMUARGS="$SAVEDARGS -drive file=$NCIMG,if=sd,format=raw"
NC1="$(shell_session "$BUILD/$PLAT-kernel.img" \
        "echo t0k > /n/dos/netconsole" \
        'cat /n/dos/netconsole; echo NC1-END')"
NC2="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        'sleep 2' \
        "dial -A tcp!127.0.0.1!17010 {echo t0k; echo 'echo NETCONS-LO-SERVED > /dev/cons'; sleep 3}" \
        'sleep 4' \
		"echo 'interface ether0' >> /n/dos/netconsole" \
        "dial -A tcp!127.0.0.1!17010 {sleep 30} &" \
        "dial -A tcp!127.0.0.1!17010 {sleep 30} &" \
        "dial -A tcp!127.0.0.1!17010 {sleep 30} &" \
        "dial -A tcp!127.0.0.1!17010 {sleep 30} &" \
        'sleep 2' \
        "dial -A tcp!127.0.0.1!17010 {sleep 1}" \
        'sleep 18' \
        "dial -A tcp!127.0.0.1!17010 {echo t0k; echo 'echo NETCONS-PRETOKEN-RECOVERED > /dev/cons'; sleep 3}" \
        'sleep 4' \
        'echo NC2-END')"
# The "served" case comes from the host, through a port forward to the
# guest's Ethernet address, as a real wired client would: a guest cannot
# test it by dialling its own 10.0.2.15, because the stack sends traffic
# for its own non-loopback address out on the wire and QEMU's user
# network does not reflect it (a stack quirk of its own, not this check's).
# A host loop waits for the console to answer, sends the token and one
# command, and goes. The pre-token resource bounds are exercised above
# over guest loopback, so they do not depend on QEMU's USB network model.
# The forwarded port is the host's: one freeport chose.  QEMU exits at
# once if it cannot bind it ("Could not set up host forwarding rule"),
# printing nothing on the console, and is run again on another port.
. "$ROOT/tests/host/freeport.sh"
for nctry in 1 2 3 4 5; do
NCFWD=$(freeport)
QEMUARGS="${SAVEDARGS/user,id=n0/user,id=n0,hostfwd=tcp:127.0.0.1:$NCFWD-:17010} -drive file=$NCIMG,if=sd,format=raw"
NCHOSTOUT="$BUILD/$PLAT-netcons-host.txt"; rm -f "$NCHOSTOUT"
python3 - "$NCFWD" "$NCHOSTOUT" <<'PYEOF' &
import socket, sys, time
port = int(sys.argv[1]); deadline = time.time() + 150
while time.time() < deadline:
    try:
        c = socket.create_connection(("127.0.0.1", port), timeout=5)
        c.settimeout(5)
        got = c.recv(64)                   # the token prompt proves it was served
        if b"token" in got:
            open(sys.argv[2], "w").write("HOST-GOT-TOKEN-PROMPT\n")
            c.sendall(b"t0k\necho NETCONS-ETHER0-SERVED > /dev/cons\n")
            time.sleep(3)
            c.close()
            break
        c.close()
    except OSError:
        pass
    time.sleep(3)
PYEOF
NCHOST=$!
# The session must outlive the host client's wait for DHCP and the
# console (about 20 s after boot) and the guest's own dial: the drain
# budget after the last typed line is raised for this one session.
export SESSION_DRAIN=75
NC3="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        'sleep 20' \
        "dial -A tcp!127.0.0.1!17010 {echo t0k; echo 'echo NETCONS-LO3-SERVED > /dev/cons'; sleep 3}" \
        'sleep 4' \
        'rm -f /n/dos/netconsole' \
        'echo NC3-END')"
unset SESSION_DRAIN
kill $NCHOST 2>/dev/null; wait $NCHOST 2>/dev/null
[ -n "$NC3" ] && break
done
NC2="$(tr -d '\r' <<<"$NC2")"; NC3="$(tr -d '\r' <<<"$NC3")"
tr -d '\r' <<<"$NC1" > "$BUILD/$PLAT-shell-netcons1.txt"
printf '%s\n' "$NC2" > "$BUILD/$PLAT-shell-netcons2.txt"
printf '%s\n' "$NC3" > "$BUILD/$PLAT-shell-netcons3.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- network console, boot 2 ---"; echo "$NC2"; echo "  --- boot 3 ---"; echo "$NC3"; }
if grep -q 'init: network console on tcp!\*!17010 (every interface), token required' <<<"$NC2" \
   && grep -q 'NETCONS-LO-SERVED$' <<<"$NC2" \
   && grep -q 'add "interface ether0"' <<<"$NC2"; then
    pass "network console: a token-only card file still serves every interface, and the boot line says so"
else
    fail "network console: token-only file -- $(grep -a -E 'network console|NETCONS' <<<"$NC2" | head -2 | tr '\n' ' ')"
fi
# Each silent client's command holds its socket for 30 seconds.  Recovery at
# 18 seconds therefore proves the server's 15-second watchdog, rather than a
# voluntary client close, released the slots; console log lines are diagnostic
# and are not the synchronization primitive for this assertion.
if grep -q 'init: network console: pre-token limit reached from 127.0.0.1!' <<<"$NC2" \
   && grep -q 'NETCONS-PRETOKEN-RECOVERED$' <<<"$NC2"; then
    pass "network console: silent pre-token clients are capped, expire, and release their slots"
else
    fail "network console: pre-token bounds -- $(grep -a -E 'pre-token|token timeout|PRETOKEN' <<<"$NC2" | tr '\n' ' ')"
fi
if grep -q 'init: network console on tcp!\*!17010 (/net/ether0 only), token required' <<<"$NC3" \
   && grep -q 'init: network console: refused 127.0.0.1!' <<<"$NC3" \
   && ! grep -q 'NETCONS-LO3-SERVED$' <<<"$NC3"; then
    pass "network console: with \"interface ether0\" a connection over loopback is refused before the token"
else
    fail "network console: loopback was not refused -- $(grep -a -E 'network console|NETCONS-LO3' <<<"$NC3" | head -3 | tr '\n' ' ')"
fi
# The wired client needs traffic over the emulated USB adapter, which
# only a patched QEMU carries reliably: a distribution's DWC2 model
# loses packets on most boots (tests/host/qemu/README.md), which is why
# the DHCP check is made only where the patch is in.  This case flaps
# the same way -- on one boot ether0 has no address in time, on another
# it has one but the host's connection never arrives -- so it too is
# made only where the patch is in.
if [[ "${BAREMETAL_QEMU_PATCHED:-}" == 1 ]]; then
    if ! grep -q 'etherusb: 10.0.2.15 mask' <<<"$NC3"; then
        fail "network console: ether0 got no address, so the wired client could not be tried"
    elif grep -q 'HOST-GOT-TOKEN-PROMPT' "$NCHOSTOUT" 2>/dev/null; then
        pass "network console: with \"interface ether0\" a wired client (host, via ether0's address) is served the token prompt"
    else
        fail "network console: a connection to ether0's own address was not served -- $(grep -a -E 'network console|NETCONS-ETHER0' <<<"$NC3" | head -2 | tr '\n' ' ')"
    fi
else
    echo "      (the wired network-console client is not required: BAREMETAL_QEMU_PATCHED is unset; see tests/host/qemu/README.md)"
fi

#
#     Hot plugging the wired link (etherusb's link watcher).
#
#     The link was read once at start and never again: a cable pulled
#     left its address on a port that could not carry it -- with the
#     radio on the same subnet, that subnet kept going out of the dead
#     port -- and a cable put back, or plugged in after a boot without
#     one, was never configured. The watcher polls the link: down
#     removes the address, up asks DHCP again and puts the address and
#     the default route back. QEMU's usb-net reports its link only with
#     tests/host/qemu/usbnet-link-status.patch, so the check is made
#     only where the patches are in.
#
if [[ "${BAREMETAL_QEMU_PATCHED:-}" == 1 ]]; then
    cp "$SDIMG" "$BUILD/$PLAT-hotplug-sd.img"
    HPOUT="$(python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$BUILD/$PLAT-hotplug-sd.img" <<'PYEOF'
import subprocess, socket, time, json, os, sys, threading
qemu, img, sd = sys.argv[1], sys.argv[2], sys.argv[3]
QMP = os.path.join(os.environ["QMPDIR"], "14")   # this run's own socket
def qmpconn(timeout=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(QMP); return s
p = subprocess.Popen([qemu, "-M", "raspi3b", "-netdev", "user,id=n0", "-device", "usb-net,netdev=n0,id=usbnet0",
                      "-drive", "file=%s,if=sd,format=raw" % sd, "-kernel", img, "-display", "none",
                      "-append", "etherusb=rndis",   # the link watcher asks RNDIS; ECM has no link to ask
                      "-qmp", "unix:%s,server=on,wait=off" % QMP, "-serial", "null", "-serial", "stdio"],
                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def rd():
    while True:
        d = p.stdout.read(1)
        if not d: return
        buf.extend(d)
threading.Thread(target=rd, daemon=True).start()
def waitfor(t, deadline):
    end = time.time() + deadline
    while time.time() < end:
        if t.encode() in buf: return True
        time.sleep(0.3)
    return False
def setlink(up):
    s = qmpconn(5); f = s.makefile("rw")
    f.readline(); f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
    f.write(json.dumps({"execute": "set_link", "arguments": {"name": "usbnet0", "up": up}}) + "\n"); f.flush(); f.readline()
    s.close()
try:
    if waitfor("etherusb: default route via", 180):
        print("HP-ADDRESS-AT-BOOT")
        setlink(False)
        if waitfor("etherusb: link down; 10.0.2.15 removed", 30):
            print("HP-REMOVED-ON-DOWN")
        mark = len(buf)
        setlink(True)
        end = time.time() + 90
        while time.time() < end:
            tail = bytes(buf[mark:])
            if b"etherusb: link up" in tail and b"etherusb: default route via" in tail:
                print("HP-RESTORED-ON-UP"); break
            time.sleep(0.3)
finally:
    p.kill()
sys.stdout.write(buf.decode(errors="replace").replace("\r", ""))
PYEOF
)"
    if ! grep -q '^HP-ADDRESS-AT-BOOT$' <<<"$HPOUT"; then
        fail "hot plug: ether0 got no address at boot, so the link could not be pulled"
    else
        if grep -q '^HP-REMOVED-ON-DOWN$' <<<"$HPOUT"; then
            pass "hot plug: a wired link that goes down gives up its address, so another interface can carry the subnet"
        else
            fail "hot plug: the address stayed on a dead link -- $(grep -a 'etherusb: link' <<<"$HPOUT" | head -2 | tr '\n' ' ')"
        fi
        if grep -q '^HP-RESTORED-ON-UP$' <<<"$HPOUT"; then
            pass "hot plug: a wired link that comes back gets its address and default route again from DHCP"
        else
            fail "hot plug: the link came back and was not configured -- $(grep -a 'etherusb: link' <<<"$HPOUT" | tail -2 | tr '\n' ' ')"
        fi
    fi
else
    echo "      (wired hot plug not checked: BAREMETAL_QEMU_PATCHED is unset; see tests/host/qemu/README.md)"
fi

#
#     The same again on FAT32, which is a different filesystem.
#
#     Not a variation on a theme: FAT32 announces itself by leaving the
#     ORIGINAL fields empty -- zero sectors-per-FAT, zero root entries --
#     and puts the real values elsewhere, and its root directory is an
#     ordinary cluster chain rather than a reserved area. dossrv as
#     imported read FAT12 and FAT16 only, so the Raspberry Pi's own boot
#     partition (type 0x0C) mounted and listed nothing.
#
#     This is the case that matters on the actual hardware, so it gets
#     its own fixture rather than being assumed to follow from FAT16.
#
SD32="$BUILD/$PLAT-sd32.img"
python3 - "$SD32" <<'PYEOF'
import struct, sys

SEC   = 512
PSTART = 2048
PSECS  = 131072          # 64MB, enough to be a genuine FAT32
SPC    = 1
RESV   = 32
NFAT   = 2
FATSZ  = 1024            # sectors per FAT, comfortably enough

part = bytearray(PSECS * SEC)

bs = bytearray(SEC)
bs[0:3]   = b"\xEB\x58\x90"
bs[3:11]  = b"INFRNODE"
struct.pack_into("<H", bs, 11, SEC)
bs[13] = SPC
struct.pack_into("<H", bs, 14, RESV)
bs[16] = NFAT
struct.pack_into("<H", bs, 17, 0)      # root entries: ZERO, this is FAT32
struct.pack_into("<H", bs, 19, 0)      # 16-bit total: zero, see offset 32
bs[21] = 0xF8
struct.pack_into("<H", bs, 22, 0)      # 16-bit sectors/FAT: ZERO, see 36
struct.pack_into("<H", bs, 24, 32)
struct.pack_into("<H", bs, 26, 64)
struct.pack_into("<I", bs, 28, PSTART)
struct.pack_into("<I", bs, 32, PSECS)
struct.pack_into("<I", bs, 36, FATSZ)  # the real sectors per FAT
struct.pack_into("<H", bs, 40, 0)      # ext flags
struct.pack_into("<H", bs, 42, 0)      # version
struct.pack_into("<I", bs, 44, 2)      # the root's first CLUSTER
struct.pack_into("<H", bs, 48, 1)      # FSInfo sector
struct.pack_into("<H", bs, 50, 6)      # backup boot sector
bs[64] = 0x80
bs[66] = 0x29
struct.pack_into("<I", bs, 67, 0x32323232)
bs[71:82] = b"INFR32     "
bs[82:90] = b"FAT32   "
bs[510] = 0x55; bs[511] = 0xAA
part[0:SEC] = bs

CONTENT = b"fat32 works on bare metal\n"

# Cluster 2 is the root directory, cluster 3 is the file. Entries are
# 32 bits and the top four are reserved, hence 0x0FFFFFFF for a chain
# end rather than 0xFFFFFFFF.
fat = bytearray(FATSZ * SEC)
struct.pack_into("<I", fat, 0, 0x0FFFFFF8)
struct.pack_into("<I", fat, 4, 0x0FFFFFFF)
struct.pack_into("<I", fat, 8, 0x0FFFFFFF)   # root, one cluster
struct.pack_into("<I", fat, 12, 0x0FFFFFFF)  # the file, one cluster
for i in range(NFAT):
    off = (RESV + i*FATSZ) * SEC
    part[off:off+len(fat)] = fat

data = (RESV + NFAT*FATSZ) * SEC             # cluster 2 begins here
d = bytearray(32)
d[0:11] = b"HELLO32 TXT"
d[11] = 0x20
struct.pack_into("<H", d, 20, 0)             # start cluster, HIGH half
struct.pack_into("<H", d, 26, 3)             # start cluster, low half
struct.pack_into("<I", d, 28, len(CONTENT))
part[data:data+32] = d

fileoff = data + (3-2)*SPC*SEC
part[fileoff:fileoff+len(CONTENT)] = CONTENT

buf = bytearray(256*1024*1024)               # power of two, for QEMU
e = bytearray(16)
e[0] = 0x80
e[4] = 0x0C                                  # FAT32 LBA
struct.pack_into("<I", e, 8, PSTART)
struct.pack_into("<I", e, 12, PSECS)
buf[446:462] = e
buf[510] = 0x55; buf[511] = 0xAA
buf[PSTART*SEC : PSTART*SEC + len(part)] = part
open(sys.argv[1], "wb").write(buf)
PYEOF

QEMUARGS="$SAVEDARGS -drive file=$SD32,if=sd,format=raw"
FS32="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        'ls /n/dos' \
        'cat /n/dos/HELLO32.TXT' \
        'echo cluster-owner > /n/dos/badent-1' \
        'ls -l /n/dos' \
        'rm /n/dos/badent-1' \
        'ls /n/dos')"
QEMUARGS="$SAVEDARGS"
FS32="$(tr -d '\r' <<<"$FS32")"
printf '%s\n' "$FS32" > "$BUILD/$PLAT-shell-fat32.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- fat32 ---"; echo "$FS32"; }

if grep -q 'fat32 works on bare metal' <<<"$FS32"; then
    pass "a FAT32 filesystem is mounted and read (the Pi boot partition's format)"
else
    fail "FAT32 could not be read"
fi

#
#     A healthy file that merely LOOKS like a damage alias.
#
#     dossrv names an entry it cannot present -- control characters, a
#     slash, an empty name -- badent-<location>, and rm on that alias
#     zaps the directory entry alone, deliberately leaving the clusters
#     (the start-cluster word of a damaged entry is not to be trusted).
#     The test for "is this the damaged case" used to be a prefix match
#     on the name handed OUT, so a healthy file someone had called
#     badent-1 took the same path: gone from the directory, its cluster
#     chain still allocated and reachable from nowhere.
#
#     The check is made from outside, on the image the guest wrote,
#     the way fsck would: every allocated cluster must be reachable
#     from the root directory. The deleted entry has to be there too,
#     or a session that never created the file passes for free.
#
python3 - "$SD32" <<'PYEOF' > "$BUILD/$PLAT-badent.txt" 2>&1
import struct, sys
img = open(sys.argv[1], "rb").read()
SEC = 512
pstart = struct.unpack_from("<I", img, 446 + 8)[0]
bs = img[pstart*SEC : pstart*SEC + SEC]
spc = bs[13]
resv = struct.unpack_from("<H", bs, 14)[0]
nfat = bs[16]
fatsz = struct.unpack_from("<I", bs, 36)[0]
rootclus = struct.unpack_from("<I", bs, 44)[0]
fatoff = (pstart + resv) * SEC
data = (pstart + resv + nfat*fatsz) * SEC
nclus = fatsz * SEC // 4

def fat(n):
    return struct.unpack_from("<I", img, fatoff + 4*n)[0] & 0x0FFFFFFF

def chain(n):
    out = []
    while 2 <= n < 0x0FFFFFF8 and n not in out and len(out) < nclus:
        out.append(n)
        n = fat(n)
    return out

def cluster(n):
    off = data + (n-2)*spc*SEC
    return img[off : off + spc*SEC]

reachable = set()
deleted = 0
def walk(start, depth):
    global deleted
    ch = chain(start)
    reachable.update(ch)
    for c in ch:
        b = cluster(c)
        for o in range(0, len(b), 32):
            e = b[o:o+32]
            if e[0] == 0:
                return
            if e[0] == 0xE5:
                if e[1:6] == b"ADENT":
                    deleted += 1
                continue
            if e[11] & 0x08:                 # long-name piece or volume label
                continue
            if e[0:1] == b".":
                continue
            if e[0:6] == b"BADENT":
                print("LIVE-BADENT")
            st = (struct.unpack_from("<H", e, 20)[0] << 16) | struct.unpack_from("<H", e, 26)[0]
            if st >= 2:
                if e[11] & 0x10 and depth < 8:
                    walk(st, depth + 1)
                else:
                    reachable.update(chain(st))

walk(rootclus, 0)
allocated = {n for n in range(2, nclus) if fat(n) != 0}
lost = sorted(allocated - reachable)
print("DELETED-BADENT" if deleted else "NO-DELETED-BADENT")
print("LOST %d %s" % (len(lost), lost[:8]))
PYEOF
BADOUT="$(cat "$BUILD/$PLAT-badent.txt")"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- badent ---"; echo "$BADOUT"; }
if grep -q 'DELETED-BADENT' <<<"$BADOUT" && ! grep -q 'LIVE-BADENT' <<<"$BADOUT"; then
    pass "a file named badent-1 is created and removed through dossrv"
else
    fail "the badent-1 fixture was not created and removed ($(tr '\n' ' ' <<<"$BADOUT"))"
fi
if grep -q '^LOST 0 ' <<<"$BADOUT"; then
    pass "removing a healthy file that is merely named badent-* frees its clusters"
else
    fail "clusters left allocated and unreachable after rm ($(grep '^LOST' <<<"$BADOUT"))"
fi

#
#     Installing the running kernel onto the card.
#
#     The machine boots by having a host push an image down the serial
#     line, which is fine for development and is not a way to own a
#     computer. The image is already in memory -- it is what was loaded
#     and what is executing -- so #B publishes it and installing it is
#     an ordinary cp through an ordinary filesystem.
#
#     The assertion is made from OUTSIDE the guest and against the
#     ACTUAL kernel file: the bytes on the card must equal the bytes of
#     the image that was booted. That is what catches the failure this
#     device is designed around -- serving the live memory instead of a
#     snapshot, which hands out a kernel whose data segment is whatever
#     it had become while running, and would boot into a state no fresh
#     image was ever in.
#
cp "$SD32" "$BUILD/$PLAT-sdinstall.img"
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$QEMUARGS" \
         "$BUILD/$PLAT-sdinstall.img" <<'PYEOF' > "$BUILD/$PLAT-install.txt" 2>&1
import subprocess, sys, time, threading
qemu, img, extra, sd = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img,
                     "-drive", "file=%s,if=sd,format=raw" % sd,
                     "-display", "none", "-serial", "null", "-serial", "stdio"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
deadline = time.time() + 90
while time.time() < deadline and b"starting the shell" not in buf:
    time.sleep(0.2)
time.sleep(3)
try:
    p.stdin.write(b"path=(/dis .)\r"); p.stdin.flush(); time.sleep(1.5)
    p.stdin.write(b"cp /dev/bootimage /n/dos/INFRNODE.IMG\r"); p.stdin.flush()
    time.sleep(35)
    p.stdin.write(b"ls -l /n/dos/INFRNODE.IMG\r"); p.stdin.flush(); time.sleep(3)
except Exception:
    pass
p.kill(); p.wait()
sys.stdout.write(bytes(buf).decode(errors="replace"))
PYEOF

if python3 -c "
import sys
img = open('$BUILD/$PLAT-kernel.img','rb').read()
card = open('$BUILD/$PLAT-sdinstall.img','rb').read()
i = card.find(img[:4096])
sys.exit(0 if i >= 0 and card[i:i+len(img)] == img else 1)
" 2>/dev/null; then
    pass "the running kernel installs itself onto the card, byte for byte"
else
    fail "the kernel written to the card does not match the image that booted"
fi

#
#     And a write, in a kernel built only for this.
#
#     A write test needs somewhere to write, and picking a sector that
#     "looks free" on a real board eventually destroys the machine the
#     test runs on. So the write path is compiled in ONLY under
#     -DSDWRITETEST, against a scratch image, and is not in the kernel
#     that goes to hardware.
#
if build_kernel "$BUILD/$PLAT-sdwrite.img" "" "-DSDWRITETEST"; then
    cp "$SDIMG" "$BUILD/$PLAT-sdw.img"
    QEMUARGS="$SAVEDARGS -drive file=$BUILD/$PLAT-sdw.img,if=sd,format=raw"
    SDWOUT="$(boot_kernel "$BUILD/$PLAT-sdwrite.img" 20)"
    QEMUARGS="$SAVEDARGS"
    OUT_SAVED="$OUT"; OUT="$SDWOUT"
    check "write/read round trip OK" "a block written to the card reads back byte for byte"
    refute "WRITE ROUND TRIP CORRUPT" "the written block was not corrupted"
    OUT="$OUT_SAVED"

    # The host can see it too, which is a check the guest cannot fake.
    if python3 -c "
import sys
d = open('$BUILD/$PLAT-sdw.img','rb').read()
b = d[10000*512:10000*512+512]
sys.exit(0 if b == bytes((i ^ 0x5A) & 0xff for i in range(512)) else 1)
" 2>/dev/null; then
        pass "the written block is on the card image as seen from outside the guest"
    else
        fail "the block the guest claims it wrote is not in the image"
    fi
else
    fail "the SD write-test kernel failed to build"
fi

#
#     The same card through the Arasan, in a kernel built only for this.
#
#     The card left the Arasan so that the WiFi chip can have it, and
#     the Arasan backend stayed in the tree so that the old path is
#     still there to bisect against: a card that reads on one
#     controller and not the other is a controller fault, and one that
#     reads on neither is the card layer's. This boot keeps that path
#     honest, and it is also the negative case for the bus check above
#     -- the SAME question to QEMU must give the OTHER answer, or the
#     check is not telling the controllers apart.
#
if build_kernel "$BUILD/$PLAT-sdarasan.img" "" "-DSDCARD_ARASAN"; then
    SDAOUT="$(sd_boot "$BUILD/$PLAT-sdarasan.img" "$SDIMG" sd10)"
    [[ "$VERBOSE" -eq 1 ]] && { echo "  --- sd (arasan) ---"; grep 'sd\|gpio: pin48\|QTREE' <<<"$SDAOUT"; }
    OUT_SAVED="$OUT"; OUT="$SDAOUT"
    check "sd: emmc: card ready, standard capacity (byte addressed), 64 MB" \
                                    "-DSDCARD_ARASAN: the Arasan path identifies the card, its responses normalised to the raw layout"
    check "sd: MBR ok"              "-DSDCARD_ARASAN: sector 0 reads back with a valid boot signature"
    check "start 2048 sectors 65536" "-DSDCARD_ARASAN: the partition table holds the values the image was built with"
    refute "sd: cannot read"        "-DSDCARD_ARASAN: no read failed"
    check "ether4330: the Arasan holds the card" \
                                    "-DSDCARD_ARASAN: the radio is not probed because the card owns the Arasan"
    OUT="$OUT_SAVED"
    if grep -q 'QTREE-SDCARD-BUS: sdhci-bus' <<<"$SDAOUT"; then
        pass "-DSDCARD_ARASAN: QEMU shows the sd-card under sdhci-bus, so the bus check tells the controllers apart"
    elif grep -q 'QTREE-SDCARD-BUS: no-qmp' <<<"$SDAOUT"; then
        skip "no QMP connection, so the Arasan variant's bus could not be read from QEMU"
    else
        fail "-DSDCARD_ARASAN: the card is not on the Arasan's bus ($(grep -o 'QTREE-SDCARD-BUS: .*' <<<"$SDAOUT"))"
    fi
else
    fail "the -DSDCARD_ARASAN kernel failed to build"
fi

#
# 3h. A device plugged in AFTER boot is noticed.
#
#     The bus used to be walked once and never again, so a keyboard
#     connected after boot was invisible until the machine restarted --
#     which is indistinguishable from the keyboard being broken, and is
#     exactly how it was reported.
#
#     QEMU can add a USB device to a running machine, so the thing that
#     was missing is the thing this tests: boot with NO keyboard,
#     confirm the driver is not running, then plug one in and require
#     that the driver claims it without a reboot.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$QEMUARGS" <<'PYEOF' > "$BUILD/$PLAT-hotplug.txt" 2>&1
import subprocess, socket, json, time, sys, threading, os
qemu, img, extra = sys.argv[1], sys.argv[2], sys.argv[3]
QMP = os.path.join(os.environ["QMPDIR"], "6")   # this run's own socket
def qmpconn(timeout=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(QMP); return s
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img,
                     "-display", "none", "-serial", "null", "-serial", "stdio",
                     "-qmp", f"unix:{QMP},server=on,wait=off"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
try:
    s = None
    deadline = time.time() + 20
    while time.time() < deadline and s is None:
        try:
            s = qmpconn(1)
        except OSError:
            time.sleep(0.3)
    if s is None:
        print("SKIP no QMP"); p.kill(); sys.exit(0)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()

    # Let the boot walk finish with nothing attached.
    deadline = time.time() + 90
    while time.time() < deadline and b"starting the shell" not in buf:
        time.sleep(0.2)
    time.sleep(8)
    before = bytes(buf)

    # Now plug a keyboard in.
    f.write(json.dumps({"execute": "device_add",
        "arguments": {"driver": "usb-kbd", "id": "hotkbd"}}) + "\n")
    f.flush(); f.readline()

    time.sleep(15)
    mid = bytes(buf)

    # Pull it out again: the watcher must say so, devusb must detach
    # it so the driver exits at once rather than after a run of
    # timeouts, and the endpoints must come back.
    f.write(json.dumps({"execute": "device_del",
        "arguments": {"id": "hotkbd"}}) + "\n")
    f.flush(); f.readline()
    time.sleep(8)
    gone = bytes(buf)

    # And plug it back in: enumerated and claimed a second time.
    f.write(json.dumps({"execute": "device_add",
        "arguments": {"driver": "usb-kbd", "id": "hotkbd2"}}) + "\n")
    f.flush(); f.readline()
    time.sleep(15)
    kbdback = bytes(buf)

    # The Ethernet. QEMU cannot unplug it: device_del of a usb-net with
    # a transfer in flight trips an assertion in QEMU's USB core
    # (usb_ep_get: dev != NULL) and QEMU dies. What a detached device
    # does to the kernel data path -- the reader's transfer fails and
    # it unbinds -- is the same release the unbind verb performs, so
    # ask for that from the guest's console, then run the driver again
    # for the same device: it must bind again, unbind the interface
    # the first run left on /net/ether0, and configure an address.
    # The driver's first run must have finished -- its last act is a
    # ping to 8.8.8.8 -- or it still holds the device's endpoints and
    # the second run cannot open them.
    deadline = time.time() + 150
    while time.time() < deadline and b"8.8.8.8" not in buf:
        time.sleep(0.5)
    time.sleep(8)
    p.stdin.write(b"echo unbind > '#l/ether0/clone'\r"); p.stdin.flush()
    time.sleep(6)
    ethgone = bytes(buf)
    p.stdin.write(b"etherusb ep3.0\r"); p.stdin.flush()
    # DHCP takes its full ~45s of retries before the fallback address
    # is configured; wait for the address line rather than a guess.
    deadline = time.time() + 150
    while time.time() < deadline and b"on ipifc" not in buf[len(ethgone):]:
        time.sleep(0.5)
    time.sleep(3)
    s.close()
finally:
    p.kill(); p.wait()

after = bytes(buf)
print("BEFORE-CLEAN" if b"kbdusb:" not in before else "BEFORE-DIRTY")
tail = mid[len(before):]
print("ATTACH-SEEN" if b"device attached" in tail else "ATTACH-MISSED")
print("CLAIMED" if b"kbdusb:" in tail and b"ready on endpoint" in tail else "NOT-CLAIMED")
t2 = gone[len(mid):]
print("REMOVE-SEEN" if b"device removed" in t2 else "REMOVE-MISSED")
print("DRIVER-EXITED" if b"detached" in t2 else "DRIVER-STUCK")
t3 = kbdback[len(gone):]
print("RECLAIMED" if b"kbdusb:" in t3 and b"ready on endpoint" in t3 else "NOT-RECLAIMED")
t4 = ethgone[len(kbdback):]
print("ETH-UNBOUND" if b"kernel data path unbound" in t4 else "ETH-STUCK")
print("ETH-PROCS-EXITED" if b"reader exits" in t4 and b"writer exits" in t4 else "ETH-PROCS-STUCK")
t5 = after[len(ethgone):]
print("ETH-REBOUND" if b"kernel data path bound" in t5 else "ETH-NOT-REBOUND")
print("ETH-STALE-CLEARED" if b"unbound stale interface" in t5 else "ETH-STALE-LEFT")
print("ETH-READDRESSED" if b"on ipifc" in t5 else "ETH-NO-ADDRESS")
PYEOF

HOTOUT="$(cat "$BUILD/$PLAT-hotplug.txt")"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- hotplug ---"; echo "$HOTOUT"; }
if grep -q '^SKIP' <<<"$HOTOUT"; then
    skip "usb hotplug ($(grep '^SKIP' <<<"$HOTOUT" | head -1))"
else
    # The "before" check is what stops this passing for the wrong
    # reason: if a keyboard were somehow present at boot, the driver
    # would claim it then and the test would look like hotplug worked.
    if grep -q 'BEFORE-CLEAN' <<<"$HOTOUT"; then
        pass "the machine boots with no keyboard and no keyboard driver"
    else
        fail "a keyboard driver was already running before anything was plugged in"
    fi
    if grep -q 'ATTACH-SEEN' <<<"$HOTOUT"; then
        pass "the hub watcher notices a port change after boot"
    else
        fail "plugging a device in after boot went unnoticed"
    fi
    if grep -q 'CLAIMED' <<<"$HOTOUT"; then
        pass "a device plugged in after boot is enumerated and claimed by its driver"
    else
        fail "the hotplugged device was never claimed by a driver"
    fi
    if grep -q 'REMOVE-SEEN' <<<"$HOTOUT"; then
        pass "the hub watcher notices a device being unplugged"
    else
        fail "unplugging a device went unnoticed"
    fi
    if grep -q 'DRIVER-EXITED' <<<"$HOTOUT"; then
        pass "the unplugged device is detached in devusb and its driver exits at once"
    else
        fail "the driver of an unplugged device did not exit"
    fi
    if grep -q 'RECLAIMED' <<<"$HOTOUT"; then
        pass "a device plugged back in is enumerated and claimed again"
    else
        fail "the replugged device was not claimed again"
    fi
    if grep -q 'ETH-UNBOUND' <<<"$HOTOUT"; then
        pass "the kernel Ethernet data path can be released (what a detached device causes)"
    else
        fail "the kernel Ethernet data path would not let go"
    fi
    if grep -q 'ETH-PROCS-EXITED' <<<"$HOTOUT"; then
        pass "both kernel data-path processes leave when the path is released"
    else
        fail "a kernel data-path process stayed behind after the release"
    fi
    if grep -q 'ETH-REBOUND' <<<"$HOTOUT"; then
        pass "the Ethernet driver run again binds the kernel data path again"
    else
        fail "the Ethernet could not be bound a second time"
    fi
    if grep -q 'ETH-STALE-CLEARED' <<<"$HOTOUT"; then
        pass "the interface the first run left on /net/ether0 is unbound before a new one is made"
    else
        fail "a stale IP interface was left bound to /net/ether0"
    fi
    if grep -q 'ETH-READDRESSED' <<<"$HOTOUT"; then
        pass "the Ethernet run again gets an address again"
    else
        fail "the Ethernet run again was never configured"
    fi
fi

#
# 3i. The draw device.
#
#     /dev/draw is the whole basis of a GUI here: Tk, wm and everything
#     above them speak to it and to nothing else. What is asserted is
#     the connection header the draw protocol hands back when a client
#     attaches, because it carries the three things that have to be
#     right for anything drawn to come out looking like what was meant:
#
#       the CHANNEL, x8r8g8b8, which is not a guess -- mailbox.c asks
#       the firmware for byte order 0, putting blue at the lowest
#       address, so a little-endian load reads 0xXXRRGGBB. Get it wrong
#       and everything draws, in the wrong colours.
#
#       the GEOMETRY, which comes from the firmware's own idea of the
#       display rather than from a constant here.
#
#     #i is bound by the test rather than at boot, because attaching
#     the draw device is what takes the framebuffer away from the text
#     console -- binding it at boot cost every machine its console to a
#     window system that was never going to start.
#
DRAWOUT="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        "bind '#i' /dev" \
        'ls /dev/draw' \
        'cat /dev/draw/new')"
DRAWOUT="$(tr -d '\r' <<<"$DRAWOUT")"
printf '%s\n' "$DRAWOUT" > "$BUILD/$PLAT-shell-draw.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- draw ---"; echo "$DRAWOUT"; }

OUT_SAVED="$OUT"; OUT="$DRAWOUT"
check "/dev/draw/new"                "the draw device serves a namespace"
check "console released to the draw" "attaching hands the framebuffer over from the text console"
OUT="$OUT_SAVED"

#
# 3i2. A Limbo program's view of the screen.
#
#      The header above proves the CONNECTION. This proves the pixels,
#      and proves them through the whole stack rather than around it:
#      $Draw (libinterp/draw.c) is a client of the draw protocol,
#      libdraw is the library it is written against, devdraw serves the
#      protocol and does the compositing through libmemdraw, and
#      screen.c says where the framebuffer is. drawtest asks for a
#      colour, draws with it, and reads a pixel back with the protocol's
#      own read.
#
#      The colour is checked channel by channel, which is what catches
#      a byte-order mistake: red and blue swapped draws perfectly and
#      reads back the wrong number.
#
DRAW2="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        "bind '#i' /dev" \
        'drawtest')"
DRAW2="$(tr -d '\r' <<<"$DRAW2")"
printf '%s\n' "$DRAW2" > "$BUILD/$PLAT-shell-drawtest.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- drawtest ---"; echo "$DRAW2"; }

OUT_SAVED="$OUT"; OUT="$DRAW2"
check "drawtest: \$Draw loaded"        "a Limbo program can load the \$Draw builtin module"
check "drawtest: display "             "Display.allocate attaches to the draw device"
check "drawtest: pixel r=0x33 g=0x66 b=0x99" \
                                       "readpixels returns the exact colour that was drawn"
check "drew and read back the colour"  "the graphics stack is correct end to end"
check "opened the built-in font"       "the font compiled into libdraw opens on a machine with no font files"
check "through a full mask r=0x33 g=0x66 b=0x99" \
                                       "a one-bit mask passes the source colour through -- the path glyphs are drawn by"
check "text drew with the built-in font" \
                                       "string drawing puts ink on the screen, not just advance"
OUT="$OUT_SAVED"

#
# 3i2b. The touch decoder, without a panel.
#
#      QEMU has no panel to offer, so this is the one part of the touch
#      path an emulator can check: the driver's decoder and clamp,
#      against bytes laid out the way the firmware lays them out.
#
TOUCH2="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        'touch -t' \
        'usbserial -t' \
        'mouseusb -t' \
        'ls /dev/touch')"
TOUCH2="$(tr -d '\r' <<<"$TOUCH2")"
printf '%s\n' "$TOUCH2" > "$BUILD/$PLAT-shell-touch.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- touch ---"; echo "$TOUCH2"; }

OUT_SAVED="$OUT"; OUT="$TOUCH2"
check "touch: selftest OK"            "the touch decoder reads the FT5406 layout and clamps to the panel; its frames reach touchgest (a held finger is button 3)"
check "/dev/touch.*does not exist"     "/dev/touch is absent under emulation, not present and broken"
check "usbserial: selftest OK"        "usbserial: FTDI baud divisors, line settings for FTDI, CP210x and ACM, and the ports found in a Pico's and an FT2232's descriptors"
check "mouseusb: selftest OK"         "mouseusb: a tablet's and a touchscreen's report descriptors parsed and decoded; a multi-touch digitizer's fingers, its frames (hybrid too) and device mode, through touchgest; the tablet no touch screen"
OUT="$OUT_SAVED"

#
# 3i3. Tk.
#
#      One layer up from $Draw, and the layer at which a GUI stops
#      being "the screen works" and becomes something a program can be
#      written against. What is asserted is the whole path: the module
#      registers, a toplevel is allocated on a real Display, the
#      command parser accepts good commands AND rejects bad ones, the
#      packer computes a geometry, and the widget puts the pixels it
#      was told to into the toplevel's image.
#
#      Not asserted: that any of it reaches the screen. Compositing a
#      toplevel onto the display is a window manager's job and there is
#      no window manager yet.
#
TKOUT="$(shell_session "$BUILD/$PLAT-kernel.img" \
        'path=(/dis .)' \
        "bind '#i' /dev" \
        'tktest')"
TKOUT="$(tr -d '\r' <<<"$TKOUT")"
printf '%s\n' "$TKOUT" > "$BUILD/$PLAT-shell-tktest.txt"
[[ "$VERBOSE" -eq 1 ]] && { echo "  --- tktest ---"; echo "$TKOUT"; }

OUT_SAVED="$OUT"; OUT="$TKOUT"
check "tktest: \$Tk loaded"            "a Limbo program can load the \$Tk builtin module"
check "tktest: toplevel made"          "Tk allocates a toplevel on a Display without a window manager"
check "parser rejects a bad option"    "the Tk command parser reports errors instead of accepting anything"
check "tktest: widget pixel r=0x33 g=0x66 b=0x99" \
                                       "a packed widget drew the colour it was given"
check "the widget drew the colour"     "the widget set works end to end"
check "text rendered with the built-in font" \
                                       "a label draws glyphs with libdraw's compiled-in font, with no /fonts on the machine"
OUT="$OUT_SAVED"

if grep -qE 'x8r8g8b8' <<<"$DRAWOUT"; then
    pass "a draw client attaches and the screen is x8r8g8b8 as the firmware was asked for"
else
    fail "no draw connection, or the wrong pixel channel"
fi

# The geometry in the header must be the framebuffer's, not a constant.
FBDIM="$(grep -oE 'fb:   [0-9]+x[0-9]+x32' <<<"$OUT" | head -1 | sed 's/fb:   //;s/x32//')"
if [[ -n "$FBDIM" ]] && grep -qE "${FBDIM%x*} +${FBDIM#*x}" <<<"$DRAWOUT"; then
    pass "the draw screen is the size the firmware reported ($FBDIM)"
else
    fail "draw screen geometry does not match the framebuffer ($FBDIM)"
fi

#
# 3e. A reboot that does not need the shell.
#
#     "echo reboot > /dev/sysctl" needs a shell sitting at a prompt, and
#     during development it very often is not: the board is part way
#     through a boot, or the console is busy printing, and the typed
#     command interleaves with that output and is mangled. It then fails
#     SILENTLY -- the characters were consumed by a line nobody ran --
#     and the only way back is the power switch. That happened twice in
#     one session.
#
#     Ctrl-T Ctrl-T r is handled in kbdputc, character by character,
#     before the line discipline and before any shell. devcons already
#     binds 'r' to rexit, and exit() on this board resets into
#     serialboot -- which is exactly where a development reboot wants to
#     land, since that is what receives the next image.
#
#     Asserted by the machine actually going round: the banner appears
#     twice in one capture.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$QEMUARGS" <<'PYEOF' > "$BUILD/$PLAT-rebootkey.txt" 2>&1
import subprocess, sys, time, threading
qemu, img, extra = sys.argv[1], sys.argv[2], sys.argv[3]
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img,
                      "-display", "none", "-serial", "null", "-serial", "stdio"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
try:
    deadline = time.time() + 60
    while time.time() < deadline and b"starting the shell" not in buf:
        time.sleep(0.2)
    time.sleep(2)
    p.stdin.write(b"\x14\x14r"); p.stdin.flush()
    # exit() waits a few seconds before pulling the watchdog, so give the
    # machine time to come back and say so. Four seconds killed QEMU
    # after the reset had been announced but before the second banner.
    time.sleep(12)
except Exception:
    pass
p.kill(); p.wait()
sys.stdout.write(bytes(buf).decode(errors="replace"))
PYEOF

BOOTS="$(grep -c 'InferNode bare-metal' "$BUILD/$PLAT-rebootkey.txt")"
if grep -q 'kernel exit: resetting' "$BUILD/$PLAT-rebootkey.txt" && [[ "$BOOTS" -ge 2 ]]; then
    pass "Ctrl-T Ctrl-T r reboots the machine without a shell (booted $BOOTS times)"
else
    fail "the reboot debug key did not restart the machine (boots=$BOOTS)"
fi

#
# 4. The panic path reports instead of hanging.
#
#    Regression guard for the failure mode this whole layer exists to
#    prevent: a fault that produces silence. Build a variant whose kmain
#    executes an undefined instruction and confirm it decodes and panics.
#
VARIANT="$BUILD/$PLAT-main-fault.c"
cat > "$VARIANT" <<'EOF'
#include "u.h"
#include "../port/lib.h"
#include "mem.h"
#include "dat.h"
#include "io.h"
#include "ureg.h"
#include "fns.h"

/* main.c normally defines these; the variant replaces main.c.
 * m is not defined here: since the SMP work it is the x28 register
 * (dat.h), and l.S points it at machs[0] before kmain runs.  up is a
 * macro over it for the same reason.  The secondary-core plumbing
 * (machs, smpboot, squidboy) is referenced from l.S even though this
 * variant never releases a secondary, so stub it. */
Conf conf;
Mach machs[MAXMACH];
struct Active active;
uintptr dtbptr;		/* l.S stores it; see os/arm64/fns.h */

typedef struct Smpboot Smpboot;
struct Smpboot { uvlong sp; uvlong mach; uvlong entry; };
Smpboot smpboot[MAXMACH];
void squidboy(void) { for(;;) __asm__ volatile("wfe"); }
void idlewake(void) { }
void (*kproftick)(ulong);
void (*proctrace)(Proc*, int, vlong);
void (*screenputs)(char*, int);

void confinit(void) { }
void idlehands(void) { __asm__ volatile("wfi"); }
void procsave(Proc *p) { USED(p); }
void procrestore(Proc *p) { USED(p); }
void kprocchild(Proc *p, void (*f)(void*), void *a) { USED(p); USED(f); USED(a); }

void
kmain(void)
{
	uartinit();
	trapinit();
	/* panic() goes through devcons, which discards output with no
	 * console queue and no serial hook -- so wire the serial hook. */
	serwrite = uartputs;
	uartputstr("\nfault-injection variant\n");
	__asm__ volatile(".word 0x00000000");
	uartputstr("BUG: execution continued past an undefined instruction\n");
	for(;;)
		__asm__ volatile("wfe");
}
EOF

if build_kernel "$BUILD/$PLAT-fault.img" "$VARIANT"; then
    FOUT="$(boot_kernel "$BUILD/$PLAT-fault.img" 10)"
    info "--- fault variant output ---"
    [[ "$VERBOSE" -eq 1 ]] && echo "$FOUT"

    if grep -q "unhandled exception" <<<"$FOUT"; then
        pass "undefined instruction is caught and reported"
    else
        fail "undefined instruction did not produce a fault report"
    fi
    if grep -q "panic:" <<<"$FOUT"; then
        pass "fatal fault panics rather than hanging silently"
    else
        fail "fatal fault did not panic"
    fi
    if grep -q "BUG: execution continued" <<<"$FOUT"; then
        fail "execution continued past an undefined instruction"
    else
        pass "execution did not run past the faulting instruction"
    fi
else
    fail "fault-injection variant failed to build"
    [[ "$VERBOSE" -eq 1 ]] && tail -20 "$BUILD/cc.log"
fi

#
# 3j. The radio's file interface, with no radio underneath it.
#
#     WHAT THIS CAN AND CANNOT PROVE. QEMU's raspi3b has no CYW43455
#     and no SDIO function device of any kind, so nothing here says
#     anything about frames, scanning or joining a network -- those
#     are board work and the README says so. What it does say is that
#     the file interface exists and behaves: the verbs are known, the
#     arguments are parsed and refused before anything is changed, the
#     refusals name the driver, and a verb that is NOT in the table is
#     still rejected. That last one is the control: if the switch were
#     empty, every check below except it would pass on the same
#     "unknown control message" the kernel already gave.
#
#     It needs a kernel built with -DETHER4330STUB, which declares the
#     radio present without probing for it and does nothing else. With
#     a real probe the attach refuses (that check is in the filesystem
#     section above, and is the one that proves devether selects
#     instance 1) and the whole tree beneath #l1 is unreachable, so
#     the alternative to this variant is not a weaker test -- it is no
#     test of the interface at all.
#
#     Nothing here greps the boot log for a string the boot log would
#     have carried anyway. Every message asserted below is produced by
#     a write this session made, and is attributed to that write by the
#     marker printed immediately before it.
#
if build_kernel "$BUILD/$PLAT-wifi.img" "" "-DETHER4330STUB"; then
    WOUT="$(shell_session "$BUILD/$PLAT-wifi.img" \
        'bind -a '\''#l1'\'' /net' \
        'cat /net/ether1/ifstats' \
        'cat /net/ether1/clone' \
        'echo WIFI1; echo essid mynet > /net/ether1/0/ctl' \
        'echo WIFI2; echo scanbs 5 > /net/ether1/0/ctl' \
        'echo WIFI3; echo crypt wep > /net/ether1/0/ctl' \
        'echo WIFI4; echo txkey zz ccmp:000102030405060708090a0b0c0d0e0f@0 > /net/ether1/0/ctl' \
        'echo WIFI5; echo txkey b827eb9f19db ccmp:000102030405060708090a0b0c0d0e0f@0 > /net/ether1/0/ctl' \
        'echo WIFI6; echo auth 3014 > /net/ether1/0/ctl' \
        'echo WIFI7; echo channel 99 > /net/ether1/0/ctl' \
        'echo WIFI8; echo wibble 1 > /net/ether1/0/ctl' \
        'echo WIFI9; cat /net/ether1/ifstats')"
    WOUT="$(tr -d '\r' <<<"$WOUT")"
    printf '%s\n' "$WOUT" > "$BUILD/$PLAT-shell-wifi.txt"
    [[ "$VERBOSE" -eq 1 ]] && { echo "  --- radio ctl ---"; echo "$WOUT"; }

    # The text a session produced between one marker and the next.
    wifiseg() {
        awk -v a="$1" -v b="$2" \
            'index($0,a){f=1} f&&index($0,b){exit} f' <<<"$WOUT"
    }
    wifisays() {   # marker-from, marker-to, expected text, description
        if grep -q -- "$3" <<<"$(wifiseg "$1" "$2")"; then
            pass "$4"
        else
            fail "$4 (no '$3' between $1 and $2)"
        fi
    }

    #
    # The interface is reachable and reports itself. "radio: present"
    # is the variant's doing; every other line is the driver's.
    #
    OUT_SAVED="$OUT"; OUT="$WOUT"
    check "radio: present"      "-DETHER4330STUB: #l1 attaches and ifstats is readable"
    check "firmware: not loaded" "ifstats says the firmware has not been loaded"
    check "status: unassociated" "ifstats carries the status line a supplicant polls"
    check "crypt: off"          "ifstats reports no encryption configured"
    check "channel: 0"          "ifstats reports the channel a join would use"
    check "bssid: 000000000000" "ifstats reports no station joined"
    check "scan: 0"             "ifstats reports no scan interval set"
    check "txwin: 0"            "ifstats reports the firmware's transmit credit"
    check "txseq: 0"            "ifstats reports the transmit sequence"
    check "oq: 0"               "ifstats reports the output queue length"
    OUT="$OUT_SAVED"

    wifisays WIFI1 WIFI2 "ether4330: firmware not loaded" \
        "'essid' is a known verb and is refused for want of a firmware"
    wifisays WIFI2 WIFI3 "ether4330: firmware not loaded" \
        "'scanbs' reaches the driver through netif and is refused the same way"
    wifisays WIFI3 WIFI4 "ether4330: firmware not loaded" \
        "'crypt' is refused for want of a firmware"
    wifisays WIFI4 WIFI5 "bad ether addr" \
        "'txkey' with a malformed station address is refused on the ARGUMENT, radio or no radio"
    wifisays WIFI5 WIFI6 "ether4330: firmware not loaded" \
        "'txkey' with a well-formed address gets as far as needing a firmware"
    wifisays WIFI6 WIFI7 "bad wpa ie syntax" \
        "'auth' with an information element whose length field disagrees is refused"
    wifisays WIFI7 WIFI8 "bad channel number" \
        "'channel 99' is refused: the argument is checked, not accepted and stored"
    wifisays WIFI8 WIFI9 "unknown control message" \
        "a verb that is not in the table is still rejected -- the control that makes the eight above mean something"

    #
    # And nothing above changed the interface. A verb refused for want
    # of a firmware must not leave the driver describing a state it
    # was never put into -- "crypt wep" was refused, so "crypt:" must
    # still say off, and the channel must still be the one a join
    # would use rather than 99.
    #
    WEND="$(wifiseg WIFI9 'dRaInEd')"
    if grep -q "crypt: off" <<<"$WEND" && grep -q "channel: 0" <<<"$WEND" \
       && grep -q "status: unassociated" <<<"$WEND"; then
        pass "eight refused verbs left the interface exactly as they found it"
    else
        fail "a refused verb changed the interface's reported state"
        [[ "$VERBOSE" -eq 1 ]] && echo "$WEND"
    fi
else
    fail "the -DETHER4330STUB kernel failed to build"
    [[ "$VERBOSE" -eq 1 ]] && tail -20 "$BUILD/cc.log"
fi

# ---------------------------------------------------------------------
# The scheduler under load, with the kernel's own detectors as the
# oracle (#622, docs/PLAN9-C-UNDER-OTHER-COMPILERS.md 1).
#
#     For four days the board's Dis interpreter died of an error-stack
#     imbalance nobody could place. The cause was clang copying `m`
#     (x28) into a scratch register before dereferencing it: a process
#     interrupted between the two instructions and resumed on another
#     core read the old core's Mach through the copy, and pushed its
#     error label onto another process's stack. runproc() now resumes
#     a preempted process only on the core it left; the detectors that
#     found it stayed in the kernel, each one a line on the console:
#
#         vmachine: error stack N, expected M ...   (dis.c, the audit)
#         waserror: up is X but the stack is Y's    (proc.c, exact)
#         poperror: label pushed at ... popped at   (frame check)
#         ready: ... / runproc: ...                 (double-owner tripwires)
#
#     This runs the reproduction that used to bring one out in two to
#     five minutes -- six shell loops on /tmp, so short-lived Progs are
#     created, preempted across cores and torn down without pause --
#     for SOAKSECS seconds, and fails on any detector line. The lines
#     are cheap and silent on a healthy kernel, so the check is exact:
#     a regression of the fix, or a new fault of the same class, is one
#     grep away rather than a week. SOAKSECS=0 skips it; 90 is the
#     default and has never produced a false report.
SOAKSECS="${SOAKSECS:-90}"
if [[ "$SOAKSECS" -gt 0 ]]; then
    SOAKOUT="$(SESSION_DRAIN=$((SOAKSECS + 60)) shell_session "$BUILD/$PLAT-kernel.img" \
        '{while {~ 1 1} {echo hello-a > /tmp/a; cat /tmp/a > /dev/null; ls -l /tmp/a > /dev/null; rm /tmp/a}} &' \
        '{while {~ 1 1} {echo hello-b > /tmp/b; cat /tmp/b > /dev/null; rm /tmp/b}} &' \
        '{while {~ 1 1} {cat /dis/sh.dis > /tmp/c; cat /tmp/c | cat > /dev/null; rm /tmp/c}} &' \
        '{while {~ 1 1} {echo x | cat > /tmp/d; ls /tmp > /dev/null; rm /tmp/d}} &' \
        '{while {~ 1 1} {mkdir /tmp/dd; echo y > /tmp/dd/e; mv /tmp/dd/e /tmp/dd/f; rm /tmp/dd/f; rm /tmp/dd}} &' \
        '{while {~ 1 1} {cat /dis/sh.dis /dis/sh.dis > /tmp/big; cat /tmp/big > /dev/null; rm /tmp/big}} &' \
        "sleep $SOAKSECS")"
    SOAKOUT="$(tr -d '\r' <<<"$SOAKOUT")"
    printf '%s\n' "$SOAKOUT" > "$BUILD/$PLAT-shell-soak.txt"
    [[ "$VERBOSE" -eq 1 ]] && { echo "  --- soak session ---"; echo "$SOAKOUT" | tail -20; }
    if ! grep -q "dRaInEd" <<<"$SOAKOUT"; then
        fail "scheduler soak: the shell did not come back after $SOAKSECS s of load (wedged, or the drain deadline is too short)"
    else
        pass "scheduler soak: the shell survived $SOAKSECS s of six /tmp loops"
    fi
    SOAKBAD="$(grep -E 'vmachine: error stack|waserror: up is [^3]|poperror: label|^ready: |runproc: cpu|panic|unhandled exception|BUG: misaligned' <<<"$SOAKOUT" | head -3)"
    if [[ -z "$SOAKBAD" ]]; then
        pass "scheduler soak: no detector fired (#622 error-stack audit, up-vs-stack, frame check, double-owner tripwires)"
    else
        fail "scheduler soak: a detector fired under load: $SOAKBAD"
    fi
fi

echo ""
}

#
# The Pi 3B+ SoC. -M raspi3b fixes the CPU, so no -cpu is needed.
#
# A USB Ethernet device is attached so the bus has something on it.
#
# QEMU's raspi3b models no built-in NIC -- which was read as "networking
# cannot be developed in emulation" -- but it DOES model the DWC OTG
# controller, and it accepts a usb-net on that bus. So device presence,
# and eventually enumeration and a real driver, can all be exercised
# here rather than only on hardware.
# ---------------------------------------------------------------------
# Source-level gate: mboxprop's counts are ELEMENTS, not bytes.
#
# This exists because the runtime checks below could not catch the bug it
# guards. setpower passed `sizeof buf` where mboxprop wants a u32int
# count -- declaring a 32-byte value buffer for an 8-byte tag, reading six
# words past a two-element array and writing eight back over the caller's
# stack frame. Restoring that bug and re-running the whole suite gives 90
# green: QEMU's property handler tolerates the mismatched size and replies
# ON regardless, so asserting the reply proves nothing about the call.
#
# ---------------------------------------------------------------------
# A calling-convention error is a property of the source, so check the
# source. Anything else is theatre.
# ---------------------------------------------------------------------
if grep -n 'mboxprop(' os/bcm/*.c os/bcm2837/*.c | grep -q 'sizeof'; then
    fail "mboxprop called with sizeof -- its counts are elements, not bytes"
    grep -n 'mboxprop(' os/bcm/*.c os/bcm2837/*.c | grep 'sizeof'
else
    pass "every mboxprop call passes element counts, not sizeof"
fi

# BAREMETAL_PLATFORMS picks which machines to build and test; the
# default is every one there is. Naming one is for working on it:
#
#     BAREMETAL_PLATFORMS=virt ./tests/host/baremetal_test.sh
want_platform() {
    case " ${BAREMETAL_PLATFORMS:-bcm2837 virt bcm2711} " in *" $1 "*) return 0;; esac
    return 1
}

if want_platform bcm2837; then
run_platform bcm2837 "-M raspi3b -netdev user,id=n0 -device usb-net,netdev=n0,id=usbnet0"
fi

#
# The second machine: QEMU's virt. See os/virt/board.c for what it is
# for. Same kernel -- os/arm64, os/port, os/ip and the libraries are
# compiled from the same files with -I pointing at os/virt instead --
# and a different set of checks, because nearly everything run_platform
# asserts is about a USB bus, an SD controller or a VideoCore that this
# machine does not have.
#
# -cpu cortex-a53 is not optional: -M virt defaults to cortex-a15, a
# 32-bit CPU, even under qemu-system-aarch64, and an AArch64 kernel
# booted on one produces no output at all. It is also the board's core,
# so the JIT emits for the same part on both.
#
# Devices are all -device virtio-*-device: the MMIO transport, which is
# what os/virtio/virtio.c drives. The plain names (virtio-net-pci and
# friends, and what -drive if=virtio gives) are PCI, and land on a bus
# this kernel does not walk.
#
# qemu-xhci is a PCI device: it is what makes os/port/pci.c and
# os/virt/pciecam.c run at all, on every virt boot below.
VIRTARGS="-M virt -cpu cortex-a53 -smp 4 -m 1024 -device virtio-rng-device -device qemu-xhci"

run_virt() {
PLAT=virt
SRC="$ROOT/os/$PLAT"
QEMUARGS="$VIRTARGS"
SERIALARGS="-serial stdio"
PORTSKIP="devaudio.c devhci.c ethermii.c"
SHARED="$ROOT/os/virtio"
SHAREDSKIP=""
ARCHSKIP=""

[[ -d "$SRC" ]] || { echo "ERROR: $SRC not found" >&2; exit 1; }
platform_flags

echo -e "${BOLD}--- $PLAT (qemu $QEMUARGS) ---${NC}"

if [[ -z "$BUILDONLY" ]] && ! "$QEMU" -machine help 2>/dev/null | grep -q '^virt '; then
    skip "this QEMU build has no virt machine model"
    return
fi

if build_kernel "$BUILD/$PLAT-kernel.img" ""; then
    pass "virt: kernel cross-builds for aarch64-elf"
else
    fail "virt: kernel failed to build"
    grep -m 20 'error:\|undefined symbol' "$BUILD/cc.log"
    return
fi
[[ -n "$BUILDONLY" ]] && return

OUT="$(boot_kernel "$BUILD/$PLAT-kernel.img" 60)"
printf '%s\n' "$OUT" > "$BUILD/$PLAT-boot.txt"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"

vcheck() {   # vcheck <description> <fixed string that must be in the boot log>
    if grep -qF -- "$2" <<<"$OUT"; then pass "virt: $1"; else fail "virt: $1 -- no '$2' in the boot log"; fi
}
vrefute() {  # vrefute <description> <fixed string that must NOT be there>
    if grep -qF -- "$2" <<<"$OUT"; then fail "virt: $1 -- '$2' in the boot log"; else pass "virt: $1"; fi
}

vcheck "the banner names the machine"              "InferNode bare-metal (QEMU virt)"
vcheck "the device tree is found and sized"        "fdt:  at 0x"
vcheck "memory size comes from the device tree"    "memory 1024MB at 0x0000000040000000"
vcheck "PSCI is found, by hvc"                     "psci: hvc"
vcheck "the MMU is on with caches"                 "mmu:  on, caches on"
vrefute "the GIC has a CPU interface"              "NO GICv2 CPU INTERFACE"
vcheck "a device interrupt is delivered, twice"    "intr: device interrupt delivered"
vcheck "virtio-rng is found"                       "(entropy)"
vcheck "entropy comes from virtio-rng"             "rng:  virtio-rng"
vrefute "there is an entropy source"               "NO ENTROPY SOURCE"
vcheck "time of day comes from the PL031"          "time of day set"
vcheck "boot completes"                            "boot OK"
for i in 1 2 3; do
    vcheck "cpu$i comes up through PSCI" "cpu$i: up"
done
vrefute "no core fails to answer"                  "did not answer"
# The check that found this port's first real bug: with a GIC, the
# timer's end-of-interrupt has to be written before hzclock can sched()
# away from the handler (os/arm64/gic.c), or one core stops ticking.
if grep -aq 'smp:  preempt.* OK[[:space:]]*$' <<<"$OUT"; then   # the line ends in the serial line's CR
    pass "virt: a wired kproc preempts a hog on every secondary core"
else
    fail "virt: preemption -- $(grep -a 'smp:  preempt' <<<"$OUT" | head -1)"
fi
# PCI. Nothing on this machine needs it; it is here because a Raspberry
# Pi 4's USB sockets are behind a PCIe bridge no emulator has, and this
# is where the code above that bridge can be run (os/virt/pciecam.c).
vcheck "PCI configuration space is found, wherever QEMU put it" "pci: ECAM at 0x"
if grep -aEq '0c 03 30 1b36 000d .* 0:1[0-9a-f]{7} 16384' <<<"$OUT"; then
    pass "virt: the bus scan finds the xHCI controller and gives its registers an address in the window"
else
    fail "virt: PCI scan -- $(grep -a '1b36 000d' <<<"$OUT" | head -1)"
fi
vrefute "nothing panics"                           "panic:"
vcheck "init reaches the shell"                    "init: starting the shell"
vcheck "the interrupt controller is the GICv2 QEMU gives by default" "gic:  GICv2"

# Raw Ethernet from a UDP socket netdev gives the native stack packets the
# host kernel cannot normalise first. Keep the valid fragmented control beside
# the adversarial cases: claimed IPv4/transport lengths beyond received bytes,
# and hundreds of one-byte descending TCP segments (head insertion).
if NETSEC="$(python3 "$ROOT/tests/host/qemu_net_security.py" "$QEMU" "$BUILD/$PLAT-kernel.img" 2>&1)"; then
    if grep -q '^NO-LEASE-PASS$' <<<"$NETSEC"; then
        pass "virt: asking for a lease, the machine answers for no address but its own (#1237)"
    else
        fail "virt: with no lease it answered for another's address -- $NETSEC"
    fi
    if grep -q '^ARP-PADDING-PASS$' <<<"$NETSEC"; then
        pass "virt: ARP replies do not disclose kernel bytes in Ethernet padding"
    else
        fail "virt: ARP reply padding was not cleared -- $NETSEC"
    fi
    if grep -q '^FRAGMENT-VALID-PASS$' <<<"$NETSEC"; then
        pass "virt: valid fragmented ICMP is still reassembled"
    else
        fail "virt: raw network control did not pass -- $NETSEC"
    fi
    if grep -q '^FRAGMENT-DF-PASS$' <<<"$NETSEC"; then
        pass "virt: DF-only IPv4 packets do not disturb fragment queues"
    else
        fail "virt: DF flag was mistaken for fragmentation -- $NETSEC"
    fi
    if grep -q '^FRAGMENT-LIE-PASS$' <<<"$NETSEC"; then
        pass "virt: IPv4 reassembly rejects a total length beyond received bytes"
    else
        fail "virt: lying IPv4 fragment was not rejected -- $NETSEC"
    fi
    if grep -q '^IPV4-IHL-PASS$' <<<"$NETSEC" && grep -q '^IPV4-TRIM-PASS$' <<<"$NETSEC"; then
        pass "virt: IPv4 validates IHL before checksum and trims link padding"
    else
        fail "virt: IPv4 ingress length checks did not pass -- $NETSEC"
    fi
    if grep -q '^TRANSPORT-BOUNDS-PASS$' <<<"$NETSEC" && grep -q '^TRANSPORT-HEADER-PASS$' <<<"$NETSEC"; then
        pass "virt: incomplete and malformed UDP/TCP headers are rejected without panic"
    else
        fail "virt: transport header length checks did not pass -- $NETSEC"
    fi
    if grep -q '^DEVIP-NEGATIVE-PASS$' <<<"$NETSEC"; then
        pass "virt: a negative IP device attach is rejected without corruption"
    else
        fail "virt: negative IP device attach check did not pass -- $NETSEC"
    fi
    if grep -q '^TCP-LIMBO-REAP-PASS$' <<<"$NETSEC"; then
        pass "virt: a half-open TCP flood is fully reaped"
    else
        fail "virt: TCP half-open entries did not age out -- $NETSEC"
    fi
    if grep -q '^TCP-WINDOW-SCALE-PASS$' <<<"$NETSEC"; then
        pass "virt: TCP applies the peer's window scale to its send window"
    else
        fail "virt: TCP window-scale directions are reversed -- $NETSEC"
    fi
    if grep -q '^TCP-FIRST-LOST-PASS$' <<<"$NETSEC"; then
        pass "virt: a TCP call whose first segment was lost is not reset (#1238)"
    else
        fail "virt: a TCP call whose first segment was lost -- $NETSEC"
    fi
    if grep -q '^TCP-CLOSED-WINDOW-PASS$' <<<"$NETSEC"; then
        pass "virt: TCP sends nothing into a closed window, whatever the caller's first number"
    else
        fail "virt: TCP and a closed window -- $NETSEC"
    fi
    if grep -q '^TCP-RESEQ-LIMIT-PASS$' <<<"$NETSEC"; then
        pass "virt: descending one-byte TCP segments hit the packet-count limit"
    else
        fail "virt: TCP resequencing packet limit was not observed -- $NETSEC"
    fi
else
    fail "virt: raw network security regressions failed -- $NETSEC"
fi

#
# The same boot on a GICv3: the interrupt controller of the Orin, the
# Pi 5 and most boards since 2016, and what virt has above eight cores.
# os/arm64/gic.c tells the two apart at boot; on a v3 the CPU interface
# is system registers and each core has a redistributor to wake, so
# what is asserted is everything that goes through an interrupt: the
# probe, every core's clock, preemption on every core, a device on a
# wire (the xHCI's), and a shell.
#
QEMUARGS="${VIRTARGS/-M virt/-M virt,gic-version=3}"
OUT="$(boot_kernel "$BUILD/$PLAT-kernel.img" 60)"
printf '%s\n' "$OUT" > "$BUILD/$PLAT-gicv3.txt"
QEMUARGS="$VIRTARGS"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
vcheck "gicv3: the controller is recognised as a v3"    "gic:  GICv3: distributor, a redistributor per core, the CPU interface in system registers"
vrefute "gicv3: every core finds its redistributor"     "NO REDISTRIBUTOR"
vcheck "gicv3: a device interrupt is delivered, twice"  "intr: device interrupt delivered"
for i in 1 2 3; do
    vcheck "gicv3: cpu$i comes up and its clock ticks"  "cpu$i: up"
done
if grep -aq 'smp:  preempt.* OK[[:space:]]*$' <<<"$OUT"; then
    pass "virt: gicv3: a wired kproc preempts a hog on every secondary core"
else
    fail "virt: gicv3: preemption -- $(grep -a 'smp:  preempt' <<<"$OUT" | head -1)"
fi
vcheck "gicv3: the xHCI controller's wire is routed and enabled" "usbxhci interrupts by wire"
vcheck "gicv3: boot completes"                           "boot OK"
vrefute "gicv3: nothing panics"                          "panic:"
vcheck "gicv3: init reaches the shell"                   "init: starting the shell"

#
# The whole machine: a disk, a network card, a screen, a keyboard and a
# tablet. One boot, driven three ways at once -- the serial console for
# what the kernel and the shell say, QMP for what is on the screen and
# for pressing keys, and the emulated network for DHCP.
#
# The disk is the image the board's checks boot from its SD controller
# model, byte for byte (make_sd_image); what differs is only what is
# under #S.
#
VSD="$BUILD/$PLAT-sd.img"
make_sd_image "$VSD"
VQMP="$BUILD/$PLAT-qmp.sock"
rm -f "$VQMP"
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$VSD" "$VQMP" "$BUILD/$PLAT-screen.ppm" <<'PYEOF' > "$BUILD/$PLAT-full.txt" 2>&1
import json, os, socket, subprocess, sys, threading, time
qemu, img, extra, sd, qmp, ppm = sys.argv[1:7]
args = [qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio",
    "-drive", "file=%s,if=none,format=raw,id=sd" % sd, "-device", "virtio-blk-device,drive=sd",
    "-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0",
    # a USB adapter beside it, on a network of its own: ether0 is the
    # kernel's virtio driver, so this is the Pi 4's case (GENET has
    # ether0) and must land on a spare instance
    "-netdev", "user,id=n1,net=10.0.3.0/24", "-device", "usb-net,netdev=n1",
    "-device", "ramfb", "-device", "virtio-keyboard-device", "-device", "virtio-tablet-device",
    "-qmp", "unix:%s,server,nowait" % qmp]
p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()

def waitfor(what, secs):
    end = time.time() + secs
    while time.time() < end:
        if what in buf:
            return True
        time.sleep(0.2)
    return False

def typed(line, settle=1.5):
    p.stdin.write(line.encode() + b"\r"); p.stdin.flush(); time.sleep(settle)

# Linux key names as QMP spells them, for the few characters typed below
QCODE = {" ": "spc", "-": "minus", "\n": "ret"}
def qkey(f, ch):
    shift = ch.isupper()
    q = QCODE.get(ch, ch.lower())
    keys = (["shift"] if shift else []) + [q]
    for down in (True, False):
        ev = [{"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": k}}}
              for k in (keys if down else reversed(keys))]
        f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": ev}}) + "\n")
        f.flush(); f.readline()
        time.sleep(0.03)

try:
    waitfor(b"init: starting the shell", 90)
    # DHCP runs in its own thread after the shell starts; give it its time
    waitfor(b"etherusb: default route", 30)
    # the USB adapter's turn at port 68 comes after virtio's
    waitfor(b"is reached here", 120)
    waitfor(b"ICMP echo reply from 10.0.3.2", 20)
    time.sleep(1.5)
    typed("cat /net/ether2/addr; echo")
    typed("cat /net/iproute")
    typed("cat /n/dos/HELLO.TXT")
    typed("echo written-through-virtio > /n/dos/virt.txt; cat /n/dos/virt.txt", 2.5)
    typed("cat /net/ether0/addr; echo")
    typed("cat /net/ether0/ifstats")
    # a connection to the machine's own address, over each IP (#736).  The
    # address is added though virtio-net refuses its multicast groups.
    typed("listen -A 'tcp!*!17031' {echo self-answered} &")
    typed("dial -A tcp!10.0.2.15!17031 {cat > /dev/cons}; echo SELF4-END", 4)
    typed("echo add 2001:db8::5 /64 > /net/ipifc/1/ctl")
    typed("dial -A tcp!2001:db8::5!17031 {cat > /dev/cons}; echo SELF6-END", 4)
    # ::1, and an address of a private network (fd00::/8), called from there
    typed("dial -A tcp!::1!17031 {cat > /dev/cons}; echo SELF6LOOP-END", 4)
    typed("echo add fd00:1::5 /64 > /net/ipifc/1/ctl")
    typed("dial -A tcp!fd00:1::5!17031 {cat > /dev/cons}; echo SELF6ULA-END", 4)
    typed("cat /net/arp")
    typed("iplocktest", 6)
    typed("niltest", 2)
    # libsec against OpenSSL's and NIST's answers on a cortex-a53, which
    # has the AES, PMULL and SHA-256 instructions the kernel then takes
    typed("/dis/tests/libsec_kat_test.dis -v", 6)
    # the mount below is ML-KEM-1024 both ways, on kernel stacks: there
    # CNSA 2.0's handshake is the only one, with nothing to turn on
    typed("listen 'tcp!*!17030' export / &")
    typed("sleep 1; mount tcp!127.0.0.1!17030 /n/remote; echo AUTHMOUNT-$status; ls /n/remote/dis/sh.dis", 6)
    typed("cat /dev/sdctl")
    typed("echo VIRT-DATE `{date}")

    s = socket.socket(socket.AF_UNIX); s.connect(qmp)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()

    # the keyboard: type a command on the VIRTIO keyboard and see the
    # shell run it. The echo comes back on the serial line because the
    # two keyboards feed one queue and the console answers on both.
    for ch in "echo Virtio-Keys\n":
        qkey(f, ch)
    time.sleep(2)

    # the tablet: put the pointer somewhere and read it back
    ev = [{"type": "abs", "data": {"axis": "x", "value": 16384}},
          {"type": "abs", "data": {"axis": "y", "value": 8192}}]
    f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": ev}}) + "\n")
    f.flush(); f.readline()
    time.sleep(1)
    typed("read -o 0 49 < /dev/pointer; echo")

    # the screen
    if os.path.exists(ppm):
        os.unlink(ppm)
    f.write(json.dumps({"execute": "screendump", "arguments": {"filename": ppm}}) + "\n"); f.flush()
    f.readline(); time.sleep(1)
    if os.path.exists(ppm):
        d = open(ppm, "rb").read()
        parts = d.split(b"\n", 3)
        w, h = map(int, parts[1].split()); px = parts[3]
        BG = (0x10, 0x10, 0x18); FG = (0xC8, 0xC8, 0xC8)
        nbg = nfg = 0
        for y in range(h):
            for x in range(0, w, 2):
                o = (y*w + x)*3
                c = tuple(px[o:o+3])
                if c == BG: nbg += 1
                elif c == FG: nfg += 1
        print("\nSCREEN %dx%d bg %d fg %d" % (w, h, nbg, nfg))
    else:
        print("\nSCREEN none")
    typed("echo session-drained", 1)
    waitfor(b"session-drained\r\nsession-drained", 10) or waitfor(b"session-drained", 2)
    s.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
PYEOF
OUT="$(cat "$BUILD/$PLAT-full.txt")"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"

vcheck "a virtio disk is found"                    "blk:  virtio disk, 131072 blocks"
vcheck "the card's FAT partition is read through #S and dossrv" "hello from the SD card"
vcheck "a file written through virtio-blk reads back" "written-through-virtio"
vcheck "the network card is ether0"                "is #l (ether0)"
vcheck "init finds the kernel link driver"         "init: ether0 is a kernel link driver"
# an authenticated 9P mount, both ends on this kernel (#725; the bcm2837
# check tells the story)
vcheck "os/ip + keyring: an authenticated 9P mount works on the kernel (#725)" "/n/remote/dis/sh.dis"
# os/init/iplocktest.b, typed at the shell: the interface lock is balanced
# after an ICMPv6 unreachable reply (#721; see the bcm2837 check for the story)
vcheck "os/ip: the interface lock is balanced after an unanswerable IPv6 datagram (#721)" "iplocktest: PASS: "
vcheck "os/ip: an address is changed while routes are looked up, and both go on" "iplocktest: PASS-ROUTES"
n=$(grep -ac '^self-answered' <<<"$OUT")
if [[ "$n" -eq 4 ]]; then
    pass "virt: os/ip: a connection to the machine's own address is made: IPv4, IPv6, ::1, fd00::/8 (#736)"
else
    fail "virt: os/ip: a connection to the machine's own address -- $n of 4 answered"
fi
# a line of /net/arp is of one length: short, its end was the kernel's stack
if grep -aqE '^ether +OK +10\.0\.2\.2 {33}[0-9a-f]{12} {20}.?$' <<<"$OUT"; then
    pass "virt: os/ip: /net/arp's lines are whole, with nothing of the kernel's stack"
else
    fail "virt: os/ip: /net/arp -- $(grep -a '^ether  *OK' <<<"$OUT" | head -2 | cat -v)"
fi
# os/init/niltest.b: a nil dereference in JIT code is the program's
# exception (the bcm2837 check tells the story)
vcheck "a nil dereference in JIT code is the program's exception, not a panic" "niltest: STILL RUNNING"
vcheck "page zero is not mapped: a nil ref's later field faults too (#735)" "niltest: OFFSET CAUGHT dereference of nil"
vcheck "DHCP answers over virtio-net"              "etherusb: 10.0.2.15 mask"
vcheck "a default route is installed"              "etherusb: default route via 10.0.2.2"
# The USB adapter beside virtio-net: ether0 is the kernel driver's and
# refuses the bind, so the adapter takes the first spare, gets its own
# network's address, and leaves the default route where it was.
vcheck "usb: a USB adapter on a machine whose ether0 is a kernel driver goes to a spare" "etherusb: serving /net/ether2 (kernel data path)"
vcheck "usb: the spare is framed for ECM"           "ether2: kernel data path bound (ecm,"
vcheck "usb: DHCP answers on the adapter's own network" "etherusb: 10.0.3.15 mask"
vcheck "usb: the default route stays with ether0"   "the default route stays where it is; 10.0.3.2 is reached here"
vcheck "usb: the adapter's gateway answers a ping over it" "ICMP echo reply from 10.0.3.2"
vrefute "usb: the adapter takes no default route"   "default route via 10.0.3.2"
# Hot plugging over a kernel link driver: etherusb -k's link watcher
# reads the link from the netif (/net/ether0/stats), which virtio-net now
# keeps from the device's own status (VIRTIO_NET_F_STATUS); it was set
# up once and never changed. QEMU's virtio-net reports set_link without a
# patch. The same watcher covers GENET (Pi 4) and GEM (PolarFire), whose
# drivers already kept nif.link from their PHYs.
cp "$VSD" "$BUILD/$PLAT-hotplug-sd.img"
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$BUILD/$PLAT-hotplug-sd.img" <<'PYEOF' > "$BUILD/$PLAT-hotplug.txt"
import subprocess, socket, time, json, os, sys, threading
qemu, img, extra, sd = sys.argv[1:5]
QMP = os.path.join(os.environ["QMPDIR"], "16")   # this run's own socket
def qmpconn(timeout=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(QMP); return s
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img, "-display", "none", "-serial", "stdio",
                      "-drive", "file=%s,if=none,format=raw,id=sd" % sd, "-device", "virtio-blk-device,drive=sd",
                      "-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0",
                      "-qmp", "unix:%s,server=on,wait=off" % QMP],
                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def rd():
    while True:
        d = p.stdout.read(1)
        if not d: return
        buf.extend(d)
threading.Thread(target=rd, daemon=True).start()
def waitfor(t, deadline):
    end = time.time() + deadline
    while time.time() < end:
        if t.encode() in buf: return True
        time.sleep(0.3)
    return False
def setlink(up):
    s = qmpconn(5); f = s.makefile("rw")
    f.readline(); f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
    f.write(json.dumps({"execute": "set_link", "arguments": {"name": "n0", "up": up}}) + "\n"); f.flush(); f.readline()
    s.close()
try:
    if waitfor("etherusb: default route via", 180):
        print("VHP-ADDRESS-AT-BOOT")
        setlink(False)
        if waitfor("etherusb: link down; 10.0.2.15 removed", 30):
            print("VHP-REMOVED-ON-DOWN")
        mark = len(buf)
        setlink(True)
        end = time.time() + 90
        while time.time() < end:
            tail = bytes(buf[mark:])
            if b"etherusb: link up" in tail and b"etherusb: default route via" in tail:
                print("VHP-RESTORED-ON-UP"); break
            time.sleep(0.3)
finally:
    p.kill()
sys.stdout.write(buf.decode(errors="replace").replace("\r", ""))
PYEOF
VHPOUT="$(cat "$BUILD/$PLAT-hotplug.txt")"
if ! grep -q '^VHP-ADDRESS-AT-BOOT$' <<<"$VHPOUT"; then
    fail "virt: hot plug: ether0 got no address at boot, so the link could not be pulled"
else
    if grep -q '^VHP-REMOVED-ON-DOWN$' <<<"$VHPOUT"; then
        pass "virt: hot plug: a kernel driver's link that goes down gives up its address"
    else
        fail "virt: hot plug: the address stayed on a dead link -- $(grep -a -E 'etherusb: link|virtio-net link' <<<"$VHPOUT" | head -2 | tr '\n' ' ')"
    fi
    if grep -q '^VHP-RESTORED-ON-UP$' <<<"$VHPOUT"; then
        pass "virt: hot plug: a kernel driver's link that comes back gets its address and default route again"
    else
        fail "virt: hot plug: the link came back and was not configured -- $(grep -a -E 'etherusb: link|virtio-net link' <<<"$VHPOUT" | tail -2 | tr '\n' ' ')"
    fi
fi
vcheck "the framebuffer is configured through fw_cfg" "fb:   ramfb 1280x720x32"
vcheck "the keyboard and the tablet are found"     "(absolute pointer)"
vcheck "keys typed on the virtio keyboard reach the shell" "Virtio-Keys"
# The reading can share a line with a prompt: when the shell is behind --
# the authenticated mount above can take seconds on a busy runner -- the
# typed commands queue, and the next "; " lands before read's output.
if grep -aqE '^(; )*m +640 +180 ' <<<"$OUT"; then
    pass "virt: the tablet's position is scaled to the screen (640,180)"
else
    fail "virt: tablet position -- $(grep -aE '^(; )*m ' <<<"$OUT" | head -1)"
fi
scr="$(grep -a '^SCREEN' <<<"$OUT" | tail -1)"
read -r _ sdim _ sbg _ sfg <<<"$scr"
if [[ "$sdim" == "1280x720" && "${sfg:-0}" -ge 500 && "${sbg:-0}" -ge 100000 ]]; then
    pass "virt: the console is legible on the ramfb screen ($scr)"
else
    fail "virt: screen -- '$scr'"
fi
vrefute "nothing panics with every device attached" "panic:"
if grep -aq -- '--- PASS: Libsec/AESGCM' <<<"$OUT" && grep -aq -- '--- PASS: Libsec/AESCBC' <<<"$OUT" \
        && grep -aq -- '--- PASS: Libsec/SHA256' <<<"$OUT" && ! grep -aq -- '--- FAIL: Libsec/' <<<"$OUT"; then
    pass "virt: libsec_kat_test: AES-GCM, AES-CBC and SHA-256 by the ARMv8 instructions give OpenSSL's and NIST's answers"
else
    fail "virt: libsec_kat_test did not pass: $(grep -aE 'Libsec/|passed' <<<"$OUT" | head -6 | tr '\n' ' ')"
fi

# the shell's prompt can land on the line before the output: "; VIRT-DATE ..."
if grep -aqE '^(; )*VIRT-DATE.* 20[2-9][0-9]' <<<"$OUT"; then
    pass "virt: date(1) has the PL031's year, with no time server"
else
    fail "virt: date -- $(grep -aE '^(; )*VIRT-DATE' <<<"$OUT" | head -1)"
fi

#
# The generator's own bytes, for SP 800-90B's assessment
# (docs/ENTROPY-ASSESSMENT.md): on a boot whose command line says
# rngassess, eve reads #c/hwrandom and this boot's first 4096 bytes in
# #c/hwrandomboot (the same on every read), rngdump writes exactly what
# it is asked for, and keys are still made; on a boot without the word
# (the one above) both refuse to open, saying why.
#
RNGOUT="$(QEMUARGS="$VIRTARGS -append rngassess" shell_session "$BUILD/$PLAT-kernel.img" \
        'rngdump -n 300000 /tmp/raw.bin' \
        'rngdump -b /tmp/b1.bin' \
        'rngdump -b /tmp/b2.bin' \
        'ls -l /tmp/raw.bin /tmp/b1.bin' \
        'read 32 < /dev/random > /tmp/r32' \
        'ls -l /tmp/r32')"
printf '%s\n' "$RNGOUT" > "$BUILD/$PLAT-rngassess.txt"
NORNG="$(shell_session "$BUILD/$PLAT-kernel.img" 'rngdump -n 10 /tmp/x' 'rngdump -b /tmp/y')"
if grep -aq 'src=/dev/hwrandom bytes=300000 .* throttled0=none cputemp0=none throttled1=none cputemp1=none' <<<"$RNGOUT" && grep -aq ' 300000 .*/tmp/raw.bin' <<<"$RNGOUT"; then
    pass "virt: rngassess: rngdump writes exactly the bytes of #c/hwrandom asked for, and says this board has no #P"
else
    fail "virt: rngassess: #c/hwrandom -- $(grep -a 'rngdump\|hwrandom' <<<"$RNGOUT" | head -3)"
fi
B1="$(grep -ao 'src=/dev/hwrandomboot bytes=4096 [^ ]* [^ ]* sha256=[0-9a-f]*' <<<"$RNGOUT" | sed 's/.*sha256=//' | sort -u)"
if [[ -n "$B1" && "$(wc -l <<<"$B1")" -eq 1 ]] && [[ "$(grep -ac 'src=/dev/hwrandomboot bytes=4096 ' <<<"$RNGOUT")" -eq 2 ]]; then
    pass "virt: rngassess: #c/hwrandomboot is this boot's first 4096 bytes, the same on each read"
else
    fail "virt: rngassess: #c/hwrandomboot -- $(grep -a 'hwrandomboot' <<<"$RNGOUT" | head -3)"
fi
if grep -aqE ' 32 .*/tmp/r32' <<<"$RNGOUT"; then
    pass "virt: rngassess: /dev/random still gives keys on an assessment boot"
else
    fail "virt: rngassess: /dev/random gave nothing on an assessment boot"
fi
if [[ "$(grep -ac 'does not say rngassess' <<<"$NORNG")" -ge 2 ]] && ! grep -aq 'src=/dev/hwrandom' <<<"$NORNG"; then
    pass "virt: without rngassess neither file opens, and says why"
else
    fail "virt: without rngassess -- $(grep -a 'rngdump' <<<"$NORNG" | head -3)"
fi

# The restart collection, unattended, as a board runs it: the command
# line's rngrestart=2 and a card, nothing typed. Each boot appends its
# first bytes and a line of the board's health, the first resets, the
# second says it is done and boots on; a third (reset by hand) finds two
# and adds nothing. (A file written at the shell and
# followed at once by a reset was not on the card after it, which is why
# the command line starts it.)
cp "$VSD" "$BUILD/$PLAT-rng-sd.img"
RSTOUT="$(python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$BUILD/$PLAT-rng-sd.img" <<'PYEOF'
import os, select, subprocess, sys, time
qemu, img, extra, sd = sys.argv[1:5]
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img, "-display", "none", "-serial", "stdio",
    "-drive", "file=%s,if=none,format=raw,id=sd" % sd, "-device", "virtio-blk-device,drive=sd",
    "-append", "rngassess rngrestart=2"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
out = b""
def until(pat, n, secs):
    global out
    end = time.time() + secs
    while time.time() < end and out.count(pat) < n:
        r, _, _ = select.select([p.stdout], [], [], 0.2)
        if r:
            d = os.read(p.stdout.fileno(), 65536)
            if not d:
                break
            out += d
until(b"init: starting the shell", 1, 300)     # the second boot, done, boots on
time.sleep(2)
p.stdin.write(b"echo reboot > /dev/sysctl\r")
p.stdin.flush()
until(b"init: starting the shell", 2, 200)     # a third, which must add nothing
time.sleep(2)
p.stdin.write(b"cat /n/dos/rngboot.log; ls -l /n/dos/rngboot.bin; echo rNgDoNe\r")
p.stdin.flush()
until(b"rNgDoNe", 2, 30)
p.kill()
sys.stdout.write(out.decode(errors="replace"))
PYEOF
)"
printf '%s\n' "$RSTOUT" > "$BUILD/$PLAT-rngrestart.txt"
if grep -aq 'rngrestart: boot 1 of 2 kept; resetting' <<<"$RSTOUT" \
   && grep -aq 'rngrestart: 2 boots collected' <<<"$RSTOUT" \
   && grep -aq 'rngboot.bin already holds 2 boots' <<<"$RSTOUT" \
   && grep -aqE ' 8192 .*/n/dos/rngboot.bin' <<<"$RSTOUT"; then
    pass "virt: rngassess: rngrestart=2 collects two boots unattended, and a third adds nothing"
else
    fail "virt: rngassess: restart collection -- $(grep -a 'rngrestart' <<<"$RSTOUT" | head -4)"
fi
if [[ "$(grep -ac '^boot [12] throttled=none cputemp=none' <<<"$(tr -d '\r' <<<"$RSTOUT")")" -eq 2 ]]; then
    pass "virt: rngassess: each boot's line in rngboot.log, and this board has no #P"
else
    fail "virt: rngassess: rngboot.log -- $(grep -a '^boot ' <<<"$RSTOUT" | head -3)"
fi

#
# USB, through xHCI on the PCI bus. Nothing on this machine needs USB.
# It is here because a Raspberry Pi 4's four USB-A sockets are an xHCI
# controller behind a PCIe bridge, QEMU's raspi4b has neither, and this
# machine has both for the asking -- so os/port/usbxhci.c, the topology
# devusb computes for it and the walker in osinit that finds more than
# one root port are RUN here, and only the Pi's bridge is left untried.
#
# One boot: a hub, a keyboard BEHIND the hub (a full-speed device
# routed through a hub is the case a slot context's route string and
# hub fields exist for), a mouse, and a network adapter for bulk
# transfers. And with pcibounce, which makes the bridge refuse every
# buffer a driver offers it -- the condition a Pi 4's drivers live
# under, where PCI devices reach the first gigabyte only -- so that the
# bounce path is run by this harness and not first on a board.
#
# virt_usb_boot <machine args> <log> [words]: the boot described above;
# the words join pcibounce on the kernel's command line
virt_usb_boot() {
cp "$VSD" "$BUILD/$PLAT-usbdisk.img"
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$1" "$BUILD/$PLAT-xqmp.sock" "$BUILD/$PLAT-usbdisk.img" "pcibounce ${3:-}" <<'PYEOF' > "$2" 2>&1
import json, os, socket, subprocess, sys, threading, time
qemu, img, extra, qmp, udisk, append = sys.argv[1:7]
if os.path.exists(qmp):
    os.unlink(qmp)
args = [qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio", "-append", append.strip(),
    "-device", "usb-hub,port=1", "-device", "usb-kbd,port=1.2", "-device", "usb-mouse,port=2",
    "-netdev", "user,id=u0", "-device", "usb-net,netdev=u0,port=3",
    "-drive", "if=none,id=ud,file=%s,format=raw" % udisk, "-device", "usb-storage,drive=ud,port=4",
    "-audiodev", "none,id=a0", "-device", "usb-audio,audiodev=a0,port=1.3",
    "-qmp", "unix:%s,server,nowait" % qmp]
p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
def waitfor(what, secs):
    end = time.time() + secs
    while time.time() < end:
        if what in buf:
            return True
        time.sleep(0.2)
    return False
def typed(line, settle=1.5):
    p.stdin.write(line.encode() + b"\r"); p.stdin.flush(); time.sleep(settle)
QCODE = {" ": "spc", "-": "minus", "\n": "ret"}
def qkey(f, ch):
    shift = ch.isupper()
    q = QCODE.get(ch, ch.lower())
    keys = (["shift"] if shift else []) + [q]
    for down in (True, False):
        ev = [{"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": k}}}
              for k in (keys if down else reversed(keys))]
        f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": ev}}) + "\n")
        f.flush(); f.readline()
        time.sleep(0.05)
try:
    waitfor(b"init: starting the shell", 90)
    waitfor(b"kbdusb: ep", 30)
    waitfor(b"etherusb: default route", 40)
    time.sleep(2)
    s = socket.socket(socket.AF_UNIX); s.connect(qmp)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
    for ch in "echo Xhci-Keys\n":
        qkey(f, ch)
    time.sleep(2)
    # the disk: mounted by hand, as the console shell must (diskusb.b says why)
    waitfor(b"served as /chan/usbdisk0", 20)
    typed("dossrv -f /chan/usbdisk0 -m /n/usb0", 3)
    typed("cat /n/usb0/HELLO.TXT")
    typed("echo written-over-usb > /n/usb0/usb.txt; cat /n/usb0/usb.txt", 3)
    # isochronous: two seconds of silence at the audio device, timed.
    # Up to three times, stopping at the first that is paced. A starved
    # runner only ever makes the rate LOW -- the writer comes back late,
    # the stream's lead runs out and it restarts -- and measured on a
    # busy host that has read 49 bytes/ms (CI, 2026-10-03) and 94-172
    # (two QEMUs' worth of load on a Mac). The faults this exists for
    # do not come and go: a driver that takes the data and returns is
    # fast every time, one that dribbles is slow every time.
    for attempt in range(3):
        n = buf.count(b"bytes/ms")
        typed("isotest 2", 0)
        end = time.time() + 20
        while time.time() < end and buf.count(b"bytes/ms") <= n:
            time.sleep(0.2)
        time.sleep(0.5)
        i = buf.rfind(b"bytes/ms")
        if buf.count(b"bytes/ms") <= n or b": PACED," in buf[i:buf.find(b"\n", i)]:
            break
    typed("cat /usb/usb/ctl")
    typed("echo dump > /usb/usb/ctl", 2.5)
    s.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
PYEOF
}
virt_usb_boot "$VIRTARGS" "$BUILD/$PLAT-xhci.txt"
OUT="$(cat "$BUILD/$PLAT-xhci.txt")"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"

vcheck "xhci: the controller is found on the PCI bus"  "usbxhci: PCI.0."
vcheck "xhci: every buffer is being refused, as on a Pi 4" "pci: pcibounce:"
vcheck "xhci: a hub on a root port other than the first is enumerated" "is a hub with 8 port(s)"
vrefute "xhci: the controller accepts being told it is a hub" "would not be told it is a hub"
vcheck "xhci: a keyboard BEHIND the hub is claimed"    "kbdusb: ep"
vcheck "xhci: a mouse is claimed"                      "mouseusb: ep"
vcheck "xhci: keys typed on the USB keyboard reach the shell (interrupt IN, through the hub)" "Xhci-Keys"
vcheck "xhci: USB Ethernet comes up as ether0 (bulk endpoints)" "etherusb: serving /net/ether0 (kernel data path)"
vcheck "xhci: usb-net's ECM configuration is chosen over its RNDIS one" "ether0: kernel data path bound (ecm,"
# a USB disk (os/init/diskusb.b): mass storage, bulk-only, SCSI. Served as
# a block file and mounted by dossrv -- for init's namespace by the
# driver, for the console shell's by the shell, which is what is typed.
vcheck "xhci: a USB disk is found and its size read (INQUIRY, READ CAPACITY)" "QEMU QEMU HARDDISK: 131072 blocks of 512 bytes (64 MB), served as /chan/usbdisk0"
vcheck "xhci: the disk's FAT is mounted for init"        "diskusb: /chan/usbdisk0 mounted on /n/usb0"
vcheck "xhci: the shell mounts it too and reads a file from it (READ(10))" "hello from the SD card"
vcheck "xhci: a file written to the USB disk reads back (WRITE(10))" "written-over-usb"
if grep -aq "written-over-usb" "$BUILD/$PLAT-usbdisk.img"; then
    pass "virt: xhci: the write reached the disk image itself"
else
    fail "virt: xhci: the written file is not on the disk image"
fi
# isochronous OUT (os/init/isotest.b): the driver must pace the stream by
# the controller's frame counter -- 192 bytes a millisecond of wall time
# at 48 kHz stereo -- and not take the data and return, or dribble it.
vcheck "xhci: an isochronous OUT endpoint is found on the audio device" "isotest: ep"
isotries="$(grep -ac 'isotest: .*bytes/ms' <<<"$OUT")"
if grep -aq "isotest: .*bytes/ms .*: PACED, 0 errors" <<<"$OUT"; then
    pass "virt: xhci: isochronous writes are paced by the frame counter ($(grep -ao 'wrote [0-9]* bytes in [0-9]* ms = [0-9]* bytes/ms' <<<"$OUT" | tail -1); attempt $isotries of 3)"
else
    fail "virt: xhci: isochronous pacing, $isotries attempt(s) -- $(grep -a 'isotest:.*bytes/ms' <<<"$OUT" | grep -ao '[0-9]* bytes/ms' | tr '\n' ' ')$(grep -a 'isotest:' <<<"$OUT" | tail -1)"
fi
vcheck "xhci: ether0 has QEMU's address"               "etherusb: 10.0.2.15 mask"
vcheck "xhci: the gateway answers a ping over it"      "ICMP echo reply from 10.0.2.2"
xb="$(grep -a 'usbxhci: [0-9]* transfers bounced' <<<"$OUT" | tail -1 | sed -E 's/.*usbxhci: ([0-9]+) transfers.*/\1/')"
if [[ "${xb:-0}" -ge 20 ]]; then
    pass "virt: xhci: all of that ran through the bounce ($xb transfers)"
else
    fail "virt: xhci: only '${xb:-none}' transfers bounced -- pcibounce is not refusing buffers, so the path a Pi 4 needs did not run"
fi
vrefute "xhci: nothing panics"                         "panic:"
vrefute "xhci: no exception goes unhandled"            "unhandled exception"
vcheck "xhci: qemu-xhci has no MSI, and is given a wire" "usbxhci interrupts by wire"

#
# The same again with the interrupts arriving as MESSAGES. A Raspberry
# Pi 4's PCIe bridge delivers nothing else, so os/port/pci.c's MSI code
# and a driver living on it are run here or nowhere. QEMU's qemu-xhci
# has only MSI-X; its nec-usb-xhci has MSI, as the Pi's VL805 does. The
# message goes to the GIC's MSI frame (GICv2m), which pulses a shared
# interrupt -- one that must have been made edge-triggered first.
#
if "$QEMU" -device help 2>/dev/null | grep -q '"nec-usb-xhci"'; then
    # and the RNDIS family, asked for by name: usb-net offers ECM too,
    # which every other boot here takes
    virt_usb_boot "${VIRTARGS/qemu-xhci/nec-usb-xhci}" "$BUILD/$PLAT-xhci-msi.txt" etherusb=rndis
    OUT="$(cat "$BUILD/$PLAT-xhci-msi.txt")"
    [[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
    vcheck "msi: the GIC's MSI frame is found"             "pci: MSI frame at 0x8020000: interrupts 80-"
    vcheck "msi: the controller is given a message, not a wire" "usbxhci interrupts by MSI"
    vcheck "msi: a keyboard behind a hub is claimed"       "kbdusb: ep"
    vcheck "msi: keys typed on it reach the shell"         "Xhci-Keys"
    vcheck "msi: the gateway answers a ping over USB Ethernet" "ICMP echo reply from 10.0.2.2"
    vcheck "msi: etherusb=rndis picks usb-net's RNDIS configuration" "ether0: kernel data path bound (rndis,"
    vcheck "msi: the RNDIS handshake completes"            "RNDIS 1.0, max transfer 1580"
    vcheck "msi: the MAC is queried out of the device over RNDIS" "rndis, MAC 52:54:00:12:34:"
    vcheck "msi: the USB disk reads and writes"            "written-over-usb"
    vcheck "msi: isochronous writes are paced"             ": PACED, 0 errors"
    vrefute "msi: nothing panics"                          "panic:"
else
    skip "virt: this QEMU has no nec-usb-xhci, the xHCI model with MSI"
fi

#
# A card reader: one USB device with several logical units, which is
# what a reader with an SD, a microSD and a CF slot is. QEMU's usb-bot
# is the bulk-only transport with SCSI units behind it: two disks on
# LUNs 0 and 1, and a CD drive with no disc on LUN 2 -- the empty slot.
# The driver must serve both disks as disks of their own (the second's
# FAT reached and written, landing on its image and not the first's),
# watch the empty slot, serve it when QMP puts a medium in, and say so
# when the medium is taken out.
#
cp "$VSD" "$BUILD/$PLAT-lun0.img"
cp "$VSD" "$BUILD/$PLAT-lun1.img"
dd if=/dev/zero of="$BUILD/$PLAT-lun2.iso" bs=1M count=1 status=none
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$BUILD/$PLAT-lqmp.sock" "$BUILD" "$PLAT" <<'PYEOF' > "$BUILD/$PLAT-lun.txt" 2>&1
import json, os, socket, subprocess, sys, threading, time
qemu, img, extra, qmp, build, plat = sys.argv[1:7]
if os.path.exists(qmp):
    os.unlink(qmp)
img0, img1, iso = ["%s/%s-%s" % (build, plat, f) for f in ("lun0.img", "lun1.img", "lun2.iso")]
args = [qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio",
    "-device", "usb-bot,id=bot,port=1",
    "-drive", "if=none,id=l0,file=%s,format=raw" % img0, "-device", "scsi-hd,bus=bot.0,scsi-id=0,lun=0,drive=l0",
    "-drive", "if=none,id=l1,file=%s,format=raw" % img1, "-device", "scsi-hd,bus=bot.0,scsi-id=0,lun=1,drive=l1",
    "-drive", "if=none,id=l2", "-device", "scsi-cd,id=cd,bus=bot.0,scsi-id=0,lun=2,drive=l2",
    "-qmp", "unix:%s,server,nowait" % qmp]
p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
def waitfor(what, secs):
    end = time.time() + secs
    while time.time() < end:
        if what in buf:
            return True
        time.sleep(0.2)
    return False
def typed(line, settle=1.5):
    p.stdin.write(line.encode() + b"\r"); p.stdin.flush(); time.sleep(settle)
try:
    waitfor(b"init: starting the shell", 90)
    waitfor(b"served as /chan/usbdisk1", 30)
    waitfor(b"mounted on /n/usb1", 10)
    time.sleep(2)
    # the second unit's FAT, from the console shell (diskusb.b says why by hand)
    typed("dossrv -f /chan/usbdisk1 -m /n/usb1", 3)
    typed("cat /n/usb1/HELLO.TXT")
    typed("echo written-to-lun1 > /n/usb1/lun1.txt; cat /n/usb1/lun1.txt", 3)
    s = socket.socket(socket.AF_UNIX); s.connect(qmp)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
    # a medium into the empty slot
    f.write(json.dumps({"execute": "blockdev-change-medium",
        "arguments": {"id": "cd", "filename": iso, "format": "raw"}}) + "\n"); f.flush(); f.readline()
    waitfor(b"served as /chan/usbdisk2", 20)
    time.sleep(3)
    # and out again
    f.write(json.dumps({"execute": "eject", "arguments": {"id": "cd", "force": True}}) + "\n"); f.flush(); f.readline()
    waitfor(b"medium removed", 20)
    time.sleep(1)
    # and back: the same unit, the same name, its size read again
    f.write(json.dumps({"execute": "blockdev-change-medium",
        "arguments": {"id": "cd", "filename": iso, "format": "raw"}}) + "\n"); f.flush(); f.readline()
    end = time.time() + 20
    while time.time() < end and buf.count(b"served as /chan/usbdisk2") < 2:
        time.sleep(0.2)
    time.sleep(1)
    s.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
PYEOF
OUT="$(cat "$BUILD/$PLAT-lun.txt")"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
vcheck "lun: GET MAX LUN finds the reader's three units"       "has 3 logical units"
vcheck "lun: unit 0 is a disk of its own"                     "LUN 0 QEMU QEMU HARDDISK: 131072 blocks of 512 bytes (64 MB), served as /chan/usbdisk0"
vcheck "lun: unit 1 is another, the next number"              "LUN 1 QEMU QEMU HARDDISK: 131072 blocks of 512 bytes (64 MB), served as /chan/usbdisk1"
vcheck "lun: the empty slot is watched, not a failure"        "LUN 2 (QEMU QEMU CD-ROM): not ready, no medium: no medium; watched for one"
vcheck "lun: both FATs are mounted for init"                  "diskusb: /chan/usbdisk1 mounted on /n/usb1"
vcheck "lun: the second unit's FAT reads from the shell"      "hello from the SD card"
vcheck "lun: and writes"                                      "written-to-lun1"
if grep -aq "written-to-lun1" "$BUILD/$PLAT-lun1.img" && ! grep -aq "written-to-lun1" "$BUILD/$PLAT-lun0.img"; then
    pass "virt: lun: the write reached unit 1's image and not unit 0's (the LUN is in every command)"
else
    fail "virt: lun: the write to /n/usb1 is not on unit 1's image alone"
fi
vcheck "lun: a medium put into the empty slot is served"      "LUN 2 QEMU QEMU CD-ROM: 512 blocks of 2048 bytes (1 MB), served as /chan/usbdisk2"
vcheck "lun: taking it out is noticed"                        "LUN 2: medium removed; /chan/usbdisk2 fails until one is back"
if [[ "$(grep -ac 'LUN 2 QEMU QEMU CD-ROM: 512 blocks of 2048 bytes (1 MB), served as /chan/usbdisk2' <<<"$OUT")" -ge 2 ]]; then
    pass "virt: lun: a medium put back is read again, under the same name"
else
    fail "virt: lun: the medium put back was not served again"
fi
vrefute "lun: nothing panics"                                 "panic:"
vrefute "lun: no exception goes unhandled"                    "unhandled exception"
rm -f "$BUILD/$PLAT-lun0.img" "$BUILD/$PLAT-lun1.img" "$BUILD/$PLAT-lun2.iso"

#
# A USB serial adapter, on xHCI: QEMU's usb-serial is an FTDI FT232BM,
# its far end a socket this script holds. Bytes both ways; the line
# settings checked where they land, in QEMU's own decoding of the
# adapter's requests (its trace); the status file; and the port gone
# when the adapter is pulled.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$BUILD/$PLAT-sqmp.sock" "$BUILD/$PLAT-ser.sock" "$BUILD/$PLAT-sertrace.txt" <<'PYEOF' > "$BUILD/$PLAT-serial.txt" 2>&1
import json, os, socket, subprocess, sys, threading, time
qemu, img, extra, qmp, ser, trace = sys.argv[1:7]
for f in (qmp, ser, trace):
    if os.path.exists(f):
        os.unlink(f)
args = [qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio",
    "-chardev", "socket,id=s0,path=%s,server=on,wait=off" % ser,
    "-device", "usb-serial,chardev=s0,id=ftdi,port=1",
    "-trace", "usb_serial_set_*", "-D", trace,
    "-qmp", "unix:%s,server,nowait" % qmp]
p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
far = bytearray()
def reader(f, b):
    while True:
        d = f.read(1) if hasattr(f, "read") else f.recv(4096)
        if not d:
            return
        b.extend(d)
threading.Thread(target=reader, args=(p.stdout, buf), daemon=True).start()
def waitfor(what, secs):
    end = time.time() + secs
    while time.time() < end:
        if what in buf:
            return True
        time.sleep(0.2)
    return False
def typed(line, settle=1.5):
    p.stdin.write(line.encode() + b"\r"); p.stdin.flush(); time.sleep(settle)
try:
    time.sleep(1)
    s = socket.socket(socket.AF_UNIX)
    for i in range(50):
        try:
            s.connect(ser); break
        except OSError:
            time.sleep(0.2)
    threading.Thread(target=reader, args=(s, far), daemon=True).start()
    waitfor(b"init: starting the shell", 90)
    waitfor(b"served as /dev/eiaU0", 30)
    time.sleep(1)
    typed("echo b115200 l7 pe s2 > /dev/eiaU0ctl")
    typed("cat /dev/eiaU0status")
    typed("echo b9600 l8 pn s1 m1 > /dev/eiaU0ctl")
    typed("echo m0 > /dev/eiaU0ctl")
    # 19200's divisor is 0x809C: a wValue with its top bit set, which
    # usbxhci once sign-extended into wIndex and wLength
    typed("echo b19200 > /dev/eiaU0ctl")
    typed("echo written-to-the-adapter > /dev/eiaU0", 2)
    # a reader killed in its read leaves its read queued: the bytes must
    # go to the next reader, not to the dead one
    typed("cat /dev/eiaU0 > /dev/null &", 1)
    typed("echo kill > /prog/$apid/ctl", 1)
    typed("cat /dev/eiaU0 &", 1)
    s.sendall(b"Sent-From-The-Far-End\n")
    time.sleep(2)
    typed("")
    q = socket.socket(socket.AF_UNIX); q.connect(qmp)
    f = q.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
    f.write(json.dumps({"execute": "device_del", "arguments": {"id": "ftdi"}}) + "\n"); f.flush(); f.readline()
    waitfor(b"/dev/eiaU0 is gone", 15)
    time.sleep(1)
    typed("ls /dev/eiaU0 >[2=1]")
    q.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
sys.stdout.write("\n--- the far end received ---\n" + far.decode(errors="replace") + "\n")
PYEOF
OUT="$(cat "$BUILD/$PLAT-serial.txt"; echo '--- trace ---'; cat "$BUILD/$PLAT-sertrace.txt" 2>/dev/null)"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
vcheck "serial: an FTDI adapter is claimed and served"        "(ftdi) served as /dev/eiaU0"
# 115384, not 115200: an FT232's 115200 is 3 MHz / 26, as on the real chip;
# QEMU works the rate out from the divisor the driver sent
vcheck "serial: the baud rate set through eiaU0ctl reaches the adapter (QEMU decodes the divisor)" "baud rate 115384"
vcheck "serial: 7 bits, even parity, 2 stop bits reach it"    "parity E, data bits 7, stop bits 2"
vcheck "serial: the status file says what was set"            "b115200 c0 d1 e0 l7 m0 pe r1 s2"
vcheck "serial: and names the adapter"                         "type(usb-ftdi) 0x0403:0x6001"
vcheck "serial: m1 turns on RTS/CTS flow control"             "flow control 1"
vcheck "serial: a request whose wValue has its top bit set gets through (19200 is divisor 0x809C)" "baud rate 19200"
vcheck "serial: bytes written to /dev/eiaU0 come out of the adapter" "written-to-the-adapter"
vcheck "serial: bytes into the adapter are read from /dev/eiaU0 (status bytes taken off), not lost to a reader that was killed" "Sent-From-The-Far-End"
vcheck "serial: pulling the adapter takes the port away"      "/dev/eiaU0 is gone"
vcheck "serial: and the file with it"                         "'/dev/eiaU0' file does not exist"
# one write of several settings is one change of the line, not one per setting
if [[ "$(grep -c 'baud rate 115384' "$BUILD/$PLAT-sertrace.txt" 2>/dev/null)" -eq 1 ]]; then
    pass "virt: serial: b115200 l7 pe s2 in one write sets the line once"
else
    fail "virt: serial: b115200 l7 pe s2 set the line $(grep -c 'baud rate 115384' "$BUILD/$PLAT-sertrace.txt" 2>/dev/null) times"
fi
vrefute "serial: nothing panics"                              "panic:"
vrefute "serial: no exception goes unhandled"                 "unhandled exception"

#
# Plugging things in and pulling them out, on xHCI. On a Raspberry Pi 4
# the sockets ARE root ports and hubs get pulled with things in them;
# every device in the boots above was there from the start. One boot,
# with a mouse that stays put throughout and must come through it all:
#
#   a hub is plugged into a root port, a keyboard into the hub, keys
#   are typed on it, and the HUB is pulled -- so the keyboard's driver,
#   asleep in a read with no timeout, must be woken (devusb's epstop at
#   detach), the hub's watcher must notice it is watching nothing and
#   go, and a control transfer left in flight must be abandoned WITHOUT
#   resetting the controller under the mouse (usbxhci.c, waittd);
#
#   then a keyboard straight into a root port, typed on and pulled.
#
# What is asserted at the end is that the controller holds exactly one
# slot -- the mouse's. Each of the three things above leaked one when
# this was first tried.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$BUILD/$PLAT-hqmp.sock" <<'PYEOF' > "$BUILD/$PLAT-hotplug.txt" 2>&1
import json, os, socket, subprocess, sys, threading, time
qemu, img, extra, qmp = sys.argv[1:5]
if os.path.exists(qmp):
    os.unlink(qmp)
args = [qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio", "-append", "pcibounce",
    "-device", "usb-mouse,port=4", "-qmp", "unix:%s,server,nowait" % qmp]
p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
def waitfor(what, secs, start=0):
    end = time.time() + secs
    while time.time() < end:
        if buf.find(what, start) >= 0:
            return True
        time.sleep(0.2)
    return False
def typed(line, settle=1.5):
    p.stdin.write(line.encode() + b"\r"); p.stdin.flush(); time.sleep(settle)
def q(f, o):
    f.write(json.dumps(o) + "\n"); f.flush()
    while True:
        r = json.loads(f.readline())
        if "return" in r or "error" in r:
            return r
QCODE = {" ": "spc", "-": "minus", "\n": "ret"}
def keys(f, text):
    for ch in text:
        q(f, {"execute": "send-key", "arguments": {"keys": [{"type": "qcode", "data": QCODE.get(ch, ch.lower())}], "hold-time": 40}})
        time.sleep(0.12)
def add(f, **a):
    return q(f, {"execute": "device_add", "arguments": a})
try:
    waitfor(b"init: starting the shell", 90)
    waitfor(b"mouseusb: ep", 30)
    time.sleep(3)
    s = socket.socket(socket.AF_UNIX); s.connect(qmp)
    f = s.makefile("rw"); f.readline()
    q(f, {"execute": "qmp_capabilities"})

    # a hub, a keyboard in the hub, and then the hub goes
    mark = len(buf)
    add(f, driver="usb-hub", id="h1", bus="usb-bus.0", port="1")
    waitfor(b"is a hub with", 25, mark); time.sleep(2)
    add(f, driver="usb-kbd", id="k1", bus="usb-bus.0", port="1.2")
    waitfor(b"kbdusb: ep", 25, mark); time.sleep(1.5)
    keys(f, "echo hub-keys\n"); time.sleep(2)
    mark = len(buf)
    q(f, {"execute": "device_del", "arguments": {"id": "h1"}})
    waitfor(b"has gone", 30, mark)
    waitfor(b"detached", 15, mark); time.sleep(2)

    # a keyboard in a root port, and then it goes
    mark = len(buf)
    add(f, driver="usb-kbd", id="k2", bus="usb-bus.0", port="2")
    waitfor(b"kbdusb: ep", 25, mark); time.sleep(1.5)
    keys(f, "echo root-keys\n"); time.sleep(2)
    mark = len(buf)
    q(f, {"execute": "device_del", "arguments": {"id": "k2"}})
    waitfor(b"detached", 20, mark); time.sleep(2)

    typed("cat /usb/usb/ctl")
    typed("echo dump > /usb/usb/ctl", 2.5)
    s.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
PYEOF
OUT="$(cat "$BUILD/$PLAT-hotplug.txt")"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"

vcheck "hotplug: a hub plugged into a root port after boot is seen and walked" "ep1.0 port 5: device attached"
vcheck "hotplug: keys typed on a keyboard plugged into that hub reach the shell" "hub-keys"
vcheck "hotplug: the pulled hub's watcher notices, and goes"  "has gone; so has what was on it"
vcheck "hotplug: keys typed on a keyboard plugged into a root port reach the shell" "root-keys"
nd="$(grep -ac 'kbdusb: ep.* detached' <<<"$OUT")"
if [[ "$nd" -eq 2 ]]; then
    pass "virt: hotplug: both keyboards' drivers were woken from their reads and left"
else
    fail "virt: hotplug: $nd of 2 keyboard drivers noticed their device had gone"
fi
vrefute "hotplug: pulling a hub does not reset the controller under everything else" "need recover"
vrefute "hotplug: no ring was thought stopped while it ran" "THOUGHT STOPPED"
slots="$(grep -a 'slots in use' <<<"$OUT" | tail -1 | sed -E 's/.* ([0-9]+) of [0-9]+ slots in use.*/\1/')"
if [[ "$slots" == "1" ]]; then
    pass "virt: hotplug: the controller holds one slot at the end -- the mouse's, which sat through it all"
else
    fail "virt: hotplug: '${slots:-no}' slots in use at the end, not 1 -- $(grep -a 'slots in use' <<<"$OUT" | tail -1)"
fi
if grep -aq '^ep2\.1 enabled interrupt' <<<"$OUT"; then
    pass "virt: hotplug: the mouse's endpoint is still enabled"
else
    fail "virt: hotplug: the mouse did not survive -- $(grep -a '^ep2' <<<"$OUT" | head -2 | tr '\n' '|')"
fi
vrefute "hotplug: nothing panics"                      "panic:"

#
# A device that drops off the bus and comes back between two of the
# watcher's looks (one a second): present before, present after, and
# the port it left disabled -- so every transfer after is a Transaction
# Error and, until the watcher looked at the port's enable as well as
# its presence, nothing ever set it up again. A Pi 5 soak lost its USB
# Ethernet that way for the rest of the boot. Here a keyboard in a root
# port is pulled and put back within a few milliseconds.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$BUILD/$PLAT-bqmp.sock" <<'PYEOF' > "$BUILD/$PLAT-blip.txt" 2>&1
import json, os, socket, subprocess, sys, threading, time
qemu, img, extra, qmp = sys.argv[1:5]
if os.path.exists(qmp):
    os.unlink(qmp)
args = [qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio",
    "-device", "usb-mouse,port=4", "-qmp", "unix:%s,server,nowait" % qmp]
p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
def waitfor(what, secs, start=0):
    end = time.time() + secs
    while time.time() < end:
        if buf.find(what, start) >= 0:
            return True
        time.sleep(0.2)
    return False
def q(f, o):
    f.write(json.dumps(o) + "\n"); f.flush()
    while True:
        r = json.loads(f.readline())
        if "return" in r or "error" in r:
            return r
QCODE = {" ": "spc", "-": "minus", "\n": "ret"}
def keys(f, text):
    for ch in text:
        q(f, {"execute": "send-key", "arguments": {"keys": [{"type": "qcode", "data": QCODE.get(ch, ch.lower())}], "hold-time": 40}})
        time.sleep(0.12)
try:
    waitfor(b"init: starting the shell", 90)
    waitfor(b"mouseusb: ep", 30)
    time.sleep(3)
    s = socket.socket(socket.AF_UNIX); s.connect(qmp)
    f = s.makefile("rw"); f.readline()
    q(f, {"execute": "qmp_capabilities"})
    mark = len(buf)
    q(f, {"execute": "device_add", "arguments": {"driver": "usb-kbd", "id": "b1", "bus": "usb-bus.0", "port": "3"}})
    waitfor(b"kbdusb: ep", 25, mark); time.sleep(1.5)
    keys(f, "echo before-blip\n"); time.sleep(2)
    mark = len(buf)
    q(f, {"execute": "device_del", "arguments": {"id": "b1"}})
    r = q(f, {"execute": "device_add", "arguments": {"driver": "usb-kbd", "id": "b2", "bus": "usb-bus.0", "port": "3"}})
    print("BLIP-READD %s" % ("ok" if "return" in r else r))
    waitfor(b"setting it up again", 20, mark)
    waitfor(b"kbdusb: ep", 25, buf.find(b"setting it up again", mark) if buf.find(b"setting it up again", mark) >= 0 else mark)
    time.sleep(1.5)
    keys(f, "echo after-blip\n"); time.sleep(2)
    s.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
PYEOF
OUT="$(cat "$BUILD/$PLAT-blip.txt")"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
vcheck "hotplug: a keyboard in a root port works before the blip" "before-blip"
if grep -aq '^BLIP-READD ok' <<<"$OUT"; then
    vcheck "hotplug: a device gone and back between two looks is noticed" "fell off the bus and came back; setting it up again"
    vcheck "hotplug: and set up again: keys typed on it reach the shell" "after-blip"
else
    skip "hotplug: QEMU would not put the keyboard back at once ($(grep -a '^BLIP-READD' <<<"$OUT"))"
fi
vrefute "hotplug: the blip panics nothing" "panic:"

#
# A keyboard in report protocol. Every boot keyboard is read with the
# boot protocol unless it is asked otherwise, and QEMU offers no other
# kind; "kbdusb=report" on the command line asks, so the report-
# descriptor path -- descriptor read, parsed by the Hid library,
# SET_PROTOCOL(report), reports decoded by it -- runs on a real device
# model. usb-kbd's descriptor is the HID spec's boot keyboard, so its
# reports are the same eight bytes either way; what this proves is the
# decoding path, and the shifted letters prove the modifier bits come
# through it.
#
python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$BUILD/$PLAT-rqmp.sock" <<'PYEOF' > "$BUILD/$PLAT-kbdreport.txt" 2>&1
import json, os, socket, subprocess, sys, threading, time
qemu, img, extra, qmp = sys.argv[1:5]
if os.path.exists(qmp):
    os.unlink(qmp)
args = [qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio", "-append", "kbdusb=report",
    "-device", "usb-kbd,port=1", "-device", "usb-mouse,port=2", "-qmp", "unix:%s,server,nowait" % qmp]
p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
def waitfor(what, secs):
    end = time.time() + secs
    while time.time() < end:
        if what in buf:
            return True
        time.sleep(0.2)
    return False
QCODE = {" ": "spc", "-": "minus", "\n": "ret"}
def qkey(f, ch):
    shift = ch.isupper()
    keys = (["shift"] if shift else []) + [QCODE.get(ch, ch.lower())]
    for down in (True, False):
        ev = [{"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": k}}}
              for k in (keys if down else reversed(keys))]
        f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": ev}}) + "\n")
        f.flush(); f.readline()
        time.sleep(0.05)
try:
    waitfor(b"init: starting the shell", 90)
    waitfor(b"kbdusb: ep", 30)
    time.sleep(2)
    s = socket.socket(socket.AF_UNIX); s.connect(qmp)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
    for ch in "echo Report-Keys\n":
        qkey(f, ch)
    time.sleep(3)
    s.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
PYEOF
OUT="$(cat "$BUILD/$PLAT-kbdreport.txt")"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
vcheck "kbdreport: kbdusb=report puts the keyboard in report protocol, decoded by its descriptor" "(report protocol, report 0)"
vrefute "kbdreport: the keyboard accepts SET_PROTOCOL(report)" "SET_PROTOCOL(report) failed"
vcheck "kbdreport: keys typed in report protocol reach the shell, shifted ones too" "Report-Keys"
vrefute "kbdreport: nothing panics"                     "panic:"

#
# The other virtio transport. QEMU's virtio-mmio is "legacy" (version 1)
# unless told otherwise, and everything above ran on that; a modern one
# finds its queues by three addresses instead of a page number, insists
# on FEATURES_OK, and -- the part that bites -- makes the network
# header twelve bytes instead of ten. Same devices, same checks, the
# other half of os/virtio/virtio.c.
#
cp "$VSD" "$BUILD/$PLAT-sd-modern.img"
MODOUT="$( (sleep 45; printf 'cat /n/dos/HELLO.TXT\r'; sleep 2; printf 'cat /net/ether0/ifstats\r'; sleep 4) | \
    timeout -s KILL 60 "$QEMU" $VIRTARGS -global virtio-mmio.force-legacy=false \
        -kernel "$BUILD/$PLAT-kernel.img" -display none -serial stdio \
        -drive "file=$BUILD/$PLAT-sd-modern.img,if=none,format=raw,id=sd" -device virtio-blk-device,drive=sd \
        -netdev user,id=n0 -device virtio-net-device,netdev=n0 2>/dev/null)"
OUT="$MODOUT"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
vcheck "modern transports are recognised"          "(network), modern transport"
vrefute "no device is left on a legacy transport"  "legacy transport"
vcheck "modern: entropy"                           "rng:  virtio-rng"
vcheck "modern: the disk reads through dossrv"     "hello from the SD card"
vcheck "modern: DHCP answers, with a 12-byte header" "etherusb: 10.0.2.15 mask"
vcheck "modern: the driver says which header it uses" "modern transport, header 12 bytes"
vrefute "modern: nothing panics"                   "panic:"

#
# The desktop, from a populated card.
#
# tools/mkcard.py writes what a Raspberry Pi's card holds -- dis/, lib/,
# fonts/, icons/, a writable usr/, a rootpath saying "local" -- as a
# FAT32 image, and the kernel takes its userspace from it through the
# same rootpath policy, dossrv and boot-baremetal.sh the board uses.
# skiplogon, because there is nobody here to type a password. What is
# asserted is that Lucifer DREW: its accent colour, which no console
# text and no kernel test pattern contains, covers a tab's worth of
# the screen.
#
# This is the check os/bcm2837/README.md has wanted since September
# ("a populated FAT32 card image booting through rootpath ... under
# QEMU"); it is here first because a virtio disk reads the 20MB the
# desktop loads in seconds.
#
VCARD="$BUILD/$PLAT-card.img"
printf 'local\n' > "$BUILD/rootpath"
: > "$BUILD/skiplogon"
# An LLM configured, as the first run's setup leaves it (lib/ndb/llm): an
# OpenAI-compatible server nothing answers at, so llmsrv starts and serves
# /mnt/llm with no key.  With nothing configured llmsrv is not started on
# any machine (it wants a key), here or hosted.
printf 'backend=openai\nurl=http://10.0.2.2:9/v1\nmodel=test\n' > "$BUILD/llm"
if python3 "$ROOT/tools/mkcard.py" "$VCARD" 192 /dis="$ROOT/dis" /lib="$ROOT/lib" \
        /fonts="$ROOT/fonts" /icons="$ROOT/icons" /acme="$ROOT/acme" /xenith="$ROOT/xenith" /usr= \
        /rootpath="$BUILD/rootpath" /skiplogon="$BUILD/skiplogon" /lib/ndb/llm="$BUILD/llm" > "$BUILD/mkcard.txt" 2>&1; then
    pass "virt: mkcard builds a populated FAT32 card ($(sed 's/^mkcard: [^:]*: //' "$BUILD/mkcard.txt"))"
    FSCK="$(command -v fsck.fat 2>/dev/null || ls /usr/sbin/fsck.fat /sbin/fsck.fat 2>/dev/null | head -1)"
    if [[ -n "$FSCK" ]]; then
        dd if="$VCARD" of="$BUILD/$PLAT-card.part" bs=512 skip=2048 status=none
        if "$FSCK" -n "$BUILD/$PLAT-card.part" > "$BUILD/fsck.txt" 2>&1; then
            pass "virt: fsck.fat finds nothing wrong with it"
        else
            fail "virt: fsck.fat objects to mkcard's image: $(tail -3 "$BUILD/fsck.txt" | tr '\n' ' ')"
        fi
        rm -f "$BUILD/$PLAT-card.part"
    else
        skip "virt: no fsck.fat to check mkcard's image with"
    fi

    rm -f "$VQMP"
    python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$VCARD" "$VQMP" "$BUILD/$PLAT-desktop.ppm" <<'PYEOF' > "$BUILD/$PLAT-desktop.txt" 2>&1
import json, os, socket, subprocess, sys, threading, time
qemu, img, extra, sd, qmp, ppm = sys.argv[1:7]
p = subprocess.Popen([qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio",
    "-drive", "file=%s,if=none,format=raw,id=sd" % sd, "-device", "virtio-blk-device,drive=sd",
    "-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0",
    "-device", "ramfb", "-device", "virtio-keyboard-device", "-device", "virtio-tablet-device",
    "-qmp", "unix:%s,server,nowait" % qmp],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
ACCENT = (0xE8, 0x55, 0x3A)
w = h = best = 0
try:
    end = time.time() + 180
    while time.time() < end and b"lucifer: INIT" not in buf:
        time.sleep(0.5)
    s = socket.socket(socket.AF_UNIX); s.connect(qmp)
    f = s.makefile("rw"); f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
    # Lucifer has started; dump until it has drawn, or a minute passes
    end = time.time() + 60
    while time.time() < end and best < 1000:
        time.sleep(3)
        if os.path.exists(ppm):
            os.unlink(ppm)
        f.write(json.dumps({"execute": "screendump", "arguments": {"filename": ppm}}) + "\n"); f.flush()
        f.readline(); time.sleep(1)
        if not os.path.exists(ppm):
            continue
        d = open(ppm, "rb").read()
        parts = d.split(b"\n", 3)
        w, h = map(int, parts[1].split()); px = parts[3]
        n = 0
        for o in range(0, w*h*3, 3):
            if px[o] == ACCENT[0] and px[o+1] == ACCENT[1] and px[o+2] == ACCENT[2]:
                n += 1
        best = max(best, n)

    # The software cursor. It starts at 0,0 and the desktop draws around
    # it; move the tablet to the middle of the screen and the arrow must
    # be THERE and must not still be at 0,0. The arrow is the kernel's
    # own (os/fb/screen.c: set mask black, clear-and-not-set white),
    # so it can be looked for exactly.
    CLR = [0xFF,0xFF,0x80,0x01,0x80,0x02,0x80,0x0C,0x80,0x10,0x80,0x10,0x80,0x08,0x80,0x04,
           0x80,0x02,0x80,0x01,0x80,0x02,0x8C,0x04,0x92,0x08,0x91,0x10,0xA0,0xA0,0xC0,0x40]
    SET = [0x00,0x00,0x7F,0xFE,0x7F,0xFC,0x7F,0xF0,0x7F,0xE0,0x7F,0xE0,0x7F,0xF0,0x7F,0xF8,
           0x7F,0xFC,0x7F,0xFE,0x7F,0xFC,0x73,0xF8,0x61,0xF0,0x60,0xE0,0x40,0x40,0x00,0x00]
    def arrow(px, w, h, x0, y0):
        hit = tot = 0
        for y in range(16):
            for x in range(16):
                st = SET[y*2 + (x >> 3)] & (0x80 >> (x & 7)); cl = CLR[y*2 + (x >> 3)] & (0x80 >> (x & 7))
                if not (st or cl) or x0+x < 0 or y0+y < 0 or x0+x >= w or y0+y >= h:
                    continue
                o = ((y0+y)*w + x0+x)*3; tot += 1
                if tuple(px[o:o+3]) == ((0, 0, 0) if st else (255, 255, 255)):
                    hit += 1
        return 100 * hit // max(tot, 1)
    time.sleep(10)          # several more batches drawn around a cursor nothing has moved
    ev = [{"type": "abs", "data": {"axis": "x", "value": 16384}},
          {"type": "abs", "data": {"axis": "y", "value": 16384}}]
    f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": ev}}) + "\n")
    f.flush(); f.readline()
    time.sleep(2)
    if os.path.exists(ppm):
        os.unlink(ppm)
    f.write(json.dumps({"execute": "screendump", "arguments": {"filename": ppm}}) + "\n"); f.flush()
    f.readline(); time.sleep(1)
    cmoved = corigin = -1
    if os.path.exists(ppm):
        d = open(ppm, "rb").read()
        parts = d.split(b"\n", 3)
        w, h = map(int, parts[1].split()); px = parts[3]
        cmoved = max(arrow(px, w, h, w//2 + dx, h//2 + dy) for dx in range(-3, 3) for dy in range(-3, 3))
        corigin = arrow(px, w, h, 0, 0)
    # What the boot started, from the serial console: ps lists every
    # Prog, whatever its name space.  Typed a character at a time, CR
    # for Enter, as shell_session does.  Then lucibridge's log, which is
    # all there is to say why it is not among them (start.sh sends its
    # errors there and nowhere else).  The bridge is the last to be up,
    # and on a slow host is not yet when the desktop is: look again until
    # its log says so.
    end = time.time() + 90
    while True:
        for c in "ps; cat /tmp/lucibridge.log\r":
            p.stdin.write(c.encode()); p.stdin.flush(); time.sleep(0.2)
        time.sleep(8)
        if b"lucibridge: agent session at" in buf or time.time() > end:
            break
    s.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
print("\nDESKTOP %dx%d accent %d" % (w, h, best))
print("CURSOR moved %d origin %d" % (cmoved, corigin))
PYEOF
    OUT="$(cat "$BUILD/$PLAT-desktop.txt")"
    [[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
    vcheck "the card's FAT32 partition mounts"         "init: /dev/sd0: type 0x0c"
    vcheck "userspace comes off the card (rootpath local)" "init: /dis grown from /n/dos.ro/dis"
    vcheck "/usr is the card's, writable"              "init: /usr from /n/dos/usr (writable)"
    vcheck "Acme's commands come off the card"        "init: /acme grown from /n/dos.ro/acme"
    vcheck "Xenith's commands come off the card"      "init: /xenith grown from /n/dos.ro/xenith"
    vcheck "boot-baremetal.sh narrows the namespace and starts the desktop" "boot: skiplogon"
    vcheck "Lucifer starts"                            "lucifer: INIT"
    #
    # The Assistant a board starts is the hosted one, agent and all: the
    # boards ran a boot of their own that started Lucifer and nothing it
    # works with, so a Pi's chat had no model, no tools and no plumber.
    # Module names as ps prints them.
    #
    for m in Llmsrv Wallet9p Msg9p Tools9p LuciBridge Plumber Luciuisrv; do
        if grep -qE "[[:space:]]$m(\[\\\$Sys\])?[[:space:]]*\$" <<<"$OUT"; then
            pass "virt: the board's Assistant runs $m, as a hosted one does"
        elif [[ "$m" == LuciBridge ]] && grep -qE "[[:space:]]AgentLib(\[\\\$Sys\])?[[:space:]]*\$" <<<"$OUT" &&
             grep -q "lucibridge: agent session at" <<<"$OUT"; then
            # ps prints the module a Prog is in: the bridge's one Prog was
            # in its library, and its log says it is up
            pass "virt: the board's Assistant runs $m, as a hosted one does (in AgentLib)"
        else
            fail "virt: no $m among the board's Progs (ps)"
        fi
    done
    desk="$(grep -a '^DESKTOP' <<<"$OUT" | tail -1)"
    read -r _ ddim _ dacc <<<"$desk"
    if [[ "$ddim" == "1280x720" && "${dacc:-0}" -ge 1000 ]]; then
        pass "virt: Lucifer draws the desktop on the ramfb screen ($desk)"
    else
        fail "virt: desktop -- '$desk'"
    fi
    #
    # The pointer is where it was put, and only there. flushmemscreen used
    # to mend the cursor against the rectangle devdraw flushed, which is a
    # batch's bounding box and not the pixels drawn: once the cursor stayed
    # on the screen unless an operation met it (#654), a box that merely
    # covered it made the arrow's own pixels the saved background, and the
    # first move left a second arrow behind at 0,0. It reached the board
    # because nothing here looked at the cursor at all.
    #
    curs="$(grep -a '^CURSOR' <<<"$OUT" | tail -1)"
    read -r _ _ cmoved _ corigin <<<"$curs"
    if [[ "${cmoved:-0}" -ge 95 ]]; then
        pass "virt: the pointer moved to mid-screen is drawn there ($curs)"
    else
        fail "virt: no arrow where the tablet put the pointer -- '$curs'"
    fi
    if [[ "${corigin:-100}" -le 50 && "${corigin:--1}" -ge 0 ]]; then
        pass "virt: and it left nothing behind at 0,0"
    else
        fail "virt: an arrow is still drawn at 0,0 after the pointer left -- '$curs'"
    fi
    vrefute "nothing panics under the desktop"          "panic:"

    #
    # And the same card with no screen: headless, which is a way of
    # running the machine and not a fault. boot-baremetal.sh asks the
    # draw device whether there is a display, and with none it must say
    # so ONCE and start nothing -- not retry logon three times and advise
    # fixing it, and not (with skiplogon, as here) start the desktop's
    # servers and then announce that the desktop has exited.
    #
    # This check has a twin above. The first version of that test asked
    # the question with cat, which fails on a machine WITH a screen, and
    # every machine came up headless; "Lucifer draws the desktop" is what
    # caught it. Between them the question is held from both sides.
    #
    cp "$VCARD" "$BUILD/$PLAT-card-headless.img"
    OUT="$(timeout -s KILL 150 "$QEMU" $VIRTARGS \
        -kernel "$BUILD/$PLAT-kernel.img" -display none -serial stdio \
        -drive "file=$BUILD/$PLAT-card-headless.img,if=none,format=raw,id=sd" -device virtio-blk-device,drive=sd \
        -netdev user,id=n0 -device virtio-net-device,netdev=n0 < /dev/null 2>/dev/null)"
    printf '%s\n' "$OUT" > "$BUILD/$PLAT-headless.txt"
    rm -f "$BUILD/$PLAT-card-headless.img"
    [[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
    vcheck "headless: with no screen the boot script says so"  "boot: no display -- running headless"
    vrefute "headless: logon is not tried"                  "wm/logon failed"
    vrefute "headless: the desktop is not started"          "lucifer: INIT"
    vrefute "headless: nothing claims a desktop exited"     "the desktop has exited"
    vcheck "headless: the machine is up -- shell and network" "etherusb: 10.0.2.15 mask"
    vrefute "headless: nothing panics"                      "panic:"

    #
    # Agent confinement, on the kernel (#1472, #1475).
    #
    # A confined agent is the user none, and what it is lent to read
    # is a read-only export (appl/veltro/nsconstruct.b): no kernel has
    # a read-only bind. The suites that hold an agent to that ran under
    # the emulator alone until a board's kernel was found to take other
    # bind flags than every emulator did (os/port/lib.h's MMASK;
    # tests/host/mountflags_test.sh now holds the copies of the flags
    # to one another, and this holds the kernel to what they mean).
    #
    # The same card, headless, at the console the boot leaves:
    #   - newns_test's BindFlags: the kernel refuses a bind or a mount
    #     with a flag that is none (8, which was a read-only mount) as
    #     a bad argument, and takes the flags there are;
    #   - nsreadonly_test: read-only is read-only all the way down in a
    #     confined name space;
    #   - legacy_test: a confined name space is built, not masked
    #     (#1485): unmounting every directory, three times, shows
    #     nothing of the name space it was made from (/usr, the card's
    #     /n/dos, /net); it begins in the core, and a tool given the
    #     network binds the legacy pieces in it, unwritable;
    #   - veltro_security_test, the restriction suite, twice. As a board
    #     has it, /mnt is mntgen(4), which makes mount points and no
    #     files, and /n/local has no host behind it: the cases that seed
    #     /mnt or grant an entry of /n/local skip. Then in a name space
    #     with a plain /mnt holding the tree's mount points and an
    #     /n/local with a directory in it, as a hosted one has, where
    #     none of those may skip. Either way the two cases that put a
    #     stand-in for the owner's files in /tmp skip: a board's /tmp
    #     is a memfs, which checks no user, so a fixture there shows
    #     nothing about none.
    # The tests and all they load (nsconstruct, testing, sh, cowfs,
    # /lib/veltro, ...) are on the card, as on a board's.
    #
    # Then the system's trees, which no name space is asked to protect.
    # The card is FAT: it has no owners, and dossrv refuses nobody. Boot
    # (osinit) binds /dis, /lib and the rest from a read-only export of
    # the card, so from the session's own shell, as the owner:
    #   - under /dis and under /lib a create, an open for write, a
    #     truncate, a remove and a wstat are each refused by that export
    #     ("file system read only"), the files hold what they held, and
    #     a program of the card's still loads and runs;
    #   - under /usr the same all succeed: it is the card's usr/, bound
    #     as dossrv serves it;
    #   - the card itself, /n/dos, takes a new file under dis/, which
    #     /dis then has, and gives it up: where an update is written;
    #   - what a session keeps of its own over /lib (the login profile
    #     binds the owner's lib before the card's) is written and lands
    #     in usr/, the card's lib/ unchanged: the model's settings, the
    #     theme chosen, a mark of the chat's, a pinned composition.
    #
    cp "$VCARD" "$BUILD/$PLAT-card-confine.img"
    python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$BUILD/$PLAT-card-confine.img" <<'PYEOF' > "$BUILD/$PLAT-confine.txt" 2>&1
import subprocess, sys, threading, time
qemu, img, extra, sd = sys.argv[1:5]
p = subprocess.Popen([qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio",
    "-drive", "file=%s,if=none,format=raw,id=sd" % sd, "-device", "virtio-blk-device,drive=sd",
    "-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()

def waitfor(what, secs):
    end = time.time() + secs
    while time.time() < end:
        if what in buf:
            return True
        time.sleep(0.2)
    return False

def typed(line, settle=2):
    p.stdin.write(line.encode() + b"\r"); p.stdin.flush(); time.sleep(settle)

# What is waited for and looked for is written A^B, which the shell
# prints as AB: the console echoes what is typed, and the echo must not
# be taken for the answer.
try:
    waitfor(b"running headless", 150)
    time.sleep(5)
    typed("/dis/tests/newns_test.dis -v; echo FLAGS^DONE", 1)
    waitfor(b"FLAGSDONE", 60)
    typed("/dis/tests/nsreadonly_test.dis -v; echo NSRO^DONE", 1)
    waitfor(b"NSRODONE", 120)
    typed("/dis/tests/legacy_test.dis -v; echo LEG^DONE", 1)
    waitfor(b"LEGDONE", 120)
    typed("/dis/tests/veltro_security_test.dis -v; echo VSEC^DONE", 1)
    waitfor(b"VSECDONE", 240)
    typed("mkdir /tmp/mnt /tmp/mnt/^(acme charon crypt editor factotum fractal ftree keysrv man mcp osk shell video wiki xenith)"
          " /tmp/local /tmp/local/proj; echo x > /tmp/local/proj/f")
    typed("@{bind -c /tmp/mnt /mnt; bind -c /tmp/local /n/local; /dis/tests/veltro_security_test.dis -v}; echo VSEC2^DONE", 1)
    waitfor(b"VSEC2DONE", 240)
    # the system's trees: one attempt a line, as a redirection the shell
    # cannot open ends its line
    typed("echo SYS^SUM `{sha1sum < /dis/sha1sum.dis} `{sha1sum < /lib/games/fortunes}")
    for f, new in (("/dis/sha1sum.dis", "/dis/ndb/sysro.new"), ("/lib/games/fortunes", "/lib/games/sysro.new")):
        typed("echo x > " + new, 1)
        typed("echo x >> " + f, 1)
        typed("echo x > " + f, 1)
        typed("rm " + f, 1)
        typed("chmod 600 " + f, 1)
        typed("if {ftest -e %s} {echo SYS^NEW %s there} {echo SYS^NEW %s none}" % (new, new, new), 1)
    typed("echo x > /n/dos.ro/rootpath", 1)
    typed("echo SYS^AFTER `{sha1sum < /dis/sha1sum.dis} `{sha1sum < /lib/games/fortunes}")
    typed("mkdir /usr/inferno/sysrw; echo one > /usr/inferno/sysrw/f; echo two >> /usr/inferno/sysrw/f; echo SYS^USR1 `{cat /usr/inferno/sysrw/f}")
    typed("mv /usr/inferno/sysrw/f /usr/inferno/sysrw/g; echo three > /usr/inferno/sysrw/g; echo SYS^USR2 `{cat /usr/inferno/sysrw/g} `{ls /usr/inferno/sysrw}")
    typed("rm /usr/inferno/sysrw/g; echo SYS^USR3 `{ls /usr/inferno/sysrw} .")
    typed("echo upd > /n/dos/dis/ndb/sysro.upd; echo SYS^CARD `{cat /dis/ndb/sysro.upd}")
    typed("rm /n/dos/dis/ndb/sysro.upd; if {ftest -e /dis/ndb/sysro.upd} {echo SYS^CARDRM there} {echo SYS^CARDRM gone}")
    typed("echo 'backend=sysro' > /lib/ndb/llm; echo SYS^LLM `{cat /lib/ndb/llm} / `{cat /usr/inferno/lib/ndb/llm} / `{cat /n/dos/lib/ndb/llm}")
    typed("echo halo > /lib/lucifer/theme/current; echo SYS^THEME `{cat /lib/lucifer/theme/current} / `{cat /usr/inferno/lib/lucifer/theme/current} / `{cat /n/dos/lib/lucifer/theme/current}")
    typed("echo -n > /lib/veltro/welcome_shown; echo pinned > /lib/matrix/compositions/sysro; echo SYS^OWN `{ls /usr/inferno/lib/veltro/welcome_shown /usr/inferno/lib/matrix/compositions/sysro}")
    typed("if {ftest -e /n/dos/lib/veltro/welcome_shown} {echo SYS^LIB changed} {if {ftest -e /n/dos/lib/matrix/compositions/sysro} {echo SYS^LIB changed} {echo SYS^LIB as it was}}")
    typed("echo SYS^DONE", 1)
    waitfor(b"SYSDONE", 60)
    time.sleep(1)
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
PYEOF
    rm -f "$BUILD/$PLAT-card-confine.img"
    CONF="$(tr -d '\r' < "$BUILD/$PLAT-confine.txt")"
    [[ "$VERBOSE" -eq 1 ]] && echo "$CONF"
    # between <from> and <to>: what one command printed
    between() { awk -v a="$1" -v b="$2" 'index($0, b) { exit } on { print } index($0, a) { on = 1 }' <<<"$CONF"; }

    OUT="$(between 'running headless' 'FLAGSDONE')"
    if grep -q -- '--- PASS: BindFlags (' <<<"$OUT"; then
        pass "virt: the kernel refuses a bind or mount with a flag that is none (8, once a read-only mount), and takes the flags there are ($(grep -E '^[0-9]+ passed' <<<"$OUT" | tail -1))"
    else
        fail "virt: newns_test's BindFlags did not pass in the kernel: $(grep -E -B3 -- '--- FAIL: BindFlags|cannot load' <<<"$OUT" | head -8 | tr '\n' ' ')"
    fi

    OUT="$(between 'FLAGSDONE' 'NSRODONE')"
    if grep -q -- '--- PASS: DefaultAgent (' <<<"$OUT" && grep -q -- '--- PASS: WriteToolCall (' <<<"$OUT" \
            && grep -q -- '--- PASS: ExecToolCall (' <<<"$OUT" && grep -q -- '--- PASS: AgentsInOverlay (' <<<"$OUT" \
            && grep -q -- '--- PASS: WritableGrant (' <<<"$OUT" && ! grep -q -- '--- FAIL: ' <<<"$OUT" \
            && grep -qE '^[0-9]+ passed' <<<"$OUT"; then
        pass "virt: nsreadonly_test: read-only is read-only all the way down in a confined name space ($(grep -E '^[0-9]+ passed' <<<"$OUT" | tail -1))"
    else
        fail "virt: nsreadonly_test did not pass in the kernel: $(grep -E -- '--- (FAIL|SKIP)|passed|cannot load|restrictns' <<<"$OUT" | head -6 | tr '\n' ' ')"
    fi

    OUT="$(between 'NSRODONE' 'LEGDONE')"
    if grep -q -- '--- PASS: ConfinedBeginsInCore (' <<<"$OUT" && grep -q -- '--- PASS: NetToolGivenLegacy (' <<<"$OUT" \
            && ! grep -q -- '--- FAIL: ' <<<"$OUT" && grep -qE '^6 passed' <<<"$OUT"; then
        pass "virt: legacy_test: a confined name space holds its view alone, unmount shows nothing under it ($(grep -E '^[0-9]+ passed' <<<"$OUT" | tail -1))"
    else
        fail "virt: legacy_test did not pass in the kernel: $(grep -E -A2 -- '--- (FAIL|SKIP)|passed|cannot load' <<<"$OUT" | head -9 | tr '\n' ' ')"
    fi

    OUT="$(between 'LEGDONE' 'VSECDONE')"
    vsum="$(grep -E '^[0-9]+ passed' <<<"$OUT" | tail -1)"
    if grep -q -- '--- PASS: RestrictNs (' <<<"$OUT" && ! grep -q -- '--- FAIL: ' <<<"$OUT" \
            && [[ "${vsum%% *}" -ge 39 ]] 2>/dev/null; then
        pass "virt: veltro_security_test: the agent's name-space restriction holds in the kernel, as a board has it ($vsum)"
    else
        fail "virt: veltro_security_test did not pass in the kernel: $(grep -A2 -- '--- FAIL' <<<"$OUT" | head -9 | tr '\n' ' ') $vsum"
    fi
    # what skips there skips for want of a fixture, and for nothing else
    oddskip="$(grep -B1 -- '--- SKIP: ' <<<"$OUT" | grep -E '^    ' | grep -vE 'cannot create .*fixture|/n/local is empty|the store under /tmp checks no user' | head -3)"
    if [[ -z "$oddskip" ]]; then
        pass "virt: veltro_security_test: what skips on a board's /mnt, /n/local and /tmp skips for want of a fixture ($(grep -c -- '--- SKIP: ' <<<"$OUT") cases)"
    else
        fail "virt: veltro_security_test skipped a case for another reason: $(tr '\n' ' ' <<<"$oddskip")"
    fi

    OUT="$(between 'VSECDONE' 'VSEC2DONE')"
    vsum="$(grep -E '^[0-9]+ passed' <<<"$OUT" | tail -1)"
    # a case about what none may do skips where /tmp's store checks no
    # user (a board's memfs): its fixture there would show nothing
    vskip="$(grep -B1 -- '--- SKIP: ' <<<"$OUT" | grep -E '^    ' | grep -v 'the store under /tmp checks no user')"
    if [[ -n "$vsum" ]] && ! grep -qE -- '--- FAIL: ' <<<"$OUT" && [[ -z "$vskip" ]] \
            && grep -q -- '--- PASS: RestrictNsCalendarTool (' <<<"$OUT" && grep -q -- '--- PASS: RestrictNsMailTool (' <<<"$OUT" \
            && grep -q -- '--- PASS: RestrictNsWalletGrant (' <<<"$OUT" && grep -q -- '--- PASS: RestrictNsMcpDeny (' <<<"$OUT" \
            && grep -q -- '--- PASS: PathsExposure (' <<<"$OUT"; then
        pass "virt: veltro_security_test: with a plain /mnt and an /n/local to grant from, every case runs and passes but the two that want a /tmp that checks users ($vsum)"
    else
        fail "virt: veltro_security_test with a plain /mnt: $(grep -A2 -E -- '--- (FAIL|SKIP)' <<<"$OUT" | head -9 | tr '\n' ' ') $vsum"
    fi
    OUT="$(between 'VSEC2DONE' 'SYSDONE')"
    sysbefore="$(grep -a '^SYSSUM ' <<<"$OUT" | tail -1)"; sysafter="$(grep -a '^SYSAFTER ' <<<"$OUT" | tail -1)"
    for sysf in "/dis/sha1sum.dis /dis/ndb/sysro.new" "/lib/games/fortunes /lib/games/sysro.new"; do
        sysnew="${sysf#* }"; sysf="${sysf%% *}"; systree="${sysf%/*}"
        vcheck "the system's trees are read-only: a create under $systree is refused" "cannot open $sysnew: file system read only"
        if [[ "$(grep -cF -- "cannot open $sysf: file system read only" <<<"$OUT")" -eq 2 ]]; then
            pass "virt: the system's trees are read-only: an open for write and a truncate of $sysf are each refused"
        else
            fail "virt: an open for write or a truncate of $sysf was not refused: $(grep -F -- "$sysf" <<<"$OUT" | grep -v '^; ' | head -4 | tr '\n' ' ')"
        fi
        vcheck "the system's trees are read-only: a remove of $sysf is refused" "rm: $sysf: file system read only"
        vcheck "the system's trees are read-only: a wstat of $sysf is refused" "chmod: cannot wstat $sysf: file system read only"
        vcheck "the system's trees are read-only: nothing was made under $systree" "SYSNEW $sysnew none"
    done
    vcheck "the read-only export itself refuses a write (/n/dos.ro)" "cannot open /n/dos.ro/rootpath: file system read only"
    if [[ "$(wc -w <<<"$sysbefore")" -eq 3 && "${sysbefore#SYSSUM }" == "${sysafter#SYSAFTER }" ]]; then
        pass "virt: the system's trees are read-only: the files hold what they held, and a program of the card's /dis still loads and runs (${sysbefore#SYSSUM })"
    else
        fail "virt: a file of the system's changed, or sha1sum no longer runs: before '$sysbefore' after '$sysafter'"
    fi
    vcheck "/usr is written: a create and an open for write"  "SYSUSR1 one two"
    vcheck "/usr is written: a wstat (a rename) and a truncate" "SYSUSR2 three /usr/inferno/sysrw/g"
    vcheck "/usr is written: a remove"                       "SYSUSR3 ."
    vcheck "the card itself is written through /n/dos, and /dis has what was put there" "SYSCARD upd"
    vcheck "and gives it up again"                            "SYSCARDRM gone"
    vcheck "the model's settings are written, and land in usr/ with the card's lib/ as it was" \
        "SYSLLM backend=sysro / backend=sysro / backend=openai url=http://10.0.2.2:9/v1 model=test"
    if grep -qE '^SYSTHEME halo / halo[a-z]* / brimstone$' <<<"$OUT"; then
        pass "virt: the theme is switched and kept in usr/, with the card's lib/ as it was"
    else
        fail "virt: the theme was not switched, or not kept in usr/: $(grep -a '^SYSTHEME' <<<"$OUT" | tail -1)"
    fi
    vcheck "a mark of the chat's and a pinned composition land in usr/" \
        "SYSOWN /usr/inferno/lib/matrix/compositions/sysro /usr/inferno/lib/veltro/welcome_shown"
    vcheck "and the card's lib/ is as it was"                 "SYSLIB as it was"
    OUT="$CONF"
    vcheck "boot lends the card read-only for the system's trees" "init: /n/dos lent read-only on /n/dos.ro"
    vcheck "/lib comes through the read-only export"          "init: /lib grown from /n/dos.ro/lib"
    vrefute "agent confinement: nothing panics"             "panic:"

    #
    # A board that asked for updates (dist(8), docs/UPDATES.md): a release
    # put on the card, what the next boot runs, read-only, before anything
    # osinit starts; a copy changed on the card not used.
    #
    while IFS= read -r l; do
        case "$l" in
        PASS:*) pass "${l#PASS: }" ;;
        FAIL:*) fail "${l#FAIL: }" ;;
        *) echo "      $l" ;;
        esac
    done < <(python3 "$ROOT/tests/host/dist_board.py" "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$ROOT" "$BUILD" 2>&1 || true)

    #
    # A board whose disk is an encrypted volume (diskcrypt(4)): opened
    # by a password asked for at the console, before anything that
    # keeps a key is up; a wrong one refused; none, and the machine
    # comes up on its card.
    #
    while IFS= read -r l; do
        case "$l" in
        PASS:*) pass "${l#PASS: }" ;;
        FAIL:*) fail "${l#FAIL: }" ;;
        *) echo "      $l" ;;
        esac
    done < <(python3 "$ROOT/tests/host/cryptroot_board.py" "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$ROOT" "$BUILD" 2>&1 || true)

    #
    # A module replaced under the programs that have it loaded (relink(1)),
    # with this machine's JIT and without: tests/relinkdrive.b at the console.
    #
    while IFS= read -r l; do
        case "$l" in
        PASS:*) pass "${l#PASS: }" ;;
        FAIL:*) fail "${l#FAIL: }" ;;
        *) echo "      $l" ;;
        esac
    done < <(python3 "$ROOT/tests/host/relink_board.py" "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$ROOT" "$BUILD" 2>&1 || true)

    #
    # Modules held to a signature (sign(3)): the attacks of tests/host/sign.
    #
    while IFS= read -r l; do
        case "$l" in
        PASS:*) pass "${l#PASS: }" ;;
        FAIL:*) fail "${l#FAIL: }" ;;
        *) echo "      $l" ;;
        esac
    done < <(python3 "$ROOT/tests/host/sign_board.py" "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$ROOT" "$BUILD" 2>&1 || true)

    #
    # The login screen a board shows, and the Desktop chosen on it.
    #
    # The boards had a boot of their own, and every change to the login
    # screen went into the hosted one alone: four releases of card images
    # shipped with no choice of interface.  This boots a card with no
    # skiplogon, as a Pi's first boot is, and drives the screen with a
    # USB keyboard, as a Pi's is: the picker is found under the password field (the
    # second line of ink below it, as tests/host/interface_test.sh finds
    # it), Down changes it and Up puts it back; then Down, the first
    # password typed twice, and the board must log in and start the
    # Desktop -- wm/wm, which only that choice starts.
    #
    LUSR="$BUILD/$PLAT-loginusr"
    rm -rf "$LUSR"; mkdir -p "$LUSR/inferno/secstore" "$LUSR/inferno/keyring" "$LUSR/inferno/lib" "$LUSR/inferno/tmp"
    LCARD="$BUILD/$PLAT-card-login.img"
    if python3 "$ROOT/tools/mkcard.py" "$LCARD" 192 /dis="$ROOT/dis" /lib="$ROOT/lib" \
            /fonts="$ROOT/fonts" /icons="$ROOT/icons" /acme="$ROOT/acme" /xenith="$ROOT/xenith" /usr="$LUSR" \
            /rootpath="$BUILD/rootpath" > "$BUILD/mkcard-login.txt" 2>&1; then
        rm -f "$VQMP"
        python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$LCARD" "$VQMP" "$BUILD/$PLAT-login.ppm" <<'PYEOF' > "$BUILD/$PLAT-login.txt" 2>&1
import json, os, re, socket, subprocess, sys, threading, time
qemu, img, extra, sd, qmp, ppm = sys.argv[1:7]
p = subprocess.Popen([qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "stdio",
    "-drive", "file=%s,if=none,format=raw,id=sd" % sd, "-device", "virtio-blk-device,drive=sd",
    "-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0",
    "-device", "ramfb", "-device", "usb-kbd", "-device", "virtio-tablet-device",
    "-qmp", "unix:%s,server,nowait" % qmp],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
def say(*a):
    buf.extend(("\n" + " ".join(str(x) for x in a) + "\n").encode())
def waitbuf(what, secs):
    end = time.time() + secs
    while time.time() < end and what.encode() not in buf:
        time.sleep(0.5)
    return what.encode() in buf
try:
    waitbuf("init: starting the shell", 120)
    waitbuf("kbdusb: ep", 120)
    for _ in range(100):
        try:
            s = socket.socket(socket.AF_UNIX); s.connect(qmp); break
        except OSError:
            time.sleep(0.2)
    f = s.makefile("rw"); f.readline()
    def cmd(c, a=None):
        m = {"execute": c}
        if a is not None:
            m["arguments"] = a
        f.write(json.dumps(m) + "\n"); f.flush()
        while True:
            r = json.loads(f.readline())
            if "return" in r or "error" in r:
                return r
    cmd("qmp_capabilities")
    def dump():
        if os.path.exists(ppm):
            os.unlink(ppm)
        cmd("screendump", {"filename": ppm})
        time.sleep(1)
        d = open(ppm, "rb").read()
        parts = d.split(b"\n", 3)
        w, h = map(int, parts[1].split())
        return w, h, parts[3]
    def picker(w, h, px):
        def at(x, y):
            o = (y*w + x)*3
            return px[o:o+3]
        bg = at(w - 4, 4)	# not (4,4): the pointer's arrow is drawn at 0,0
        def ink(y):
            return [x for x in range(0, w, 2) if at(x, y) != bg]
        field = None
        for y in range(h):
            xs = ink(y)
            if len(xs) > 125 and len(set(at(x, y) for x in xs)) <= 3:
                field = y
                break
        if field is None:
            return None
        y = field
        while y < h and ink(y):
            y += 1
        rows = []
        while y < h and len(rows) < 2:
            while y < h and not ink(y):
                y += 1
            y0 = y
            while y < h and ink(y):
                y += 1
            rows.append((y0, y))
        if len(rows) < 2 or rows[1][0] >= h:
            return None
        return rows[1]
    def band(px, w, y0, y1):
        return px[(y0 - 4)*w*3:(y1 + 4)*w*3]
    # a press and a release, on the USB keyboard: kbdusb types what it
    # reads through /dev/keyboard, which the login screen holds.  (The
    # virtio keyboard is a kernel driver whose keys go only to the
    # console's queue: a QEMU board's, never a Pi's.)
    def key(k):
        for down in (True, False):
            cmd("input-send-event", {"events": [{"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": k}}}]})
            time.sleep(0.05)
        time.sleep(0.3)
    # the login screen: the picker found, the same in two dumps
    prev = None
    rows = None
    end = time.time() + 300
    while time.time() < end:
        time.sleep(3)
        w, h, px = dump()
        r = picker(w, h, px)
        if r and prev and r == prev[0] and band(px, w, *r) == prev[1]:
            rows = r
            break
        prev = (r, band(px, w, *r)) if r else None
    if not rows:
        say("LOGIN no picker under the field")
        rows = (0, 0)
    else:
        say("LOGIN picker rows %d-%d" % rows)
    start = band(px, w, *rows)
    key("down"); time.sleep(2)
    w, h, px = dump()
    say("LOGIN down", "changed" if band(px, w, *rows) != start else "same")
    key("up"); time.sleep(2)
    w, h, px = dump()
    say("LOGIN up", "back" if band(px, w, *rows) == start else "different")
    key("down"); time.sleep(1)
    for _ in range(2):
        for c in "hunter22":
            key(c)
        key("ret")
        time.sleep(4)
    waitbuf("boot: interface", 120)
    # Asked again until wm/wm is there: how long the session's services
    # take before it depends on the host, and on secstore still at the
    # new account's keys (one ps 20 s on was too soon on a busy machine).
    end = time.time() + 120
    while time.time() < end and not re.search(rb"\sWm(\[\$Sys\])?\s*$", bytes(buf), re.M):
        time.sleep(10)
        for c in "ps\r":
            p.stdin.write(c.encode()); p.stdin.flush(); time.sleep(0.2)
        time.sleep(8)
    s.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
PYEOF
        OUT="$(cat "$BUILD/$PLAT-login.txt")"
        [[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
        vcheck "login: a board's login screen offers the interfaces (the picker under the field)" "LOGIN picker rows"
        vcheck "login: Down chooses the next interface"         "LOGIN down changed"
        vcheck "login: Up chooses the one before"               "LOGIN up back"
        vcheck "login: the first password set logs in"          "boot: logged in"
        # the login screen loads keys into, and saves through, a factotum
        # the board did not have: it said "logged in" and saved nothing
        vcheck "login: a factotum takes the account and saves its keys" "logon: secstore save-back enabled"
        vcheck "login: the interface chosen, Desktop, is started" "boot: interface Desktop"
        if grep -qE '[[:space:]]Wm(\[\$Sys\])?[[:space:]]*$' <<<"$OUT"; then
            pass "virt: login: the Desktop is wm/wm"
        else
            fail "virt: login: no wm/wm among the board's Progs (ps)"
        fi
        vrefute "login: Lucifer is not started on the Desktop"  "lucifer: INIT"
        vrefute "login: logon does not fail"                    "wm/logon failed"
        # the kernel root's font is the whole one's Latin-1 line under the
        # same name: in front of the card's it had no bullet for the field
        vrefute "login: the card's fonts are used, not the kernel's cut-down one" "bad character set"
        vrefute "login: nothing panics"                         "panic:"
    else
        fail "virt: mkcard could not build the login card: $(tail -2 "$BUILD/mkcard-login.txt" | tr '\n' ' ')"
    fi
    rm -rf "$LUSR" "$LCARD"

    #
    # The collector frees cycles with the desktop up. An object in a
    # cycle -- every sh, which holds itself -- is freed only at the end
    # of a collector epoch, and with the keyboard's lexicon in the heap
    # (wm/osk, some 250000 objects) an epoch took 54 traversals of it:
    # on the Pi 4 one ended every 4.5 minutes at idle and a load left a
    # backlog, and here, under TCG, none ended at all. gc_cycle_test drops
    # 1000 cycles and waits two minutes (twice Idlegcgap) for them to go, at the console of
    # this desktop, osk's lexicon and all.
    #
    python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$VCARD" <<'PYEOF' > "$BUILD/$PLAT-gccycle.txt" 2>&1
import re, subprocess, sys, threading, time
qemu, img, extra, card = sys.argv[1:5]
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img, "-display", "none", "-serial", "stdio",
    "-drive", "file=%s,if=none,format=raw,id=sd" % card, "-device", "virtio-blk-device,drive=sd",
    "-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0",
    "-device", "ramfb", "-device", "virtio-keyboard-device", "-device", "virtio-tablet-device"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def rd():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=rd, daemon=True).start()
def waitfor(pat, secs, start=0):
    end = time.time() + secs
    while time.time() < end:
        if re.search(pat, bytes(buf[start:])):
            return True
        time.sleep(0.3)
    return False
def typed(line, settle=1.5):
    p.stdin.write(line.encode() + b"\r"); p.stdin.flush(); time.sleep(settle)
try:
    waitfor(rb"lucifer: INIT", 180)
    time.sleep(30)		# the desktop up, osk's lexicon loaded
    typed("echo OSKPROCS `{ps | grep Osk | wc -l}")
    m = len(buf)
    typed("/dis/tests/gc_cycle_test.dis -v", 0.5)
    waitfor(rb"\n(PASS|FAIL)\r?\n", 240, m)
    time.sleep(1)
finally:
    p.kill()
sys.stdout.write(buf.decode("utf-8", "replace"))
PYEOF
    OUT="$(tr -d '\r' < "$BUILD/$PLAT-gccycle.txt")"
    [[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
    # without osk the heap is small and the old collector passed too
    if grep -qE '(^|; )OSKPROCS [1-9]' <<<"$OUT"; then pass "virt: gc: osk is up, its lexicon in the heap"
    else fail "virt: gc: osk is up, its lexicon in the heap -- $(grep -a OSKPROCS <<<"$OUT" | tail -1)"; fi
    vcheck "gc: 1000 cycles are freed with the desktop up" "PASS: CyclesFreed"
    vrefute "gc: nothing panics"                        "panic:"

    #
    # More than one Dis VM (#944): #X, the vm command, programs in VMs 1
    # and 2 at once, and the two places the kernel crosses between VMs --
    # a VM 1 client of a file a VM 0 program serves through file2chan
    # (devsrv), and a VM 0 kill of a VM 1 Prog (devprog). Correctness
    # here; how much faster four VMs are is measured on the board, which
    # TCG is no stopwatch for.
    #
    # its own card: the desktop's, with a vms file placing one program
    # at boot and naming one that is not there
    printf '# boot placement (#944)\n1 sleep 600\n3 nosuchprogram\n' > "$BUILD/vms"
    python3 "$ROOT/tools/mkcard.py" "$BUILD/$PLAT-card-vm.img" 192 /dis="$ROOT/dis" /lib="$ROOT/lib" \
        /fonts="$ROOT/fonts" /icons="$ROOT/icons" /acme="$ROOT/acme" /xenith="$ROOT/xenith" /usr= \
        /rootpath="$BUILD/rootpath" /skiplogon="$BUILD/skiplogon" /vms="$BUILD/vms" > "$BUILD/mkcard-vm.txt" 2>&1
    python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$VIRTARGS" "$BUILD/$PLAT-card-vm.img" <<'PYEOF' > "$BUILD/$PLAT-vm.txt" 2>&1
import re, subprocess, sys, threading, time
qemu, img, extra, card = sys.argv[1:5]
p = subprocess.Popen([qemu] + extra.split() + ["-kernel", img, "-display", "none", "-serial", "stdio",
    "-drive", "file=%s,if=none,format=raw,id=sd" % card, "-device", "virtio-blk-device,drive=sd"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def rd():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=rd, daemon=True).start()
def waitfor(pat, secs, start=0):
    end = time.time() + secs
    while time.time() < end:
        if re.search(pat, bytes(buf[start:])):
            return True
        time.sleep(0.3)
    return False
def typed(line, settle=1.5):
    p.stdin.write(line.encode() + b"\r"); p.stdin.flush(); time.sleep(settle)
try:
    waitfor(rb"init: starting the shell", 150)
    time.sleep(8)
    typed("vm")
    m = len(buf)
    typed("vm 1 jitbench2", 0.5)
    typed("vm 2 jitbench2", 0.5)
    end = time.time() + 300
    while len(re.findall(rb"Total Time: \d+ ms", bytes(buf[m:]))) < 2 and time.time() < end:
        time.sleep(0.5)
    time.sleep(1)
    # Three VMs loading the same module at the same instant: the loads
    # contend for the JIT's compile lock, and the one that waited used
    # to let its interpreter go, so its VM's collector swept the module
    # being parsed (libinterp/load.c, lockedcompile). The Pi 4's soak
    # panicked on this a minute in. sh is loaded in none of the three
    # yet, so all three parse and compile it.
    m = len(buf)
    typed("load std; for(n in 1 2 3) { vm $n sh -c 'load std; for(i in 1 2 3 4 5 6 7 8){ sleep 0 }; echo CONCSH-ok' & }", 0.5)
    end = time.time() + 60
    # a shell's "; " prompt can come out ahead of one on its line
    while len(re.findall(rb"(?m)^(?:; )*CONCSH-ok\r?$", bytes(buf[m:]))) < 3 and time.time() < end:
        time.sleep(0.5)
    time.sleep(1)
    typed("ramfile /chan/vmrf served-from-vm0", 1)
    typed("vm 1 cat /chan/vmrf", 3)
    typed("vm 1 sh -c 'echo written-by-vm1 > /chan/vmrf'", 3)
    typed("echo VMRF `{cat /chan/vmrf}", 2)
    # not pid=`{vm 1 sleep 300}: the sleep shares vm's output, which
    # there is the substitution's pipe, held open for the 300 seconds
    typed("ramfile /chan/vmpid", 1)
    typed("vm 1 sleep 300 > /chan/vmpid", 2)
    typed("pid=`{cat /chan/vmpid}; echo VMSLEEP pid $pid", 2)
    typed("ps; echo VMPSBEFORE", 3)
    typed("kill $pid; sleep 1; echo VMPS; ps; echo VMKILLED", 3)
    typed("vm 1 sh -c 'load tk'", 4)
    # the VM directories by name, as a listing gives them: vmgen once
    # gave devdir a name on its own stack, dead by the time devdirread
    # packed it -- every listing came back garbage
    typed("ls '#X/vm'; echo VMLSEND", 2)
    # vmstress: echo servers and allocators in VMs 1-3, traffic to them
    # from VM 0 and between them, a job started every 300 ms, bursts
    # in all four at once, sleepers killed across VMs; every count
    m = len(buf)
    typed("vmstress run /tmp/vs 75", 0.5)
    waitfor(rb"vmstress: stopped", 200, m)
    # its end kills, from VM 0, clients that may be inside a file another
    # VM serves: each must die, in its own VM, and nothing else may break
    time.sleep(10)
    typed("echo VSAFTER; for(i in 2 3){cat '#X/vm/'^$i^/status}; ps | grep Vmstress; echo VSAFTEREND", 3)
    typed("vm")
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
PYEOF
    rm -f "$BUILD/$PLAT-card-vm.img"
    OUT="$(cat "$BUILD/$PLAT-vm.txt")"
    [[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
    vcheck "vm: the card's vms file starts a program in VM 1 at boot" "init: vm 1: /dis/sleep.dis 600, pid "
    vcheck "vm: and says so when one it names is not there"   "init: vms: /dis/nosuchprogram.dis in VM 3:"
    vcheck "vm: #X lists the VMs: 0, and 1 and 3 from the card" "vms 3 max 4"
    vcheck "vm: the boot-placed program is in VM 1"           "vm 1 progs 1 "
    nt="$(grep -ac 'Total Time: [0-9]* ms' <<<"$OUT")"
    if [[ "$nt" -ge 2 ]]; then
        pass "virt: vm: jitbench2 in VM 1 and VM 2 at once, both to the end ($(grep -ao 'Total Time: [0-9]* ms' <<<"$OUT" | tr '\n' ' '))"
    else
        fail "virt: vm: jitbench2 in VMs 1 and 2 finished $nt time(s), not 2"
    fi
    vcheck "vm: with VM 2, four"                              "vms 4 max 4"
    # each on a line of its own, or after the prompts of the shell that
    # started them: "; CONCSH-ok" was not counted, and three that had
    # finished were reported as two (the typed command's own echo of
    # the word is in the middle of its line and never counted)
    nc="$(tr -d '\r' <<<"$OUT" | grep -acE '^(; )*CONCSH-ok$')"
    if [[ "$nc" -ge 3 ]]; then
        pass "virt: vm: sh started in VMs 1, 2 and 3 at the same instant -- three loads contending for the compiler -- all three run to the end"
    else
        fail "virt: vm: sh in VMs 1-3 at once: $nc of 3 finished"
    fi
    vcheck "vm: a VM 1 program reads a file a VM 0 program serves (file2chan across VMs)" "served-from-vm0"
    vcheck "vm: and writes it"                                "VMRF written-by-vm1"
    if grep -aqE "^VMSLEEP pid [0-9]+" <<<"$(tr -d '\r' <<<"$OUT")"; then
        pass "virt: vm: a VM 1 Prog is given a pid"
    else
        fail "virt: vm: vm 1 sleep gave no pid"
    fi
    VMOUT="$(tr -d '\r' <<<"$OUT")"
    if sed -n '/echo VMPSBEFORE/,/^VMPSBEFORE/p' <<<"$VMOUT" | grep -aq "Sleep"; then
        pass "virt: vm: ps lists the VM 1 Prog among VM 0's (/prog across VMs)"
    else
        fail "virt: vm: ps does not show the VM 1 sleep"
    fi
    # by pid: the sleep the card's vms file started at boot is a Sleep too
    killpid="$(grep -aoE '^VMSLEEP pid [0-9]+' <<<"$VMOUT" | grep -oE '[0-9]+$' | head -1)"
    if [[ -z "$killpid" ]]; then
        fail "virt: vm: no pid to kill"
    elif sed -n '/^VMPS$/,/^VMKILLED$/p' <<<"$VMOUT" | grep -aqE "^ *$killpid "; then
        fail "virt: vm: VM 1's sleep (pid $killpid) outlived its kill from VM 0"
    else
        pass "virt: vm: VM 0 kills it (devprog across VMs)"
    fi
    vcheck "vm: \$Tk stays VM 0's: VM 1's shell cannot load it" "not built-in"
    vls="$(sed -n "/ls .#X\/vm.; echo VMLSEND/,/^VMLSEND/p" <<<"$VMOUT" | grep -acE '^#X/vm/[0-3]$')"
    if [[ "$vls" -eq 4 ]]; then
        pass "virt: vm: ls '#X/vm' names VMs 0-3 (a name devdir keeps outlives the generator)"
    else
        fail "virt: vm: ls '#X/vm' gave $vls of 4 VM names: $(sed -n "/ls .#X\/vm.; echo VMLSEND/,/^VMLSEND/p" <<<"$VMOUT" | head -6 | tr '\n' ' ')"
    fi
    vs="$(grep -aE '^vmstress: [0-9]+s starts' <<<"$VMOUT" | tail -1)"
    if [[ -z "$vs" ]]; then
        fail "virt: vmstress: no report (did it start? $(grep -a 'vmstress:' <<<"$VMOUT" | head -2 | tr '\n' ' '))"
    elif grep -qE 'startfail 0 .*burstfail 0 kills [1-9][0-9]* killfail 0 traffic ok [1-9][0-9]* bad 0;' <<<"$vs" &&
        ! grep -qE 'starts 0 |done 0 |bursts 0 ' <<<"$vs" && grep -aq '^vmstress: stopped' <<<"$VMOUT"; then
        pass "virt: vmstress: churn, bursts, kills and traffic across four VMs, nothing failed (${vs%%;*})"
    else
        fail "virt: vmstress: $vs"
    fi
    vsafter="$(sed -n '/^VSAFTER$/,/^VSAFTEREND$/p' <<<"$VMOUT")"
    if grep -aq '^vm 2 progs 0 ' <<<"$vsafter" && grep -aq '^vm 3 progs 0 ' <<<"$vsafter" && ! grep -aq 'Vmstress' <<<"$vsafter"; then
        pass "virt: vmstress: everything it started is gone 10 s after it stops -- clients killed from VM 0 while inside another VM's served file included"
    else
        fail "virt: vmstress: left behind after its end: $(tr '\n' ' ' <<<"$vsafter")"
    fi
    vrefute "vm: nothing panics"                              "panic:"
    vrefute "vm: no exception goes unhandled"                 "unhandled exception"
else
    fail "virt: mkcard failed: $(tail -2 "$BUILD/mkcard.txt" | tr '\n' ' ')"
fi

# No entropy source: the machine fails closed (os/port/random.c).
#
# The same kernel without virtio-rng, on a cortex-a53, which has no
# RNDR: no generator at all. It must still boot to its shell (nrand,
# which picks port numbers, never waits), make no key material -- a read
# of #c/notquiterandom, what libsec's key generators are, waits and says
# why -- and leave #c/random's readers waiting too. Then the same with
# "insecurerandom" on the command line, when the counter is handed out
# and labelled. Every board without a generator used to hand it out
# silently but for one line. A marker is printed as A^B so the typed
# line, which the console echoes, cannot be taken for the output.
NORNGARGS="${VIRTARGS/ -device virtio-rng-device/}"
savedargs="$QEMUARGS"
QEMUARGS="$NORNGARGS"
NROUT="$(SESSION_DRAIN=20 shell_session "$BUILD/$PLAT-kernel.img" \
    '{read 32 < /dev/notquiterandom > /dev/null; echo KEY^BYTES-MADE} &' \
    '{read 16 < /dev/random > /dev/null; echo POOL^BYTES-MADE} &' \
    'sleep 9' \
    'echo NORNG^SHELL-ALIVE')"
QEMUARGS="$NORNGARGS -append insecurerandom"
INSOUT="$(SESSION_DRAIN=20 shell_session "$BUILD/$PLAT-kernel.img" \
    'read 32 < /dev/notquiterandom > /dev/null; echo WEAKKEY^BYTES-MADE' \
    'read 16 < /dev/random > /dev/null; echo WEAKPOOL^BYTES-MADE')"
QEMUARGS="$savedargs"
printf '%s\n' "$NROUT" > "$BUILD/$PLAT-norng.txt"
printf '%s\n' "$INSOUT" > "$BUILD/$PLAT-insecure.txt"
nrcheck() { if grep -qaF -- "$2" <<<"$NROUT"; then pass "virt: no rng: $1"; else fail "virt: no rng: $1 -- no '$2' (see $BUILD/$PLAT-norng.txt)"; fi; }
nrrefute() { if grep -qaF -- "$2" <<<"$NROUT"; then fail "virt: no rng: $1 -- '$2' (see $BUILD/$PLAT-norng.txt)"; else pass "virt: no rng: $1"; fi; }
nrcheck "the kernel says there is no entropy source" "rng:  NO ENTROPY SOURCE"
nrcheck "it still reaches its shell" "NORNGSHELL-ALIVE"
nrcheck "key material waits, and says why" "there is NO ENTROPY SOURCE on this machine; 32 bytes of key material have waited"
nrcheck "a reader of #c/random waits, and says why" "a reader of #c/random has waited"
nrrefute "no key material is made" "KEYBYTES-MADE"
nrrefute "nothing is read from #c/random" "POOLBYTES-MADE"
nrrefute "no counter is handed out" "PREDICTABLE"
nrrefute "nothing panics" "panic:"
if grep -qaF "Keys made on it are PREDICTABLE" <<<"$INSOUT" && grep -qaF "WEAKKEYBYTES-MADE" <<<"$INSOUT" \
   && grep -qaF "WEAKPOOLBYTES-MADE" <<<"$INSOUT"; then
    pass "virt: no rng: with insecurerandom, both files answer with the counter, and the console says what it is"
else
    fail "virt: no rng: with insecurerandom -- $(grep -a 'random\|BYTES-MADE' <<<"$INSOUT" | head -4 | tr '\n' ' ') (see $BUILD/$PLAT-insecure.txt)"
fi

echo ""
}

if want_platform virt; then
run_virt
fi

#
# The third machine: a Raspberry Pi 4 (os/bcm2711), on QEMU's raspi4b.
#
# Almost none of this kernel is new. The drivers are os/bcm's, the ones
# the Pi 3 runs; the interrupt controller and the clock are os/arm64's,
# the ones virt runs (a Pi 4 has a GIC-400); what is the board's own is
# a memory map, a list of interrupt numbers and a random-number
# generator. So what this asks is whether those three were put together
# right: the same drivers, reached through a different controller at
# different addresses.
#
# raspi4b arrived in QEMU 9.0. An older QEMU skips, which is not a pass.
#
# What QEMU's model has and has not decides what can be asked of it. It
# has the UARTs, the mailbox and framebuffer, the SD controllers, the
# DWC2 USB controller (so: a USB keyboard, mouse and Ethernet, exactly
# as on raspi3b). It has NO gigabit Ethernet, NO PCIe and so none of the
# board's four USB-A ports, and NO random-number generator -- the kernel
# finds that out for itself and says so (os/bcm2711/random.c).
#
# insecurerandom: QEMU's raspi4b has no RNG200, so this machine has no
# entropy source, and without the word the kernel makes no key on it
# (os/port/random.c) -- which is right on a board and would stop the
# desktop here. The word lets it hand out a labelled counter instead;
# the check below sees the label. It reaches the kernel as the
# firmware command line, as cmdline.txt does on a board.
PI4ARGS="-M raspi4b -netdev user,id=n0 -device usb-net,netdev=n0,id=usbnet0 -append insecurerandom"

run_bcm2711() {
PLAT=bcm2711
SRC="$ROOT/os/$PLAT"
QEMUARGS="$PI4ARGS"
SERIALARGS="-serial null -serial stdio"
SHARED="$ROOT/os/bcm"
SHAREDSKIP=""
ARCHSKIP=""
PORTSKIP=""

[[ -d "$SRC" ]] || { echo "ERROR: $SRC not found" >&2; exit 1; }
platform_flags

echo -e "${BOLD}--- $PLAT (qemu $QEMUARGS) ---${NC}"

if [[ -z "$BUILDONLY" ]] && ! "$QEMU" -machine help 2>/dev/null | grep -q '^raspi4b '; then
    skip "bcm2711: this QEMU has no raspi4b machine (it arrived in 9.0)"
    return
fi

# serialboot at the BCM2711's peripheral base, for the kernel to carry
# (os/bcm2711/recover.c). Rebuilt here rather than inherited: the boards
# share $BUILD, and build_kernel embeds whatever serialboot.img is in it,
# so without this a Pi 4 kernel would carry the Pi 3's loader.
rm -f "$BUILD/serialboot.img"
mkdir -p "$BUILD/sb"
SBF=("${CFLAGS[@]}" -DPHYSIO=0xFE000000UL)
if "$CC" "${SBF[@]}" -c "$ROOT/os/bcm2837/serialboot.c" -o "$BUILD/sb/c.o" 2>>"$BUILD/cc.log" \
&& "$CC" "${SBF[@]}" -c "$ROOT/os/bcm2837/serialboot.S" -o "$BUILD/sb/s.o" 2>>"$BUILD/cc.log" \
&& "$LLD" -T "$ROOT/os/bcm2837/serialboot.ld" "$BUILD/sb/s.o" "$BUILD/sb/c.o" \
        -o "$BUILD/sb/serialboot.elf" 2>>"$BUILD/cc.log" \
&& "$OBJCOPY" -O binary "$BUILD/sb/serialboot.elf" "$BUILD/serialboot.img" 2>>"$BUILD/cc.log"; then
    pass "bcm2711: serialboot builds and is $(wc -c < "$BUILD/serialboot.img" | tr -d ' ') bytes"
else
    fail "bcm2711: serialboot failed to build"
fi

if build_kernel "$BUILD/$PLAT-kernel.img" ""; then
    pass "bcm2711: kernel cross-builds for aarch64-elf"
else
    fail "bcm2711: kernel failed to build"
    grep -m 20 'error:\|undefined symbol\|duplicate symbol' "$BUILD/cc.log"
    tail -5 "$BUILD/cc.log"
    return
fi
[[ -n "$BUILDONLY" ]] && return

# A blank USB disk on the DWC OTG. diskusb is started on any controller
# now (os/init/osinit.b: it has run on a Zero 2 W's OTG socket), so the
# walker must hand it over and diskusb must serve it -- blank, so with no
# FAT to mount -- which is what is checked.
dd if=/dev/zero of="$BUILD/$PLAT-usbdisk.img" bs=1M count=4 status=none
QEMUARGS="$PI4ARGS -drive if=none,id=ud,file=$BUILD/$PLAT-usbdisk.img,format=raw -device usb-storage,drive=ud"
OUT="$(boot_kernel "$BUILD/$PLAT-kernel.img" 90)"
printf '%s\n' "$OUT" > "$BUILD/$PLAT-boot.txt"
[[ "$VERBOSE" -eq 1 ]] && echo "$OUT"

pcheck() {
    if grep -qF -- "$2" <<<"$OUT"; then pass "bcm2711: $1"; else fail "bcm2711: $1 -- no '$2' in the boot log"; fi
}
prefute() {
    if grep -qF -- "$2" <<<"$OUT"; then fail "bcm2711: $1 -- '$2' in the boot log"; else pass "bcm2711: $1"; fi
}

pcheck "the banner names the board"                 "InferNode bare-metal (BCM2711 / Raspberry Pi 4B)"
pcheck "the mailbox answers at the new address"     "mbox: board rev"
pcheck "the MMU is on with caches"                  "mmu:  on, caches on"
prefute "the GIC-400 has a CPU interface"           "NO GICv2 CPU INTERFACE"
pcheck "the clock ticks through the GIC"            "clk:  irq firing"
pcheck "a DEVICE interrupt arrives through the GIC (system timer)" "intr: device interrupt delivered"
pcheck "boot completes"                             "boot OK"
for i in 1 2 3; do
    pcheck "cpu$i comes up from the spin table" "cpu$i: up"
done
if grep -aq 'smp:  preempt.* OK[[:space:]]*$' <<<"$OUT"; then
    pass "bcm2711: a wired kproc preempts a hog on every secondary core"
else
    fail "bcm2711: preemption -- $(grep -a 'smp:  preempt' <<<"$OUT" | head -1)"
fi
pcheck "the missing RNG200 is noticed, not faulted on" "NO RNG200 AT ITS ADDRESS"
pcheck "with insecurerandom, the counter that stands in for it says what it is" "Keys made on it are PREDICTABLE"
# With no card in it, the Arasan is the radio's and the radio's driver
# probes it -- which on this board means two instances of one SDHCI
# driver alive at once (os/bcm2711/emmc2.c). QEMU models no radio, so
# what is asserted is that the probe ran and came back empty-handed
# rather than not at all, and took nothing down with it.
pcheck "with no card, the radio is probed on the Arasan and reported absent" "ether4330: no radio"
# The gigabit MAC (os/bcm2711/ethergenet.c) is a driver no emulator can
# run. What CAN be asserted is that it asks before it touches, finds
# nothing, and leaves ether0 to the USB path -- whose checks, below, are
# then also the proof that it did.
pcheck "the missing GENET is noticed, not faulted on" "genet: NO ETHERNET MAC AT"
# Likewise the PCIe bridge (os/bcm2711/pcibcm.c). The code above it --
# os/port/pci.c -- is run on the virt machine, which has a bridge.
pcheck "the missing PCIe bridge is noticed, not faulted on" "pci: NO PCIe BRIDGE AT"
pcheck "a USB disk on the DWC OTG is enumerated and served by diskusb" "(4 MB), served as /chan/usbdisk0"
prefute "nothing panics"                            "panic:"
prefute "no exception goes unhandled"               "unhandled exception"
pcheck "init reaches the shell"                     "init: starting the shell"

#
# The whole machine, from a populated card: the SD controller, the USB
# host controller with a hub, a network adapter, a keyboard and a mouse
# behind it, the framebuffer, and the desktop. One boot, watched two
# ways -- the serial console and QMP.
#
# Two things here are QEMU's and are asserted AS QEMU's, so that nobody
# reads them as the board's:
#
#   the card. A Pi 4's is on EMMC2. raspi4b (9.2) wires it to the first
#   SDHCI controller, and the kernel must find it there AND SAY SO.
#
#   the address. DHCP over QEMU's emulated USB Ethernet answers about two
#   boots in five, on the Pi 3's kernel exactly as on this one (measured:
#   the OFFER reaches the emulated adapter and the bulk IN never returns
#   it). etherusb falls back to QEMU's well-known address when it does
#   not. So what is asserted is that the interface came up and has the
#   address, which is what the Pi 3's half of this file has always
#   asserted; which road it took is not.
#
PCARD="$BUILD/$PLAT-card.img"
printf 'local\n' > "$BUILD/rootpath"
: > "$BUILD/skiplogon"
if python3 "$ROOT/tools/mkcard.py" "$PCARD" 256 /dis="$ROOT/dis" /lib="$ROOT/lib" \
        /fonts="$ROOT/fonts" /icons="$ROOT/icons" /acme="$ROOT/acme" /xenith="$ROOT/xenith" /usr= \
        /rootpath="$BUILD/rootpath" /skiplogon="$BUILD/skiplogon" > "$BUILD/$PLAT-mkcard.txt" 2>&1; then
    PQMP="$BUILD/$PLAT-qmp.sock"
    rm -f "$PQMP"
    python3 - "$QEMU" "$BUILD/$PLAT-kernel.img" "$PI4ARGS" "$PCARD" "$PQMP" "$BUILD/$PLAT-desktop.ppm" <<'PYEOF' > "$BUILD/$PLAT-desktop.txt" 2>&1
import json, os, socket, subprocess, sys, threading, time
qemu, img, extra, sd, qmp, ppm = sys.argv[1:7]
p = subprocess.Popen([qemu] + extra.split() + [
    "-kernel", img, "-display", "none", "-serial", "null", "-serial", "stdio",
    "-device", "usb-kbd", "-device", "usb-mouse",
    "-drive", "file=%s,if=sd,format=raw" % sd,
    "-qmp", "unix:%s,server,nowait" % qmp],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
buf = bytearray()
def reader():
    while True:
        d = p.stdout.read(1)
        if not d:
            return
        buf.extend(d)
threading.Thread(target=reader, daemon=True).start()
ACCENT = (0xE8, 0x55, 0x3A)
w = h = best = 0
try:
    end = time.time() + 240
    while time.time() < end and b"lucifer: INIT" not in buf:
        time.sleep(0.5)
    # the console is still a shell while the desktop runs
    p.stdin.write(b"cat /dev/sdctl\r"); p.stdin.flush(); time.sleep(2)
    p.stdin.write(b"echo dump > /usb/usb/ctl\r"); p.stdin.flush(); time.sleep(3)
    s = socket.socket(socket.AF_UNIX); s.connect(qmp)
    f = s.makefile("rw"); f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
    end = time.time() + 90
    while time.time() < end and best < 1000:
        time.sleep(3)
        if os.path.exists(ppm):
            os.unlink(ppm)
        f.write(json.dumps({"execute": "screendump", "arguments": {"filename": ppm}}) + "\n"); f.flush()
        f.readline(); time.sleep(1)
        if not os.path.exists(ppm):
            continue
        d = open(ppm, "rb").read()
        parts = d.split(b"\n", 3)
        w, h = map(int, parts[1].split()); px = parts[3]
        n = 0
        for o in range(0, w*h*3, 3):
            if px[o] == ACCENT[0] and px[o+1] == ACCENT[1] and px[o+2] == ACCENT[2]:
                n += 1
        best = max(best, n)
    # give the network its time before the log is cut: DHCP gives up after ~45 s
    end = time.time() + 60
    while time.time() < end and b"etherusb: default route" not in buf:
        time.sleep(1)
    s.close()
finally:
    p.kill(); p.communicate()
sys.stdout.write(buf.decode(errors="replace"))
print("\nDESKTOP %dx%d accent %d" % (w, h, best))
PYEOF
    OUT="$(cat "$BUILD/$PLAT-desktop.txt")"
    [[ "$VERBOSE" -eq 1 ]] && echo "$OUT"
    pcheck "the card is found where QEMU wires it, and the kernel says that is what it did" "which is where QEMU's raspi4b wires it"
    pcheck "the EMMC2 instance of the SDHCI driver identifies the card" "sd: emmc2: card ready"
    pcheck "sector 0 reads back with a boot signature"   "sd: MBR ok"
    pcheck "the radio is told at RUNTIME that its controller holds the card, and keeps off" "turned out to hold the card"
    pcheck "the FAT32 partition mounts"                  "init: /dev/sd0 mounted on /n/dos"
    pcheck "userspace comes off the card"                "init: /dis grown from /n/dos.ro/dis"
    pcheck "#S serves the partition table init wrote"    "part sd0 2048"
    pcheck "the DWC2 controller enumerates QEMU's hub"   "class 9 (hub)"
    pcheck "a USB keyboard is claimed, through the GIC"  "kbdusb: ep"
    pcheck "a USB mouse is claimed"                      "mouseusb: ep"
    pcheck "USB Ethernet comes up as ether0 (kernel data path)" "etherusb: serving /net/ether0 (kernel data path)"
    pcheck "ether0 has QEMU's address (by DHCP or by etherusb's fallback; see above)" "etherusb: 10.0.2.15 mask"
    # DHCP itself answers only on a QEMU whose DWC2 model does not service
    # a halted channel (tests/host/qemu/hcd-dwc2-halted-channel.patch, #664);
    # a distribution's QEMU loses the OFFER on most boots and the check
    # would flap, so it is made only where the patch is known to be in.
    if [[ "${BAREMETAL_QEMU_PATCHED:-}" == 1 ]]; then
        pcheck "DHCP answers over the emulated USB adapter (the DWC2 model is patched)" "etherusb: DHCP gave 10.0.2.15"
    else
        echo "      (DHCP over usb-net not required: BAREMETAL_QEMU_PATCHED is unset; see tests/host/qemu/README.md)"
    fi
    pcheck "Lucifer starts"                              "lucifer: INIT"

    #
    # Memory a device can reach (os/bcm/dmamem.c). Several BCM2711 DMA
    # masters address only the first gigabyte and QEMU does not model
    # that, so the limit is enforced in software: busaddr() panics on an
    # address beyond it. For that to mean anything the kernel's own
    # allocations must really BE above the line here -- they are taken
    # from there first -- and then everything above worked THROUGH the
    # bounce: the hub, the keyboard, the mouse and the network adapter
    # were all enumerated with buffers a Pi 4's USB controller could not
    # have addressed.
    #
    pcheck "memory above the first gigabyte is found and used" "MB above the DMA limit at 0x40000000 added"
    pcheck "a DMA arena is reserved below the limit first"     "MB arena below it"
    nb="$(grep -a 'transfers bounced through the DMA arena' <<<"$OUT" | tail -1 | sed -E 's/.*usbotg: ([0-9]+) transfers.*/\1/')"
    if [[ "${nb:-0}" -ge 50 ]]; then
        pass "bcm2711: USB ran through the bounce ($nb transfers had buffers above the DMA limit)"
    else
        fail "bcm2711: only '${nb:-none}' USB transfers bounced -- allocations are not coming from above the limit, so busaddr() is checking nothing"
    fi
    prefute "no driver handed a device an address it could not reach" "busaddr:"

    desk="$(grep -a '^DESKTOP' <<<"$OUT" | tail -1)"
    read -r _ ddim _ dacc <<<"$desk"
    if [[ "$ddim" == "640x480" && "${dacc:-0}" -ge 1000 ]]; then
        pass "bcm2711: Lucifer draws the desktop on the firmware framebuffer ($desk)"
    else
        fail "bcm2711: desktop -- '$desk'"
    fi
    prefute "nothing panics under the desktop"           "panic:"
    prefute "no exception goes unhandled under the desktop" "unhandled exception"
    rm -f "$PCARD"
else
    fail "bcm2711: mkcard failed: $(tail -2 "$BUILD/$PLAT-mkcard.txt" | tr '\n' ' ')"
fi

echo ""
}

if want_platform bcm2711; then
run_bcm2711
fi

# The fourth machine: a Raspberry Pi 5 (os/bcm2712). No emulator models
# it, so this only builds; it is asked for by name.
run_bcm2712() {
PLAT=bcm2712
SRC="$ROOT/os/$PLAT"
SHARED="$ROOT/os/bcm"
SHAREDSKIP="audiopwm.c devcam.c devi2c.c devtouch.c dma.c emmc.c gpio.c sdhost.c timers.c uart.c.none uartmini.c uartpl011.c usbdwc.c"
ARCHSKIP=""
PORTSKIP="ethermii.c pci.c usbxhcipci.c"
platform_flags
echo -e "${BOLD}--- $PLAT (build only) ---${NC}"
rm -f "$BUILD/serialboot.img"
if "$ROOT/os/bcm2712/loader/mkserialboot.sh" "$BUILD/serialboot.img" 2>>"$BUILD/cc.log"; then
    pass "bcm2712: serialboot builds and is $(wc -c < "$BUILD/serialboot.img" | tr -d ' ') bytes"
else
    fail "bcm2712: serialboot failed to build"
    return
fi
if build_kernel "$BUILD/$PLAT-kernel.img" "" "-DCOREAFF=8 -DPSCICORES -DEARLYWDOG -mstrict-align"; then
    pass "bcm2712: kernel cross-builds for aarch64-elf"
else
    fail "bcm2712: kernel failed to build"
    grep -m 40 'error:\|undefined symbol\|duplicate symbol' "$BUILD/cc.log"
    tail -5 "$BUILD/cc.log"
fi
}

case " ${BAREMETAL_PLATFORMS:-} " in *" bcm2712 "*) run_bcm2712;; esac

echo ""
echo -e "${BOLD}Passed: $PASSED  Failed: $FAILED  Skipped: $SKIPPED${NC}"
[[ "$FAILED" -eq 0 ]] || exit 1
exit 0
